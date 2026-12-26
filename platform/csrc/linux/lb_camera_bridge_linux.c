#include "lb_platform.h"
#include "lb_json_min.h"

#include <errno.h>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/select.h>
#include <unistd.h>

typedef struct {
    char id[64];
    char name[128];
} LbCamDev;

typedef struct {
    void *start;
    size_t length;
} LbV4lBuf;

static pthread_mutex_t g_cam_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_t g_cam_thread;
static bool g_cam_running = false;
static bool g_cam_stop_req = false;
static int32_t g_cam_avail = 0; // 0=starting, 1=ready, 2=denied, 3=unavailable, 4=failed
static int32_t g_cam_wake_fd = -1;
static char g_cam_req_dev[64] = "";
static char g_cam_active_id[64] = "";
static char g_cam_active_name[128] = "";
static uint64_t g_cam_seq = 0;
static int32_t g_cam_w = 0;
static int32_t g_cam_h = 0;
static uint8_t *g_cam_rgba = NULL;
static size_t g_cam_rgba_cap = 0;

static void lb_cam_wake(void) {
    int32_t fd = g_cam_wake_fd;
    if (fd >= 0) {
        uint8_t b = 1;
        ssize_t ignored = write(fd, &b, 1);
        (void)ignored;
    }
}

static size_t lb_v4l2_discover(LbCamDev *out, size_t max_devs) {
    size_t count = 0;
    for (int idx = 0; idx < 16 && count < max_devs; idx++) {
        char path[64];
        snprintf(path, sizeof(path), "/dev/video%d", idx);
        int fd = open(path, O_RDWR | O_NONBLOCK);
        if (fd < 0) continue;
        struct v4l2_capability cap;
        memset(&cap, 0, sizeof(cap));
        if (ioctl(fd, VIDIOC_QUERYCAP, &cap) == 0) {
            uint32_t caps = (cap.capabilities & V4L2_CAP_DEVICE_CAPS) ? cap.device_caps : cap.capabilities;
            if ((caps & V4L2_CAP_VIDEO_CAPTURE) && (caps & V4L2_CAP_STREAMING)) {
                snprintf(out[count].id, sizeof(out[count].id), "%s", path);
                snprintf(out[count].name, sizeof(out[count].name), "%s", (const char *)cap.card);
                if (out[count].name[0] == '\0') {
                    snprintf(out[count].name, sizeof(out[count].name), "Camera %d", idx);
                }
                count++;
            }
        }
        close(fd);
    }
    return count;
}

static inline uint8_t lb_clamp_u8(int v) {
    return (uint8_t)(v < 0 ? 0 : (v > 255 ? 255 : v));
}

static void lb_yuyv_to_rgba(const uint8_t *src, size_t src_len, uint8_t *dst, int w, int h) {
    size_t pairs = ((size_t)w * (size_t)h) / 2;
    if (src_len < pairs * 4) return;
    for (size_t i = 0; i < pairs; i++) {
        int y0 = src[i * 4 + 0];
        int u  = src[i * 4 + 1] - 128;
        int y1 = src[i * 4 + 2];
        int v  = src[i * 4 + 3] - 128;

        int r0 = y0 + ((359 * v) >> 8);
        int g0 = y0 - ((88 * u + 183 * v) >> 8);
        int b0 = y0 + ((454 * u) >> 8);

        int r1 = y1 + ((359 * v) >> 8);
        int g1 = y1 - ((88 * u + 183 * v) >> 8);
        int b1 = y1 + ((454 * u) >> 8);

        size_t o = i * 8;
        dst[o + 0] = lb_clamp_u8(r0);
        dst[o + 1] = lb_clamp_u8(g0);
        dst[o + 2] = lb_clamp_u8(b0);
        dst[o + 3] = 255;
        dst[o + 4] = lb_clamp_u8(r1);
        dst[o + 5] = lb_clamp_u8(g1);
        dst[o + 6] = lb_clamp_u8(b1);
        dst[o + 7] = 255;
    }
}

