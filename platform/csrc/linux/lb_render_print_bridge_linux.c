#include "lb_platform.h"
#include "lb_json_min.h"

#include <cairo.h>
#include <cairo-pdf.h>
#include <ctype.h>
#include <fcntl.h>
#include <math.h>
#include <pango/pangocairo.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static double lb_pts_from_mm(double mm) { return mm * 72.0 / 25.4; }

// Create a Cairo ARGB32 surface from straight RGBA8 bytes.
static cairo_surface_t *lb_cairo_surface_from_rgba(const uint8_t *rgba, size_t len, int32_t w, int32_t h) {
    if (!rgba || w <= 0 || h <= 0) return NULL;
    size_t expected = (size_t)w * (size_t)h * 4;
    if (len < expected) return NULL;
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        if (surf) cairo_surface_destroy(surf);
        return NULL;
    }
    uint8_t *dst = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf);
    for (int32_t y = 0; y < h; y++) {
        const uint8_t *in_row = rgba + (size_t)y * (size_t)w * 4;
        uint32_t *out_row = (uint32_t *)(dst + (size_t)y * (size_t)stride);
        for (int32_t x = 0; x < w; x++) {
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
    return surf;
}

// Create a PangoFontDescription calibrated to a target cap height in user-space units.
static PangoFontDescription *lb_make_pango_font(double cap_height_mm, bool semibold, bool monospaced, double scale_y) {
    double target_cap = cap_height_mm * scale_y;
    if (target_cap < 0.5) target_cap = 0.5;
    // Standard cap-height ratio (~0.71 for sans, ~0.68 for monospace)
    double ratio = monospaced ? 0.68 : 0.72;
    double px_size = target_cap / ratio;

    PangoFontDescription *desc = pango_font_description_new();
    pango_font_description_set_family(desc, monospaced ? "monospace" : "sans-serif");
    pango_font_description_set_weight(desc, semibold ? PANGO_WEIGHT_SEMIBOLD : PANGO_WEIGHT_NORMAL);
    pango_font_description_set_absolute_size(desc, px_size * (double)PANGO_SCALE);
    return desc;
}

static double lb_measure_text_mm(cairo_t *cr, const char *text, double cap_mm, bool semibold, bool monospaced, double scale_y) {
    if (!text || text[0] == '\0' || scale_y <= 0.0) return 0.0;
    PangoLayout *layout = pango_cairo_create_layout(cr);
    PangoFontDescription *desc = lb_make_pango_font(cap_mm, semibold, monospaced, scale_y);
    pango_layout_set_font_description(layout, desc);
    pango_layout_set_text(layout, text, -1);
    PangoRectangle ink, logical;
    pango_layout_get_pixel_extents(layout, &ink, &logical);
    double w_mm = (double)logical.width / scale_y;
    pango_font_description_free(desc);
    g_object_unref(layout);
    return w_mm;
}

// Draws text in top-down Cairo coordinates where `baseline_y` is the baseline Y coordinate.
static void lb_draw_text_baseline(
    cairo_t *cr,
    const char *text,
    double x,
    double baseline_y,
    double cap_mm,
    bool semibold,
    bool monospaced,
    double gray,
    double scale_y
) {
    if (!text || text[0] == '\0') return;
    PangoLayout *layout = pango_cairo_create_layout(cr);
    PangoFontDescription *desc = lb_make_pango_font(cap_mm, semibold, monospaced, scale_y);
    pango_layout_set_font_description(layout, desc);
    pango_layout_set_text(layout, text, -1);
    double baseline_offset = (double)pango_layout_get_baseline(layout) / (double)PANGO_SCALE;

    cairo_save(cr);
    cairo_set_source_rgb(cr, gray, gray, gray);
    cairo_move_to(cr, x, baseline_y - baseline_offset);
    pango_cairo_show_layout(cr, layout);
    cairo_restore(cr);

    pango_font_description_free(desc);
    g_object_unref(layout);
}

// Helper to find UTF-8 character byte offsets
static size_t lb_utf8_char_count(const char *s) {
    size_t n = 0;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        if ((*p & 0xC0) != 0x80) n++;
    }
    return n;
}

static size_t lb_utf8_byte_offset(const char *s, size_t char_idx) {
    size_t i = 0, c = 0;
    while (s[i] && c < char_idx) {
        i++;
        while (s[i] && ((unsigned char)s[i] & 0xC0) == 0x80) i++;
        c++;
    }
    return i;
}

static char *lb_trim_copy(const char *raw) {
    if (!raw) return strdup("");
    while (*raw && isspace((unsigned char)*raw)) raw++;
    size_t len = strlen(raw);
    while (len > 0 && isspace((unsigned char)raw[len - 1])) len--;
    char *out = (char *)malloc(len + 1);
    if (!out) return NULL;
    memcpy(out, raw, len);
    out[len] = '\0';
    return out;
}

