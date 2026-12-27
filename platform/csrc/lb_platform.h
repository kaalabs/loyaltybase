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

// --- Card Rendering & Printing ---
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

// Opens native macOS NSPrintPanel (macOS) or renders/submits imposed print PDF (Linux).
int32_t lb_print_cards_panel(
    const uint8_t *job_json,
    size_t job_len,
    const uint8_t *images_blob,
    size_t images_len,
    uint64_t *out_meta,
    size_t meta_len
);

// Reads default printer PPD + name + type as JSON.
int32_t lb_current_printer_ppd(uint64_t *out_meta, size_t meta_len);

// Lists available CUPS printers + default printer as JSON (used by Linux Print modal).
int32_t lb_list_printers(uint64_t *out_meta, size_t meta_len);

// --- Camera (AVFoundation on macOS, V4L2 on Linux) ---
int32_t lb_camera_list_devices(uint64_t *out_meta, size_t meta_len);
int32_t lb_camera_start(const uint8_t *preferred_id, size_t preferred_len, int32_t wake_fd);
int32_t lb_camera_select_device(const uint8_t *device_id, size_t len);
void lb_camera_stop(void);
int32_t lb_camera_poll_state(uint64_t *out_meta, size_t meta_len);
int32_t lb_camera_copy_latest_frame(uint64_t last_seq, uint64_t *out_meta, size_t meta_len);

// --- Shell / MenuBar / UserDefaults / System Appearance / Linux Desktop ---
int32_t lb_read_legacy_user_defaults(uint64_t *out_meta, size_t meta_len);
int32_t lb_statusbar_set(int32_t visible, const uint8_t *state_json, size_t len, int32_t wake_fd);
int32_t lb_statusbar_pop_action(void);
void lb_app_activate(void);
int32_t lb_system_is_dark_mode(void);
void lb_appearance_start_observing(int32_t wake_fd);
void lb_appearance_stop_observing(void);

// Cross-platform Linux desktop helpers (no-op stubs on macOS where ui.desktop is used).
int32_t lb_desktop_open_files(
    const uint8_t *title,
    size_t title_len,
    const uint8_t *exts_csv,
    size_t exts_len,
    uint64_t *out_meta,
    size_t meta_len
);
int32_t lb_desktop_open_url(const uint8_t *url, size_t url_len);
int32_t lb_desktop_clipboard_read_png(uint64_t *out_meta, size_t meta_len);

// --- Self-Updater (macOS .dmg atomic bundle swap / Linux Arch pacman + Polkit/terminal) ---
int32_t lb_update_check_target(uint64_t *out_meta, size_t meta_len);
int32_t lb_update_prepare_artifact(
    const uint8_t *artifact_path,
    size_t artifact_len,
    const uint8_t *expected_version,
    size_t version_len,
    const uint8_t *stage_dir,
    size_t stage_len,
    uint64_t *out_meta,
    size_t meta_len
);
int32_t lb_update_install_and_schedule_relaunch(
    const uint8_t *staged_path,
    size_t staged_len,
    const uint8_t *target_path,
    size_t target_len,
    uint64_t *out_meta,
    size_t meta_len
);

#ifdef __cplusplus
}
#endif

#endif
