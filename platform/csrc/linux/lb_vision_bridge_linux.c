#include "lb_platform.h"
#include "lb_json_min.h"

#include <cairo.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <zbar.h>

void lb_free_bytes(uint64_t addr) {
    if (addr != 0) {
        free((void *)(uintptr_t)addr);
    }
}

int32_t lb_read_and_free_buf(uint64_t addr, uint8_t *dst, size_t dst_len) {
    if (addr == 0) return -1;
    void *src = (void *)(uintptr_t)addr;
    if (dst && dst_len > 0) {
        memcpy(dst, src, dst_len);
    }
    free(src);
    return 0;
}

// --- PNG decode/encode via Cairo (fallback when pure-Blood pkg/image isn't used) ---

typedef struct {
    const uint8_t *data;
    size_t len;
    size_t pos;
} LbPngReadCtx;

static cairo_status_t lb_cairo_read_cb(void *closure, unsigned char *out, unsigned int length) {
    LbPngReadCtx *ctx = (LbPngReadCtx *)closure;
    if (ctx->pos + length > ctx->len) return CAIRO_STATUS_READ_ERROR;
    memcpy(out, ctx->data + ctx->pos, length);
    ctx->pos += length;
    return CAIRO_STATUS_SUCCESS;
}

static cairo_status_t lb_cairo_write_cb(void *closure, const unsigned char *data, unsigned int length) {
    LbBuf *b = (LbBuf *)closure;
    if (!lb_buf_reserve(b, length)) return CAIRO_STATUS_WRITE_ERROR;
    lb_buf_push_mem(b, data, length);
    return CAIRO_STATUS_SUCCESS;
}

int32_t lb_imageio_decode_rgba(const uint8_t *data, size_t len, uint64_t *out_meta, size_t meta_len) {
    if (!data || len < 8 || !out_meta || meta_len < 4) return -1;
    LbPngReadCtx ctx = { data, len, 0 };
    cairo_surface_t *surf = cairo_image_surface_create_from_png_stream(lb_cairo_read_cb, &ctx);
    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        if (surf) cairo_surface_destroy(surf);
        return -1;
    }

    int w = cairo_image_surface_get_width(surf);
    int h = cairo_image_surface_get_height(surf);
    if (w <= 0 || h <= 0 || w > 16384 || h > 16384) {
        cairo_surface_destroy(surf);
        return -1;
    }

    // Ensure ARGB32 format for uniform conversion
    cairo_surface_t *argb = surf;
    if (cairo_image_surface_get_format(surf) != CAIRO_FORMAT_ARGB32) {
        argb = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
        cairo_t *cr = cairo_create(argb);
        cairo_set_source_surface(cr, surf, 0, 0);
        cairo_paint(cr);
        cairo_destroy(cr);
        cairo_surface_destroy(surf);
    }

    cairo_surface_flush(argb);
    const uint8_t *src = cairo_image_surface_get_data(argb);
    int stride = cairo_image_surface_get_stride(argb);
    size_t total = (size_t)w * (size_t)h * 4;
    uint8_t *dst = (uint8_t *)malloc(total);
    if (!dst) {
        cairo_surface_destroy(argb);
        return -1;
    }

    for (int y = 0; y < h; y++) {
        const uint32_t *row = (const uint32_t *)(src + (size_t)y * (size_t)stride);
        uint8_t *out_row = dst + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            uint32_t px = row[x];
            uint32_t a = (px >> 24) & 0xFF;
            uint32_t r = (px >> 16) & 0xFF;
            uint32_t g = (px >> 8) & 0xFF;
            uint32_t b = px & 0xFF;
            if (a > 0 && a < 255) {
                r = (r * 255 + a / 2) / a; if (r > 255) r = 255;
                g = (g * 255 + a / 2) / a; if (g > 255) g = 255;
                b = (b * 255 + a / 2) / a; if (b > 255) b = 255;
            }
            out_row[x * 4 + 0] = (uint8_t)r;
            out_row[x * 4 + 1] = (uint8_t)g;
            out_row[x * 4 + 2] = (uint8_t)b;
            out_row[x * 4 + 3] = (uint8_t)a;
        }
    }

    cairo_surface_destroy(argb);
    out_meta[0] = (uint64_t)(uintptr_t)dst;
    out_meta[1] = (uint64_t)total;
    out_meta[2] = (uint64_t)w;
    out_meta[3] = (uint64_t)h;
    return 0;
}