static char *lb_fit_member_name(cairo_t *cr, const char *raw, double cap_mm, double limit_mm, double scale_y) {
    char *trimmed = lb_trim_copy(raw);
    if (!trimmed) return strdup("");
    if (trimmed[0] == '\0' || limit_mm <= 0.0) {
        free(trimmed);
        return strdup("");
    }
    if (lb_measure_text_mm(cr, trimmed, cap_mm, true, false, scale_y) <= limit_mm) {
        return trimmed;
    }
    const char *ell = "\xE2\x80\xA6";
    if (lb_measure_text_mm(cr, ell, cap_mm, true, false, scale_y) > limit_mm) {
        free(trimmed);
        return strdup("");
    }
    size_t nchars = lb_utf8_char_count(trimmed);
    size_t lo = 0, hi = nchars;
    char *best = strdup(ell);
    while (lo <= hi) {
        size_t mid = (lo + hi) / 2;
        size_t boff = lb_utf8_byte_offset(trimmed, mid);
        while (boff > 0 && isspace((unsigned char)trimmed[boff - 1])) boff--;
        char *cand = (char *)malloc(boff + 4);
        if (!cand) break;
        memcpy(cand, trimmed, boff);
        memcpy(cand + boff, ell, 4);
        if (lb_measure_text_mm(cr, cand, cap_mm, true, false, scale_y) <= limit_mm) {
            free(best);
            best = cand;
            lo = mid + 1;
        } else {
            free(cand);
            if (mid == 0) break;
            hi = mid - 1;
        }
    }
    free(trimmed);
    return best ? best : strdup("");
}

static char *lb_middle_truncate(cairo_t *cr, const char *text, double cap_mm, double limit_mm, double scale_y) {
    if (!text || limit_mm <= 0.0) return strdup("");
    if (lb_measure_text_mm(cr, text, cap_mm, false, true, scale_y) <= limit_mm) {
        return strdup(text);
    }
    const char *ell = "\xE2\x80\xA6";
    size_t nchars = lb_utf8_char_count(text);
    if (nchars <= 2) return strdup(ell);
    size_t total_bytes = strlen(text);
    size_t lo = 1, hi = nchars - 1;
    char *best = strdup(ell);
    while (lo <= hi) {
        size_t keep = (lo + hi) / 2;
        size_t head = (keep + 1) / 2;
        size_t tail = keep - head;
        size_t hbytes = lb_utf8_byte_offset(text, head);
        size_t tstart = tail > 0 ? lb_utf8_byte_offset(text, nchars - tail) : total_bytes;
        size_t tbytes = total_bytes - tstart;
        char *cand = (char *)malloc(hbytes + 3 + tbytes + 1);
        if (!cand) break;
        memcpy(cand, text, hbytes);
        memcpy(cand + hbytes, ell, 3);
        if (tbytes > 0) memcpy(cand + hbytes + 3, text + tstart, tbytes);
        cand[hbytes + 3 + tbytes] = '\0';
        if (lb_measure_text_mm(cr, cand, cap_mm, false, true, scale_y) <= limit_mm) {
            free(best);
            best = cand;
            lo = keep + 1;
        } else {
            free(cand);
            if (keep == 0) break;
            hi = keep - 1;
        }
    }
    return best ? best : strdup("");
}

static void lb_draw_artwork_aspect_fill(cairo_t *cr, cairo_surface_t *art, double rx, double ry, double rw, double rh) {
    if (rw <= 0.0 || rh <= 0.0) return;
    cairo_save(cr);
    cairo_rectangle(cr, rx, ry, rw, rh);
    cairo_clip(cr);
    cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
    cairo_rectangle(cr, rx, ry, rw, rh);
    cairo_fill(cr);
    if (art) {
        int iw = cairo_image_surface_get_width(art);
        int ih = cairo_image_surface_get_height(art);
        if (iw > 0 && ih > 0) {
            double fill = fmax(rw / (double)iw, rh / (double)ih);
            double dw = (double)iw * fill;
            double dh = (double)ih * fill;
            double dx = rx + (rw - dw) / 2.0;
            double dy = ry + (rh - dh) / 2.0;
            cairo_translate(cr, dx, dy);
            cairo_scale(cr, fill, fill);
            cairo_set_source_surface(cr, art, 0.0, 0.0);
            cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_BEST);
            cairo_paint(cr);
        }
    }
    cairo_restore(cr);
}

static void lb_draw_scrim_topdown(cairo_t *cr, double rx, double ry, double rw, double rh) {
    if (rw <= 0.0 || rh <= 0.0) return;
    cairo_save(cr);
    // In top-down coords, scrim fades from transparent at top (ry) to dark 0.55 at bottom (ry + rh)
    cairo_pattern_t *pat = cairo_pattern_create_linear(rx, ry, rx, ry + rh);
    cairo_pattern_add_color_stop_rgba(pat, 0.0, 0.0, 0.0, 0.0, 0.0);
    cairo_pattern_add_color_stop_rgba(pat, 1.0, 0.0, 0.0, 0.0, 0.55);
    cairo_set_source(cr, pat);
    cairo_rectangle(cr, rx, ry, rw, rh);
    cairo_fill(cr);
    cairo_pattern_destroy(pat);
    cairo_restore(cr);
}