static void *lb_cam_worker(void *arg) {
    (void)arg;
    LbCamDev devs[16];
    size_t ndevs = lb_v4l2_discover(devs, 16);
    if (ndevs == 0) {
        pthread_mutex_lock(&g_cam_mu);
        g_cam_avail = 3; // Unavailable
        g_cam_running = false;
        lb_cam_wake();
        pthread_mutex_unlock(&g_cam_mu);
        return NULL;
    }

    char target_path[64] = "";
    char target_name[128] = "";
    pthread_mutex_lock(&g_cam_mu);
    if (g_cam_req_dev[0] != '\0') {
        for (size_t i = 0; i < ndevs; i++) {
            if (strcmp(devs[i].id, g_cam_req_dev) == 0) {
                snprintf(target_path, sizeof(target_path), "%s", devs[i].id);
                snprintf(target_name, sizeof(target_name), "%s", devs[i].name);
                break;
            }
        }
    }
    if (target_path[0] == '\0') {
        snprintf(target_path, sizeof(target_path), "%s", devs[0].id);
        snprintf(target_name, sizeof(target_name), "%s", devs[0].name);
    }
    pthread_mutex_unlock(&g_cam_mu);

    int fd = open(target_path, O_RDWR | O_NONBLOCK);
    if (fd < 0) {
        int err = errno;
        pthread_mutex_lock(&g_cam_mu);
        g_cam_avail = (err == EACCES || err == EPERM) ? 2 : 4;
        g_cam_running = false;
        lb_cam_wake();
        pthread_mutex_unlock(&g_cam_mu);
        return NULL;
    }

    struct v4l2_format fmt;
    memset(&fmt, 0, sizeof(fmt));
    fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    fmt.fmt.pix.width = 1280;
    fmt.fmt.pix.height = 720;
    fmt.fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV;
    fmt.fmt.pix.field = V4L2_FIELD_NONE;
    if (ioctl(fd, VIDIOC_S_FMT, &fmt) < 0) {
        // Retry with driver's current format
        if (ioctl(fd, VIDIOC_G_FMT, &fmt) < 0) {
            close(fd);
            pthread_mutex_lock(&g_cam_mu);
            g_cam_avail = 4;
            g_cam_running = false;
            lb_cam_wake();
            pthread_mutex_unlock(&g_cam_mu);
            return NULL;
        }
    }

    int w = (int)fmt.fmt.pix.width;
    int h = (int)fmt.fmt.pix.height;
    uint32_t pixfmt = fmt.fmt.pix.pixelformat;

    struct v4l2_requestbuffers req;
    memset(&req, 0, sizeof(req));
    req.count = 4;
    req.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    req.memory = V4L2_MEMORY_MMAP;
    if (ioctl(fd, VIDIOC_REQBUFS, &req) < 0 || req.count == 0) {
        close(fd);
        pthread_mutex_lock(&g_cam_mu);
        g_cam_avail = 4;
        g_cam_running = false;
        lb_cam_wake();
        pthread_mutex_unlock(&g_cam_mu);
        return NULL;
    }

    LbV4lBuf bufs[8];
    uint32_t nbufs = req.count > 8 ? 8 : req.count;
    memset(bufs, 0, sizeof(bufs));
    bool mapped_ok = true;
    for (uint32_t i = 0; i < nbufs; i++) {
        struct v4l2_buffer b;
        memset(&b, 0, sizeof(b));
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        b.index = i;
        if (ioctl(fd, VIDIOC_QUERYBUF, &b) < 0) { mapped_ok = false; break; }
        bufs[i].length = b.length;
        bufs[i].start = mmap(NULL, b.length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, b.m.offset);
        if (bufs[i].start == MAP_FAILED) { bufs[i].start = NULL; mapped_ok = false; break; }
        if (ioctl(fd, VIDIOC_QBUF, &b) < 0) { mapped_ok = false; break; }
    }

    enum v4l2_buf_type btype = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    if (!mapped_ok || ioctl(fd, VIDIOC_STREAMON, &btype) < 0) {
        for (uint32_t i = 0; i < nbufs; i++) {
            if (bufs[i].start) munmap(bufs[i].start, bufs[i].length);
        }
        close(fd);
        pthread_mutex_lock(&g_cam_mu);
        g_cam_avail = 4;
        g_cam_running = false;
        lb_cam_wake();
        pthread_mutex_unlock(&g_cam_mu);
        return NULL;
    }

    pthread_mutex_lock(&g_cam_mu);
    g_cam_avail = 1; // Ready
    snprintf(g_cam_active_id, sizeof(g_cam_active_id), "%s", target_path);
    snprintf(g_cam_active_name, sizeof(g_cam_active_name), "%s", target_name);
    lb_cam_wake();
    pthread_mutex_unlock(&g_cam_mu);

    while (true) {
        pthread_mutex_lock(&g_cam_mu);
        bool stop = g_cam_stop_req;
        pthread_mutex_unlock(&g_cam_mu);
        if (stop) break;

        fd_set fds;
        FD_ZERO(&fds);
        FD_SET(fd, &fds);
        struct timeval tv = { 0, 100000 }; // 100ms
        int r = select(fd + 1, &fds, NULL, NULL, &tv);
        if (r <= 0) continue;

        struct v4l2_buffer b;
        memset(&b, 0, sizeof(b));
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        if (ioctl(fd, VIDIOC_DQBUF, &b) < 0) continue;

        if (b.index < nbufs && bufs[b.index].start && w > 0 && h > 0) {
            size_t needed = (size_t)w * (size_t)h * 4;
            pthread_mutex_lock(&g_cam_mu);
            if (g_cam_rgba_cap < needed) {
                uint8_t *nb = (uint8_t *)realloc(g_cam_rgba, needed);
                if (nb) {
                    g_cam_rgba = nb;
                    g_cam_rgba_cap = needed;
                }
            }
            if (g_cam_rgba && g_cam_rgba_cap >= needed) {
                const uint8_t *src = (const uint8_t *)bufs[b.index].start;
                if (pixfmt == V4L2_PIX_FMT_YUYV) {
                    lb_yuyv_to_rgba(src, b.bytesused, g_cam_rgba, w, h);
                    g_cam_w = w;
                    g_cam_h = h;
                    g_cam_seq += 1;
                    lb_cam_wake();
                } else if (pixfmt == V4L2_PIX_FMT_RGB24 && b.bytesused >= (size_t)w * (size_t)h * 3) {
                    size_t np = (size_t)w * (size_t)h;
                    for (size_t i = 0; i < np; i++) {
                        g_cam_rgba[i * 4 + 0] = src[i * 3 + 0];
                        g_cam_rgba[i * 4 + 1] = src[i * 3 + 1];
                        g_cam_rgba[i * 4 + 2] = src[i * 3 + 2];
                        g_cam_rgba[i * 4 + 3] = 255;
                    }
                    g_cam_w = w;
                    g_cam_h = h;
                    g_cam_seq += 1;
                    lb_cam_wake();
                }
            }
            pthread_mutex_unlock(&g_cam_mu);
        }
        (void)ioctl(fd, VIDIOC_QBUF, &b);
    }

    (void)ioctl(fd, VIDIOC_STREAMOFF, &btype);
    for (uint32_t i = 0; i < nbufs; i++) {
        if (bufs[i].start) munmap(bufs[i].start, bufs[i].length);
    }
    close(fd);

    pthread_mutex_lock(&g_cam_mu);
    g_cam_running = false;
    pthread_mutex_unlock(&g_cam_mu);
    return NULL;
}