int32_t lb_imageio_encode_png(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    if (!rgba || w <= 0 || h <= 0 || !out_meta || meta_len < 2) return -1;
    size_t expected = (size_t)w * (size_t)h * 4;
    if (len < expected) return -1;

    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        if (surf) cairo_surface_destroy(surf);
        return -1;
    }

    uint8_t *dst = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf);
    for (int y = 0; y < h; y++) {
        const uint8_t *in_row = rgba + (size_t)y * (size_t)w * 4;
        uint32_t *out_row = (uint32_t *)(dst + (size_t)y * (size_t)stride);
        for (int x = 0; x < w; x++) {
            uint32_t r = in_row[x * 4 + 0];
            uint32_t g = in_row[x * 4 + 1];
            uint32_t b = in_row[x * 4 + 2];
            uint32_t a = in_row[x * 4 + 3];
            if (a < 255) {
                r = (r * a + 127) / 255;
                g = (g * a + 127) / 255;
                b = (b * a + 127) / 255;
            }
            out_row[x] = (a << 24) | (r << 16) | (g << 8) | b;
        }
    }
    cairo_surface_mark_dirty(surf);

    LbBuf out;
    lb_buf_init(&out);
    cairo_status_t st = cairo_surface_write_to_png_stream(surf, lb_cairo_write_cb, &out);
    cairo_surface_destroy(surf);
    if (st != CAIRO_STATUS_SUCCESS || out.len == 0) {
        free(out.data);
        return -1;
    }
    return lb_buf_finish_meta(&out, out_meta, meta_len);
}

// --- Barcode & QR decoding via ZBar ---

static int lb_zbar_priority(zbar_symbol_type_t sym) {
    switch (sym) {
        case ZBAR_EAN13: return 0;
        case ZBAR_CODE128: return 1;
        case ZBAR_EAN8:
        case ZBAR_UPCA:
        case ZBAR_UPCE: return 2;
        case ZBAR_CODE39:
        case ZBAR_CODE93:
        case ZBAR_I25:
        case ZBAR_CODABAR: return 3;
        case ZBAR_QRCODE: return 4;
        default: return 5;
    }
}

typedef struct {
    char *payload;
    bool is_qr;
    int prio;
    double x, y, w, h;
    double tlx, tly, trx, try_, brx, bry, blx, bly;
} LbBarcodeHit;

static int lb_cmp_hit(const void *a, const void *b) {
    const LbBarcodeHit *ha = (const LbBarcodeHit *)a;
    const LbBarcodeHit *hb = (const LbBarcodeHit *)b;
    if (ha->prio < hb->prio) return -1;
    if (ha->prio > hb->prio) return 1;
    return 0;
}