static void lb_draw_1d_modules_cairo(cairo_t *cr, const char *bits, double bx, double by, double bw, double bh, double bwr) {
    if (!bits) return;
    size_t count = strlen(bits);
    if (count == 0 || bw <= 0.0 || bh <= 0.0) return;
    double mod_w = bw / (double)count;
    double clamped = fmin(fmax(0.0, bwr), mod_w * 0.08);
    double inset = clamped / 2.0;

    cairo_save(cr);
    cairo_set_antialias(cr, CAIRO_ANTIALIAS_NONE);
    cairo_set_source_rgb(cr, 0.0, 0.0, 0.0);

    int64_t run_start = -1;
    for (size_t i = 0; i <= count; i++) {
        if (i < count && bits[i] == '1') {
            if (run_start < 0) run_start = (int64_t)i;
        } else if (run_start >= 0) {
            double raw_w = (double)((int64_t)i - run_start) * mod_w;
            cairo_rectangle(cr, bx + (double)run_start * mod_w + inset, by, fmax(0.01, raw_w - clamped), bh);
            run_start = -1;
        }
    }
    cairo_fill(cr);
    cairo_restore(cr);
}

static void lb_draw_qr_matrix_cairo(cairo_t *cr, const char *bits, int size, double sx, double sy, double sw, double sh) {
    if (!bits || size <= 0 || (int)strlen(bits) < size * size || sw <= 0.0 || sh <= 0.0) return;
    double mod_w = sw / (double)size;
    double mod_h = sh / (double)size;

    cairo_save(cr);
    cairo_set_antialias(cr, CAIRO_ANTIALIAS_NONE);
    cairo_set_source_rgb(cr, 0.0, 0.0, 0.0);
    for (int r = 0; r < size; r++) {
        double y = sy + (double)r * mod_h;
        int run_start = -1;
        for (int c = 0; c <= size; c++) {
            if (c < size && bits[r * size + c] == '1') {
                if (run_start < 0) run_start = c;
            } else if (run_start >= 0) {
                cairo_rectangle(cr, sx + (double)run_start * mod_w, y, (double)(c - run_start) * mod_w, mod_h);
                run_start = -1;
            }
        }
    }
    cairo_fill(cr);
    cairo_restore(cr);
}