int32_t lb_camera_list_devices(uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) return -1;
    LbCamDev devs[16];
    size_t n = lb_v4l2_discover(devs, 16);
    LbBuf b;
    lb_buf_init(&b);
    lb_buf_push_ch(&b, '[');
    for (size_t i = 0; i < n; i++) {
        if (i > 0) lb_buf_push_ch(&b, ',');
        lb_buf_push_str(&b, "{\"id\":");
        lb_buf_push_json_str(&b, devs[i].id);
        lb_buf_push_str(&b, ",\"name\":");
        lb_buf_push_json_str(&b, devs[i].name);
        lb_buf_push_str(&b, ",\"isBuiltInFront\":false,\"defaultZoom\":1.0}");
    }
    lb_buf_push_ch(&b, ']');
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

void lb_camera_stop(void) {
    pthread_t th;
    bool join = false;
    pthread_mutex_lock(&g_cam_mu);
    g_cam_wake_fd = -1;
    if (g_cam_running) {
        g_cam_stop_req = true;
        th = g_cam_thread;
        join = true;
    }
    pthread_mutex_unlock(&g_cam_mu);
    if (join) {
        pthread_join(th, NULL);
    }
}

int32_t lb_camera_start(const uint8_t *preferred_id, size_t preferred_len, int32_t wake_fd) {
    lb_camera_stop();
    pthread_mutex_lock(&g_cam_mu);
    g_cam_wake_fd = wake_fd;
    g_cam_avail = 0;
    g_cam_stop_req = false;
    if (preferred_id && preferred_len > 0) {
        size_t n = preferred_len < sizeof(g_cam_req_dev) - 1 ? preferred_len : sizeof(g_cam_req_dev) - 1;
        memcpy(g_cam_req_dev, preferred_id, n);
        g_cam_req_dev[n] = '\0';
    } else {
        g_cam_req_dev[0] = '\0';
    }
    g_cam_running = true;
    if (pthread_create(&g_cam_thread, NULL, lb_cam_worker, NULL) != 0) {
        g_cam_running = false;
        g_cam_avail = 4;
    }
    pthread_mutex_unlock(&g_cam_mu);
    return 0;
}