int32_t lb_vision_locate_barcodes(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    if (!rgba || w <= 0 || h <= 0 || !out_meta || meta_len < 2) return -1;
    size_t expected = (size_t)w * (size_t)h * 4;
    if (len < expected) return -1;

    size_t npix = (size_t)w * (size_t)h;
    uint8_t *gray = (uint8_t *)malloc(npix);
    if (!gray) return -1;
    for (size_t i = 0; i < npix; i++) {
        uint32_t r = rgba[i * 4 + 0];
        uint32_t g = rgba[i * 4 + 1];
        uint32_t b = rgba[i * 4 + 2];
        gray[i] = (uint8_t)((r * 77 + g * 150 + b * 29) >> 8);
    }

    zbar_image_scanner_t *scanner = zbar_image_scanner_create();
    if (!scanner) {
        free(gray);
        return -1;
    }
    zbar_image_scanner_set_config(scanner, ZBAR_NONE, ZBAR_CFG_ENABLE, 0);
    zbar_image_scanner_set_config(scanner, ZBAR_EAN13, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_CODE128, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_EAN8, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_UPCA, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_UPCE, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_CODE39, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_CODE93, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_I25, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_CODABAR, ZBAR_CFG_ENABLE, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_QRCODE, ZBAR_CFG_ENABLE, 1);
    // Dense scan lines for clean synthetic & camera images
    zbar_image_scanner_set_config(scanner, ZBAR_NONE, ZBAR_CFG_X_DENSITY, 1);
    zbar_image_scanner_set_config(scanner, ZBAR_NONE, ZBAR_CFG_Y_DENSITY, 1);

    zbar_image_t *zimg = zbar_image_create();
    zbar_image_set_format(zimg, zbar_fourcc('Y', '8', '0', '0'));
    zbar_image_set_size(zimg, (unsigned int)w, (unsigned int)h);
    zbar_image_set_data(zimg, gray, npix, zbar_image_free_data);

    int n = zbar_scan_image(scanner, zimg);

    LbBarcodeHit *hits = NULL;
    size_t hit_count = 0;
    size_t hit_cap = 0;

    if (n > 0) {
        const zbar_symbol_t *sym = zbar_image_first_symbol(zimg);
        for (; sym != NULL; sym = zbar_symbol_next(sym)) {
            const char *raw = zbar_symbol_get_data(sym);
            if (!raw || raw[0] == '\0') continue;

            // Trim whitespace
            while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
            size_t rlen = strlen(raw);
            while (rlen > 0 && (raw[rlen - 1] == ' ' || raw[rlen - 1] == '\t' || raw[rlen - 1] == '\r' || raw[rlen - 1] == '\n')) {
                rlen--;
            }
            if (rlen == 0) continue;

            // Deduplicate
            bool dup = false;
            for (size_t i = 0; i < hit_count; i++) {
                if (strlen(hits[i].payload) == rlen && memcmp(hits[i].payload, raw, rlen) == 0) {
                    dup = true;
                    break;
                }
            }
            if (dup) continue;

            if (hit_count == hit_cap) {
                size_t nc = hit_cap ? hit_cap * 2 : 8;
                LbBarcodeHit *nh = (LbBarcodeHit *)realloc(hits, nc * sizeof(LbBarcodeHit));
                if (!nh) break;
                hits = nh;
                hit_cap = nc;
            }

            char *copy = (char *)malloc(rlen + 1);
            if (!copy) break;
            memcpy(copy, raw, rlen);
            copy[rlen] = '\0';

            unsigned int loc_n = zbar_symbol_get_loc_size(sym);
            double minx = (double)w, miny = (double)h, maxx = 0.0, maxy = 0.0;
            for (unsigned int i = 0; i < loc_n; i++) {
                double lx = (double)zbar_symbol_get_loc_x(sym, i);
                double ly = (double)zbar_symbol_get_loc_y(sym, i);
                if (lx < minx) minx = lx;
                if (ly < miny) miny = ly;
                if (lx > maxx) maxx = lx;
                if (ly > maxy) maxy = ly;
            }
            if (loc_n == 0) {
                minx = 0; miny = 0; maxx = (double)w; maxy = (double)h;
            }

            LbBarcodeHit *h_out = &hits[hit_count++];
            h_out->payload = copy;
            zbar_symbol_type_t stype = zbar_symbol_get_type(sym);
            h_out->is_qr = (stype == ZBAR_QRCODE);
            h_out->prio = lb_zbar_priority(stype);
            h_out->x = minx;
            h_out->y = miny;
            h_out->w = fmax(1.0, maxx - minx);
            h_out->h = fmax(1.0, maxy - miny);
            if (loc_n == 4) {
                h_out->tlx = (double)zbar_symbol_get_loc_x(sym, 0);
                h_out->tly = (double)zbar_symbol_get_loc_y(sym, 0);
                h_out->blx = (double)zbar_symbol_get_loc_x(sym, 1);
                h_out->bly = (double)zbar_symbol_get_loc_y(sym, 1);
                h_out->brx = (double)zbar_symbol_get_loc_x(sym, 2);
                h_out->bry = (double)zbar_symbol_get_loc_y(sym, 2);
                h_out->trx = (double)zbar_symbol_get_loc_x(sym, 3);
                h_out->try_ = (double)zbar_symbol_get_loc_y(sym, 3);
            } else {
                h_out->tlx = minx; h_out->tly = miny;
                h_out->trx = maxx; h_out->try_ = miny;
                h_out->brx = maxx; h_out->bry = maxy;
                h_out->blx = minx; h_out->bly = maxy;
            }
        }
    }

    zbar_image_destroy(zimg);
    zbar_image_scanner_destroy(scanner);

    if (hit_count > 1) {
        qsort(hits, hit_count, sizeof(LbBarcodeHit), lb_cmp_hit);
    }

    LbBuf out;
    lb_buf_init(&out);
    lb_buf_push_ch(&out, '[');
    for (size_t i = 0; i < hit_count; i++) {
        if (i > 0) lb_buf_push_ch(&out, ',');
        lb_buf_push_str(&out, "{\"payload\":");
        lb_buf_push_json_str(&out, hits[i].payload);
        lb_buf_push_str(&out, ",\"template\":");
        lb_buf_push_json_str(&out, hits[i].is_qr ? "qrCode" : "barcode");
        lb_buf_push_str(&out, ",\"x\":"); lb_buf_push_num(&out, hits[i].x);
        lb_buf_push_str(&out, ",\"y\":"); lb_buf_push_num(&out, hits[i].y);
        lb_buf_push_str(&out, ",\"w\":"); lb_buf_push_num(&out, hits[i].w);
        lb_buf_push_str(&out, ",\"h\":"); lb_buf_push_num(&out, hits[i].h);
        lb_buf_push_str(&out, ",\"tlx\":"); lb_buf_push_num(&out, hits[i].tlx);
        lb_buf_push_str(&out, ",\"tly\":"); lb_buf_push_num(&out, hits[i].tly);
        lb_buf_push_str(&out, ",\"trx\":"); lb_buf_push_num(&out, hits[i].trx);
        lb_buf_push_str(&out, ",\"try\":"); lb_buf_push_num(&out, hits[i].try_);
        lb_buf_push_str(&out, ",\"brx\":"); lb_buf_push_num(&out, hits[i].brx);
        lb_buf_push_str(&out, ",\"bry\":"); lb_buf_push_num(&out, hits[i].bry);
        lb_buf_push_str(&out, ",\"blx\":"); lb_buf_push_num(&out, hits[i].blx);
        lb_buf_push_str(&out, ",\"bly\":"); lb_buf_push_num(&out, hits[i].bly);
        lb_buf_push_ch(&out, '}');
        free(hits[i].payload);
    }
    free(hits);
    lb_buf_push_ch(&out, ']');
    return lb_buf_finish_meta(&out, out_meta, meta_len);
}

int32_t lb_vision_detect_outlines(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    (void)rgba; (void)len; (void)w; (void)h;
    if (!out_meta || meta_len < 2) return -1;
    LbBuf out;
    lb_buf_init(&out);
    lb_buf_push_str(&out, "[]");
    return lb_buf_finish_meta(&out, out_meta, meta_len);
}

int32_t lb_vision_recognize_text(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len) {
    (void)rgba; (void)len; (void)w; (void)h;
    if (!out_meta || meta_len < 2) return -1;
    LbBuf out;
    lb_buf_init(&out);
    lb_buf_push_str(&out, "[]");
    return lb_buf_finish_meta(&out, out_meta, meta_len);
}