// Draws a LoyaltyBase card in top-down Cairo coordinates (origin at top-left of card rect).
static void lb_draw_card_cairo(
    cairo_t *cr,
    cairo_surface_t *art,
    const LbJson *card,
    const LbJson *tpl,
    double rx, double ry, double rw, double rh,
    bool rot180,
    double bwr_mm
) {
    double card_w_mm = lbj_num(tpl, "cardWidthMM", 85.60);
    double card_h_mm = lbj_num(tpl, "cardHeightMM", 53.98);
    if (rw <= 0.0 || rh <= 0.0 || card_w_mm <= 0.0 || card_h_mm <= 0.0) return;

    cairo_save(cr);
    if (rot180) {
        cairo_translate(cr, rx + rw / 2.0, ry + rh / 2.0);
        cairo_rotate(cr, M_PI);
        cairo_translate(cr, -(rx + rw / 2.0), -(ry + rh / 2.0));
    }

    double scale_x = rw / card_w_mm;
    double scale_y = rh / card_h_mm;

    double band_h_mm = lbj_num(tpl, "bandHeightMM", 19.0);
    double barcode_h_mm = lbj_num(tpl, "barcodeHeightMM", 12.2);
    double barcode_top_pad_mm = lbj_num(tpl, "barcodeTopPaddingMM", 1.3);
    double scrim_h_mm = lbj_num(tpl, "scrimHeightMM", 14.0);
    double id_base_mm = lbj_num(tpl, "identityBaselineOffsetMM", 2.0);
    double id_gap_mm = lbj_num(tpl, "identityGapMM", 6.0);
    double h_inset_mm = lbj_num(tpl, "horizontalInsetMM", 4.0);
    double name_cap_mm = lbj_num(tpl, "memberNameCapHeightMM", 2.6);
    double exp_cap_mm = lbj_num(tpl, "expiryCapHeightMM", 2.1);
    double num_cap_mm = lbj_num(tpl, "displayNumberCapHeightMM", 2.1);
    double num_band_h_mm = lbj_num(tpl, "displayNumberBandHeightMM", 5.5);
    double qr_panel_w_mm = lbj_num(tpl, "qrPanelWidthMM", 40.0);
    double qr_num_band_h_mm = lbj_num(tpl, "qrNumberBandHeightMM", 8.0);
    double qr_h_inset_mm = lbj_num(tpl, "qrHorizontalInsetMM", 2.5);

    const char *member_name = lbj_str(card, "memberName", "");
    const char *expiry = lbj_str(card, "expiryDisplay", NULL);
    if (expiry && expiry[0] == '\0') expiry = NULL;
    const char *display_num = lbj_str(card, "displayNumber", "");
    bool is_qr = lbj_bool(card, "isQR", false);

    const LbJson *placements = lbj_get(card, "placements");
    const char *tpl_id = lbj_str(tpl, "id", "");
    const LbJson *placement = (placements && tpl_id[0] != '\0') ? lbj_get(placements, tpl_id) : NULL;
    if (!placement || placement->type != LBJ_OBJ) placement = card;

    if (!is_qr) {
        lb_draw_artwork_aspect_fill(cr, art, rx, ry, rw, rh);

        double band_h = band_h_mm * scale_y;
        double band_y = ry + rh - band_h; // Bottom white band in top-down coords
        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_rectangle(cr, rx, band_y, rw, band_h);
        cairo_fill(cr);

        const char *bits = lbj_str(card, "barcodeBits", "");
        double left_quiet = lbj_num(placement, "leftQuietMM", 0.0);
        double bars_w = lbj_num(placement, "barsWidthMM", 0.0);
        if (bits[0] != '\0' && bars_w > 0.0) {
            double bars_h = barcode_h_mm * scale_y;
            double bars_y = band_y + barcode_top_pad_mm * scale_y;
            lb_draw_1d_modules_cairo(cr, bits, rx + left_quiet * scale_x, bars_y, bars_w * scale_x, bars_h, fmax(0.0, bwr_mm) * scale_x);
        }

        double scrim_h = scrim_h_mm * scale_y;
        lb_draw_scrim_topdown(cr, rx, band_y - scrim_h, rw, scrim_h);

        double baseline_y = band_y - id_base_mm * scale_y;
        double exp_w_mm = expiry ? lb_measure_text_mm(cr, expiry, exp_cap_mm, false, false, scale_y) : 0.0;
        double limit = expiry ? (card_w_mm - h_inset_mm * 2.0 - exp_w_mm - id_gap_mm) : (card_w_mm - h_inset_mm * 2.0);
        char *fitted = lb_fit_member_name(cr, member_name, name_cap_mm, fmax(0.0, limit), scale_y);
        lb_draw_text_baseline(cr, fitted, rx + h_inset_mm * scale_x, baseline_y, name_cap_mm, true, false, 1.0, scale_y);
        free(fitted);

        if (expiry) {
            double px_w = exp_w_mm * scale_y;
            lb_draw_text_baseline(cr, expiry, rx + rw - h_inset_mm * scale_x - px_w, baseline_y, exp_cap_mm, false, false, 1.0, scale_y);
        }

        double num_band_h = num_band_h_mm * scale_y;
        double num_band_y = ry + rh - num_band_h;
        double num_center_x = rx + rw / 2.0;
        double num_center_y = num_band_y + num_band_h / 2.0;
        double cap = num_cap_mm;
        double max_w_mm = fmax(1.0, card_w_mm - h_inset_mm * 2.0);
        double nw = lb_measure_text_mm(cr, display_num, cap, false, true, scale_y);
        if (nw > max_w_mm && nw > 0.0) {
            cap *= max_w_mm / nw;
            nw = max_w_mm;
        }
        double px_w = nw * scale_y;
        lb_draw_text_baseline(cr, display_num, num_center_x - px_w / 2.0, num_center_y + (cap * scale_y) / 2.0, cap, false, true, 0.0, scale_y);
    } else {
        double p_w_mm = fmin(qr_panel_w_mm, card_w_mm * 0.6);
        double art_w_mm = fmax(0.0, card_w_mm - p_w_mm);
        double p_w = p_w_mm * scale_x;
        double art_w = fmax(0.0, rw - p_w);

        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_rectangle(cr, rx, ry, rw, rh);
        cairo_fill(cr);

        lb_draw_artwork_aspect_fill(cr, art, rx, ry, art_w, rh);
        double scrim_h = scrim_h_mm * scale_y;
        lb_draw_scrim_topdown(cr, rx, ry + rh - scrim_h, art_w, scrim_h);

        double baseline_y = ry + rh - id_base_mm * scale_y;
        double gap = fmin(id_gap_mm, 4.0);
        double exp_w_mm = expiry ? lb_measure_text_mm(cr, expiry, exp_cap_mm, false, false, scale_y) : 0.0;
        double limit = expiry ? (art_w_mm - h_inset_mm * 2.0 - exp_w_mm - gap) : (art_w_mm - h_inset_mm * 2.0);
        char *fitted = lb_fit_member_name(cr, member_name, name_cap_mm, fmax(0.0, limit), scale_y);
        lb_draw_text_baseline(cr, fitted, rx + h_inset_mm * scale_x, baseline_y, name_cap_mm, true, false, 1.0, scale_y);
        free(fitted);

        if (expiry) {
            double px_w = exp_w_mm * scale_y;
            lb_draw_text_baseline(cr, expiry, rx + art_w - h_inset_mm * scale_x - px_w, baseline_y, exp_cap_mm, false, false, 1.0, scale_y);
        }

        double panel_x = rx + art_w;
        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_rectangle(cr, panel_x, ry, p_w, rh);
        cairo_fill(cr);

        double num_band_h = qr_num_band_h_mm * scale_y;
        double qr_region_h = fmax(0.0, rh - num_band_h);

        const char *qr_bits = lbj_str(card, "qrBits", "");
        int qr_size = (int)lbj_num(card, "qrSize", 0.0);
        double sym_side_mm = lbj_num(placement, "qrSymbolSideMM", 0.0);
        if (qr_size > 0 && sym_side_mm > 0.0) {
            double sw = sym_side_mm * scale_x;
            double sh = sym_side_mm * scale_y;
            double sx = panel_x + (p_w - sw) / 2.0;
            double sy = ry + (qr_region_h - sh) / 2.0;
            lb_draw_qr_matrix_cairo(cr, qr_bits, qr_size, sx, sy, sw, sh);
        }

        // Collapse newlines/tabs in display number
        size_t dlen = strlen(display_num);
        char *clean = (char *)malloc(dlen + 1);
        if (clean) {
            for (size_t i = 0; i < dlen; i++) {
                char c = display_num[i];
                clean[i] = (c == '\r' || c == '\n' || c == '\t') ? ' ' : c;
            }
            clean[dlen] = '\0';
            char *single = lb_trim_copy(clean);
            free(clean);
            if (single && single[0] != '\0' && p_w > qr_h_inset_mm * 2.0 * scale_x && num_band_h > 0.0) {
                double max_w_mm = fmax(1.0, p_w_mm - qr_h_inset_mm * 2.0);
                double base_cap = num_cap_mm * 0.85;
                double min_cap = fmax(1.1, base_cap * 0.60);
                double cap = base_cap;
                double nw = lb_measure_text_mm(cr, single, cap, false, true, scale_y);
                if (nw > max_w_mm && nw > 0.0) {
                    cap = fmax(min_cap, base_cap * (max_w_mm / nw));
                    nw = lb_measure_text_mm(cr, single, cap, false, true, scale_y);
                }
                char *rendered = lb_middle_truncate(cr, single, cap, max_w_mm, scale_y);
                nw = lb_measure_text_mm(cr, rendered, cap, false, true, scale_y);
                double px_w = nw * scale_y;
                double num_center_x = panel_x + p_w / 2.0;
                double num_center_y = ry + rh - num_band_h / 2.0;
                lb_draw_text_baseline(cr, rendered, num_center_x - px_w / 2.0, num_center_y + (cap * scale_y) / 2.0, cap, false, true, 0.0, scale_y);
                free(rendered);
            }
            free(single);
        }
    }

    cairo_restore(cr);
}