int32_t lb_camera_select_device(const uint8_t *device_id, size_t len) {
    int32_t wfd = -1;
    pthread_mutex_lock(&g_cam_mu);
    wfd = g_cam_wake_fd;
    pthread_mutex_unlock(&g_cam_mu);
    return lb_camera_start(device_id, len, wfd);
}

int32_t lb_camera_poll_state(uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) return -1;
    LbBuf b;
    lb_buf_init(&b);
    pthread_mutex_lock(&g_cam_mu);
    lb_buf_push_str(&b, "{\"availability\":");
    lb_buf_push_i64(&b, g_cam_avail);
    lb_buf_push_str(&b, ",\"isAdjusting\":false");
    if (g_cam_active_id[0] != '\0') {
        lb_buf_push_str(&b, ",\"activeDevice\":{\"id\":");
        lb_buf_push_json_str(&b, g_cam_active_id);
        lb_buf_push_str(&b, ",\"name\":");
        lb_buf_push_json_str(&b, g_cam_active_name);
        lb_buf_push_str(&b, ",\"isBuiltInFront\":false,\"defaultZoom\":1.0}");
    }
    lb_buf_push_ch(&b, '}');
    pthread_mutex_unlock(&g_cam_mu);
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

int32_t lb_camera_copy_latest_frame(uint64_t last_seq, uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 5) return -1;
    pthread_mutex_lock(&g_cam_mu);
    if (g_cam_seq == 0 || g_cam_seq == last_seq || !g_cam_rgba || g_cam_w <= 0 || g_cam_h <= 0) {
        pthread_mutex_unlock(&g_cam_mu);
        return 0;
    }
    size_t total = (size_t)g_cam_w * (size_t)g_cam_h * 4;
    uint8_t *copy = (uint8_t *)malloc(total);
    if (!copy) {
        pthread_mutex_unlock(&g_cam_mu);
        return -1;
    }
    memcpy(copy, g_cam_rgba, total);
    out_meta[0] = (uint64_t)(uintptr_t)copy;
    out_meta[1] = (uint64_t)total;
    out_meta[2] = (uint64_t)g_cam_w;
    out_meta[3] = (uint64_t)g_cam_h;
    out_meta[4] = g_cam_seq;
    pthread_mutex_unlock(&g_cam_mu);
    return 1;
}
