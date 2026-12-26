#ifndef LB_PLATFORM_H
#define LB_PLATFORM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Memory management for C-allocated byte/JSON/RGBA outputs returned to Blood.
void lb_free_bytes(uint64_t addr);
int32_t lb_read_and_free_buf(uint64_t addr, uint8_t *dst, size_t dst_len);

// --- Vision & ImageIO ---
// out_meta[0] = ptr addr, out_meta[1] = byte_len, out_meta[2] = width, out_meta[3] = height
int32_t lb_imageio_decode_rgba(const uint8_t *data, size_t len, uint64_t *out_meta, size_t meta_len);
int32_t lb_imageio_encode_png(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len);
int32_t lb_vision_locate_barcodes(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len);
int32_t lb_vision_detect_outlines(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len);
int32_t lb_vision_recognize_text(const uint8_t *rgba, size_t len, int32_t w, int32_t h, uint64_t *out_meta, size_t meta_len);

// --- CoreGraphics / CoreText Card Rendering & NSPrintPanel ---
// params_json describes face text, template metrics, barcode/QR modules, rotation, BWR, and ppm.
int32_t lb_render_card_rgba(
    const uint8_t *art_rgba,
    size_t art_len,
    int32_t art_w,
    int32_t art_h,
    const uint8_t *params_json,
    size_t params_len,
    uint64_t *out_meta,
    size_t meta_len
);

// Opens native macOS NSPrintPanel with template/booklet accessory and runs print job.
int32_t lb_print_cards_panel(
    const uint8_t *job_json,
    size_t job_len,
    const uint8_t *images_blob,
    size_t images_len,
    uint64_t *out_meta,
    size_t meta_len
);

// Reads default macOS printer PPD + name + type as JSON.
int32_t lb_current_printer_ppd(uint64_t *out_meta, size_t meta_len);

// --- AVFoundation Camera ---
int32_t lb_camera_list_devices(uint64_t *out_meta, size_t meta_len);
int32_t lb_camera_start(const uint8_t *preferred_id, size_t preferred_len, int32_t wake_fd);
int32_t lb_camera_select_device(const uint8_t *device_id, size_t len);
void lb_camera_stop(void);
int32_t lb_camera_poll_state(uint64_t *out_meta, size_t meta_len);
int32_t lb_camera_copy_latest_frame(uint64_t last_seq, uint64_t *out_meta, size_t meta_len);

// --- Shell / MenuBar / UserDefaults / System Appearance ---
int32_t lb_read_legacy_user_defaults(uint64_t *out_meta, size_t meta_len);
int32_t lb_statusbar_set(int32_t visible, const uint8_t *state_json, size_t len, int32_t wake_fd);
int32_t lb_statusbar_pop_action(void);
void lb_app_activate(void);
int32_t lb_system_is_dark_mode(void);
void lb_appearance_start_observing(int32_t wake_fd);
void lb_appearance_stop_observing(void);

#ifdef __cplusplus
}
#endif

#endif