int32_t lb_render_card_rgba(
    const uint8_t *art_rgba,
    size_t art_len,
    int32_t art_w,
    int32_t art_h,
    const uint8_t *params_json,
    size_t params_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    if (!params_json || params_len == 0 || !out_meta || meta_len < 4) return -1;
    LbJson *params = lbj_parse(params_json, params_len);
    if (!params || params->type != LBJ_OBJ) {
        lbj_free(params);
        return -1;
    }

    const LbJson *tpl = lbj_get(params, "template");
    double ppm = lbj_num(params, "ppm", 8.0);
    if (!isfinite(ppm) || ppm <= 0.0) ppm = 1.0;
    double card_w_mm = lbj_num(tpl, "cardWidthMM", 85.60);
    double card_h_mm = lbj_num(tpl, "cardHeightMM", 53.98);
    int w = (int)fmax(1.0, round(card_w_mm * ppm));
    int h = (int)fmax(1.0, round(card_h_mm * ppm));

    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    if (!surf || cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        if (surf) cairo_surface_destroy(surf);
        lbj_free(params);
        return -1;
    }

    cairo_t *cr = cairo_create(surf);
    cairo_surface_t *art = lb_cairo_surface_from_rgba(art_rgba, art_len, art_w, art_h);
    bool rot180 = lbj_bool(params, "rotation180", false);
    double bwr_mm = lbj_num(params, "bwrMM", 0.0);

    lb_draw_card_cairo(cr, art, params, tpl, 0.0, 0.0, (double)w, (double)h, rot180, bwr_mm);

    if (art) cairo_surface_destroy(art);
    cairo_destroy(cr);
    cairo_surface_flush(surf);

    size_t total = (size_t)w * (size_t)h * 4;
    uint8_t *buf = (uint8_t *)malloc(total);
    if (!buf) {
        cairo_surface_destroy(surf);
        lbj_free(params);
        return -1;
    }

    const uint8_t *src = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf);
    for (int y = 0; y < h; y++) {
        const uint32_t *row = (const uint32_t *)(src + (size_t)y * (size_t)stride);
        uint8_t *out_row = buf + (size_t)y * (size_t)w * 4;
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

    cairo_surface_destroy(surf);
    lbj_free(params);

    out_meta[0] = (uint64_t)(uintptr_t)buf;
    out_meta[1] = (uint64_t)total;
    out_meta[2] = (uint64_t)w;
    out_meta[3] = (uint64_t)h;
    return 0;
}

// --- Subprocess helper (safe fork+execvp without shell) ---

static char *lb_run_capture(char *const argv[], int *out_exit) {
    int pipefd[2];
    if (pipe(pipefd) != 0) return NULL;
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return NULL;
    }
    if (pid == 0) {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        execvp(argv[0], argv);
        _exit(127);
    }
    close(pipefd[1]);
    LbBuf b;
    lb_buf_init(&b);
    char chunk[1024];
    ssize_t n;
    while ((n = read(pipefd[0], chunk, sizeof(chunk))) > 0) {
        lb_buf_push_mem(&b, chunk, (size_t)n);
        if (b.len > 4 * 1024 * 1024) break;
    }
    close(pipefd[0]);
    int status = 0;
    waitpid(pid, &status, 0);
    if (out_exit) {
        *out_exit = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    }
    if (!b.data) return strdup("");
    return b.data;
}

static char *lb_default_cups_printer(void) {
    char *argv[] = { "lpstat", "-d", NULL };
    int rc = -1;
    char *out = lb_run_capture(argv, &rc);
    if (!out || rc != 0) {
        free(out);
        return strdup("");
    }
    // Format: "system default destination: PrinterName\n"
    char *colon = strchr(out, ':');
    if (!colon) {
        free(out);
        return strdup("");
    }
    char *res = lb_trim_copy(colon + 1);
    free(out);
    return res ? res : strdup("");
}

int32_t lb_current_printer_ppd(uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) return -1;
    char *name = lb_default_cups_printer();
    char *ppd_data = NULL;
    if (name && name[0] != '\0') {
        char ppd_path[512];
        snprintf(ppd_path, sizeof(ppd_path), "/etc/cups/ppd/%s.ppd", name);
        FILE *f = fopen(ppd_path, "rb");
        if (f) {
            fseek(f, 0, SEEK_END);
            long sz = ftell(f);
            if (sz > 0 && sz < 2 * 1024 * 1024) {
                fseek(f, 0, SEEK_SET);
                ppd_data = (char *)malloc((size_t)sz + 1);
                if (ppd_data) {
                    size_t got = fread(ppd_data, 1, (size_t)sz, f);
                    ppd_data[got] = '\0';
                }
            }
            fclose(f);
        }
    }
    LbBuf b;
    lb_buf_init(&b);
    lb_buf_push_str(&b, "{\"name\":");
    lb_buf_push_json_str(&b, name ? name : "");
    lb_buf_push_str(&b, ",\"type\":\"CUPS\",\"ppd\":");
    lb_buf_push_json_str(&b, ppd_data ? ppd_data : "");
    lb_buf_push_ch(&b, '}');
    free(name);
    free(ppd_data);
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

int32_t lb_list_printers(uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) return -1;
    char *def = lb_default_cups_printer();
    char *argv[] = { "lpstat", "-e", NULL };
    int rc = -1;
    char *raw = lb_run_capture(argv, &rc);

    LbBuf b;
    lb_buf_init(&b);
    lb_buf_push_str(&b, "{\"default\":");
    lb_buf_push_json_str(&b, def ? def : "");
    lb_buf_push_str(&b, ",\"printers\":[");
    bool first = true;
    if (raw && rc == 0) {
        char *saveptr = NULL;
        char *line = strtok_r(raw, "\r\n", &saveptr);
        while (line) {
            char *t = lb_trim_copy(line);
            if (t && t[0] != '\0') {
                if (!first) lb_buf_push_ch(&b, ',');
                lb_buf_push_json_str(&b, t);
                first = false;
            }
            free(t);
            line = strtok_r(NULL, "\r\n", &saveptr);
        }
    }
    lb_buf_push_str(&b, "]}");
    free(def);
    free(raw);
    return lb_buf_finish_meta(&b, out_meta, meta_len);
}

// --- Vector PDF imposition & printing (renders layout computed by core/src/print/layout.blood) ---

static void lb_stroke_segments_mm(
    cairo_t *cr,
    const LbJson *segs,
    double off_x_mm,
    double off_y_mm,
    double gray,
    double lw,
    bool dashed
) {
    if (!segs || segs->type != LBJ_ARR || segs->count == 0) return;
    cairo_save(cr);
    cairo_set_source_rgb(cr, gray, gray, gray);
    cairo_set_line_width(cr, lw);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_BUTT);
    if (dashed) {
        double pat[2] = { 4.0, 3.0 };
        cairo_set_dash(cr, pat, 2, 0.0);
    }
    for (size_t i = 0; i < segs->count; i++) {
        const LbJson *seg = segs->items[i];
        if (!seg || seg->type != LBJ_ARR || seg->count < 4) continue;
        double x1 = seg->items[0]->type == LBJ_NUM ? seg->items[0]->nval : 0.0;
        double y1 = seg->items[1]->type == LBJ_NUM ? seg->items[1]->nval : 0.0;
        double x2 = seg->items[2]->type == LBJ_NUM ? seg->items[2]->nval : 0.0;
        double y2 = seg->items[3]->type == LBJ_NUM ? seg->items[3]->nval : 0.0;
        cairo_move_to(cr, lb_pts_from_mm(off_x_mm + x1), lb_pts_from_mm(off_y_mm + y1));
        cairo_line_to(cr, lb_pts_from_mm(off_x_mm + x2), lb_pts_from_mm(off_y_mm + y2));
    }
    cairo_stroke(cr);
    cairo_restore(cr);
}

static const LbJson *lb_find_tpl(const LbJson *templates, const char *tpl_id) {
    if (!templates || templates->type != LBJ_ARR) return NULL;
    for (size_t i = 0; i < templates->count; i++) {
        const char *id = lbj_str(templates->items[i], "id", "");
        if (tpl_id && strcmp(id, tpl_id) == 0) return templates->items[i];
    }
    return templates->count > 0 ? templates->items[0] : NULL;
}

int32_t lb_print_cards_panel(
    const uint8_t *job_json,
    size_t job_len,
    const uint8_t *images_blob,
    size_t images_len,
    uint64_t *out_meta,
    size_t meta_len
) {
    if (!job_json || job_len == 0 || !out_meta || meta_len < 2) return -1;
    LbJson *job = lbj_parse(job_json, job_len);
    if (!job || job->type != LBJ_OBJ) {
        lbj_free(job);
        return -1;
    }

    const LbJson *templates = lbj_get(job, "templates");
    const LbJson *cards = lbj_get(job, "cards");
    const char *tpl_id = lbj_str(job, "initialTemplateId", "compact");
    const LbJson *tpl = lb_find_tpl(templates, tpl_id);
    if (!tpl || !cards || cards->type != LBJ_ARR || cards->count == 0) {
        LbBuf err;
        lb_buf_init(&err);
        lb_buf_push_str(&err, "{\"printed\":false,\"selectedTemplateId\":");
        lb_buf_push_json_str(&err, tpl_id);
        lb_buf_push_str(&err, ",\"error\":\"No cards to print.\"}");
        lbj_free(job);
        return lb_buf_finish_meta(&err, out_meta, meta_len);
    }

    const char *bc_warn = lbj_str(tpl, "barcodeWarning", "");
    if (bc_warn[0] != '\0') {
        LbBuf err;
        lb_buf_init(&err);
        lb_buf_push_str(&err, "{\"printed\":false,\"selectedTemplateId\":");
        lb_buf_push_json_str(&err, tpl_id);
        lb_buf_push_str(&err, ",\"error\":");
        lb_buf_push_json_str(&err, bc_warn);
        lb_buf_push_ch(&err, '}');
        lbj_free(job);
        return lb_buf_finish_meta(&err, out_meta, meta_len);
    }

    const LbJson *layout_pages = lbj_get(job, "layoutPages");
    bool paper_too_small = lbj_bool(job, "paperTooSmall", false);
    if (paper_too_small || !layout_pages || layout_pages->type != LBJ_ARR || layout_pages->count == 0) {
        LbBuf err;
        lb_buf_init(&err);
        lb_buf_push_str(&err, "{\"printed\":false,\"selectedTemplateId\":");
        lb_buf_push_json_str(&err, tpl_id);
        lb_buf_push_str(&err, ",\"error\":\"Selected template does not fit on the chosen paper size.\"}");
        lbj_free(job);
        return lb_buf_finish_meta(&err, out_meta, meta_len);
    }

    double bwr_mm = lbj_num(job, "bwrMM", 0.02);
    double paper_w = lbj_num(job, "paperWidthMM", 210.0);
    double paper_h = lbj_num(job, "paperHeightMM", 297.0);
    double img_x = lbj_num(job, "imageableXMM", 6.0);
    double img_y = lbj_num(job, "imageableYMM", 6.0);
    const char *printer_name = lbj_str(job, "printerName", "");
    bool open_pdf_only = lbj_bool(job, "openPdfOnly", false);
    const LbJson *ppd_settings = lbj_get(job, "ppdSettings");

    // Decode card artworks
    size_t count = cards->count;
    cairo_surface_t **arts = (cairo_surface_t **)calloc(count, sizeof(cairo_surface_t *));
    if (!arts) {
        lbj_free(job);
        return -1;
    }
    for (size_t i = 0; i < count; i++) {
        const LbJson *c = cards->items[i];
        size_t off = (size_t)lbj_num(c, "imgOffset", 0.0);
        size_t len = (size_t)lbj_num(c, "imgLen", 0.0);
        int32_t w = (int32_t)lbj_num(c, "imgW", 0.0);
        int32_t h = (int32_t)lbj_num(c, "imgH", 0.0);
        if (images_blob && len > 0 && off + len <= images_len) {
            arts[i] = lb_cairo_surface_from_rgba(images_blob + off, len, w, h);
        }
    }

    // Create print-ready PDF in user cache or /tmp
    char pdf_path[512];
    const char *tmpdir = getenv("XDG_RUNTIME_DIR");
    if (!tmpdir || tmpdir[0] == '\0') tmpdir = "/tmp";
    snprintf(pdf_path, sizeof(pdf_path), "%s/loyaltybase-print-%ld-%ld.pdf", tmpdir, (long)getpid(), (long)time(NULL));

    double page_w_pt = lb_pts_from_mm(paper_w);
    double page_h_pt = lb_pts_from_mm(paper_h);
    cairo_surface_t *pdf = cairo_pdf_surface_create(pdf_path, page_w_pt, page_h_pt);
    if (!pdf || cairo_surface_status(pdf) != CAIRO_STATUS_SUCCESS) {
        if (pdf) cairo_surface_destroy(pdf);
        for (size_t i = 0; i < count; i++) if (arts[i]) cairo_surface_destroy(arts[i]);
        free(arts);
        lbj_free(job);
        return -1;
    }
    cairo_t *cr = cairo_create(pdf);

    for (size_t pi = 0; pi < layout_pages->count; pi++) {
        const LbJson *page = layout_pages->items[pi];
        const LbJson *placed_cards = lbj_get(page, "cards");
        if (placed_cards && placed_cards->type == LBJ_ARR) {
            for (size_t ci = 0; ci < placed_cards->count; ci++) {
                const LbJson *pc = placed_cards->items[ci];
                int64_t cidx = (int64_t)lbj_num(pc, "cardIndex", -1.0);
                if (cidx < 0 || (size_t)cidx >= count) continue;
                double rx = lbj_num(pc, "x", 0.0);
                double ry = lbj_num(pc, "y", 0.0);
                double rw = lbj_num(pc, "w", 0.0);
                double rh = lbj_num(pc, "h", 0.0);
                bool rot180 = lbj_bool(pc, "rot180", false);
                lb_draw_card_cairo(
                    cr,
                    arts[(size_t)cidx],
                    cards->items[(size_t)cidx],
                    tpl,
                    lb_pts_from_mm(img_x + rx),
                    lb_pts_from_mm(img_y + ry),
                    lb_pts_from_mm(rw),
                    lb_pts_from_mm(rh),
                    rot180,
                    bwr_mm
                );
                lb_stroke_segments_mm(cr, lbj_get(pc, "cropMarks"), img_x, img_y, 0.0, 0.25, false);
            }
        }
        lb_stroke_segments_mm(cr, lbj_get(page, "targetCrops"), img_x, img_y, 0.0, 0.25, false);
        lb_stroke_segments_mm(cr, lbj_get(page, "foldMarks"), img_x, img_y, 0.55, 0.5, false);
        lb_stroke_segments_mm(cr, lbj_get(page, "trimMarks"), img_x, img_y, 0.25, 0.5, true);
        cairo_show_page(cr);
    }

    cairo_destroy(cr);
    cairo_surface_finish(pdf);
    cairo_surface_destroy(pdf);

    for (size_t i = 0; i < count; i++) if (arts[i]) cairo_surface_destroy(arts[i]);
    free(arts);

    bool printed = false;
    bool keep_pdf = true;
    char err_msg[256] = "";
    if (open_pdf_only) {
        // Open generated print-ready PDF in user's default viewer (e.g., Evince / Zathura / Chromium)
        pid_t pid = fork();
        if (pid == 0) {
            int dn = open("/dev/null", O_RDWR);
            if (dn >= 0) { dup2(dn, 0); dup2(dn, 1); dup2(dn, 2); close(dn); }
            char *argv[] = { "xdg-open", pdf_path, NULL };
            execvp(argv[0], argv);
            _exit(127);
        }
        printed = true;
    } else {
        // Submit to CUPS via `lp` at exact 100% scale (no fit-to-page distortion) with resolved PPD options
        char media_opt[64];
        if (fabs(paper_w - 215.9) < 2.0 && fabs(paper_h - 279.4) < 2.0) {
            snprintf(media_opt, sizeof(media_opt), "media=Letter");
        } else {
            snprintf(media_opt, sizeof(media_opt), "media=A4");
        }

        size_t ppd_count = (ppd_settings && ppd_settings->type == LBJ_ARR) ? ppd_settings->count : 0;
        size_t argv_cap = 16 + ppd_count * 2;
        char **lp_argv = (char **)calloc(argv_cap, sizeof(char *));
        char **owned_opts = ppd_count > 0 ? (char **)calloc(ppd_count, sizeof(char *)) : NULL;
        size_t owned_n = 0;
        int argc = 0;

        if (lp_argv) {
            lp_argv[argc++] = "lp";
            if (printer_name && printer_name[0] != '\0') {
                lp_argv[argc++] = "-d";
                lp_argv[argc++] = (char *)printer_name;
            }
            lp_argv[argc++] = "-t";
            lp_argv[argc++] = "LoyaltyBase Cards";
            lp_argv[argc++] = "-o";
            lp_argv[argc++] = media_opt;
            lp_argv[argc++] = "-o";
            lp_argv[argc++] = "print-scaling=none";

            if (owned_opts) {
                for (size_t i = 0; i < ppd_count; i++) {
                    const LbJson *kv = ppd_settings->items[i];
                    const char *k = lbj_str(kv, "key", "");
                    const char *v = lbj_str(kv, "value", "");
                    if (k[0] == '\0' || v[0] == '\0') continue;
                    size_t n = strlen(k) + 1 + strlen(v) + 1;
                    char *opt = (char *)malloc(n);
                    if (!opt) continue;
                    snprintf(opt, n, "%s=%s", k, v);
                    owned_opts[owned_n++] = opt;
                    lp_argv[argc++] = "-o";
                    lp_argv[argc++] = opt;
                }
            }
            lp_argv[argc++] = pdf_path;
            lp_argv[argc] = NULL;
        }

        int rc = -1;
        char *out = lp_argv ? lb_run_capture(lp_argv, &rc) : NULL;
        free(out);
        for (size_t i = 0; i < owned_n; i++) free(owned_opts[i]);
        free(owned_opts);
        free(lp_argv);

        if (rc == 0) {
            unlink(pdf_path);
            keep_pdf = false;
            printed = true;
        } else {
            // Fall back to opening the PDF so the user can print from their PDF viewer
            pid_t pid = fork();
            if (pid == 0) {
                int dn = open("/dev/null", O_RDWR);
                if (dn >= 0) { dup2(dn, 0); dup2(dn, 1); dup2(dn, 2); close(dn); }
                char *argv[] = { "xdg-open", pdf_path, NULL };
                execvp(argv[0], argv);
                _exit(127);
            }
            snprintf(err_msg, sizeof(err_msg), "CUPS printer unavailable; opened print-ready PDF instead.");
            printed = true;
        }
    }

    LbBuf res;
    lb_buf_init(&res);
    lb_buf_push_str(&res, "{\"printed\":");
    lb_buf_push_str(&res, printed ? "true" : "false");
    lb_buf_push_str(&res, ",\"selectedTemplateId\":");
    lb_buf_push_json_str(&res, tpl_id);
    lb_buf_push_str(&res, ",\"pdfPath\":");
    lb_buf_push_json_str(&res, keep_pdf ? pdf_path : "");
    lb_buf_push_str(&res, ",\"error\":");
    lb_buf_push_json_str(&res, err_msg);
    lb_buf_push_ch(&res, '}');
    lbj_free(job);
    return lb_buf_finish_meta(&res, out_meta, meta_len);
}
