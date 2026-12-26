#ifndef LB_JSON_MIN_H
#define LB_JSON_MIN_H

#include <ctype.h>
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// --- Dynamic byte buffer for JSON construction ---

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} LbBuf;

static inline void lb_buf_init(LbBuf *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static inline bool lb_buf_reserve(LbBuf *b, size_t extra) {
    if (b->len + extra + 1 <= b->cap) return true;
    size_t ncap = b->cap ? b->cap * 2 : 256;
    while (ncap < b->len + extra + 1) ncap *= 2;
    char *nd = (char *)realloc(b->data, ncap);
    if (!nd) return false;
    b->data = nd;
    b->cap = ncap;
    return true;
}

static inline void lb_buf_push_mem(LbBuf *b, const void *src, size_t n) {
    if (n == 0) return;
    if (!lb_buf_reserve(b, n)) return;
    memcpy(b->data + b->len, src, n);
    b->len += n;
    b->data[b->len] = '\0';
}

static inline void lb_buf_push_str(LbBuf *b, const char *s) {
    if (!s) return;
    lb_buf_push_mem(b, s, strlen(s));
}

static inline void lb_buf_push_ch(LbBuf *b, char c) {
    lb_buf_push_mem(b, &c, 1);
}

static inline void lb_buf_push_json_str(LbBuf *b, const char *s) {
    lb_buf_push_ch(b, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            unsigned char c = *p;
            if (c == '"') lb_buf_push_str(b, "\\\"");
            else if (c == '\\') lb_buf_push_str(b, "\\\\");
            else if (c == '\b') lb_buf_push_str(b, "\\b");
            else if (c == '\f') lb_buf_push_str(b, "\\f");
            else if (c == '\n') lb_buf_push_str(b, "\\n");
            else if (c == '\r') lb_buf_push_str(b, "\\r");
            else if (c == '\t') lb_buf_push_str(b, "\\t");
            else if (c < 0x20) {
                char esc[8];
                snprintf(esc, sizeof(esc), "\\u%04x", (unsigned int)c);
                lb_buf_push_str(b, esc);
            } else {
                lb_buf_push_ch(b, (char)c);
            }
        }
    }
    lb_buf_push_ch(b, '"');
}

static inline void lb_buf_push_num(LbBuf *b, double v) {
    if (!isfinite(v)) v = 0.0;
    char tmp[64];
    snprintf(tmp, sizeof(tmp), "%.6g", v);
    lb_buf_push_str(b, tmp);
}

static inline void lb_buf_push_i64(LbBuf *b, int64_t v) {
    char tmp[64];
    snprintf(tmp, sizeof(tmp), "%lld", (long long)v);
    lb_buf_push_str(b, tmp);
}

static inline int32_t lb_buf_finish_meta(LbBuf *b, uint64_t *out_meta, size_t meta_len) {
    if (!out_meta || meta_len < 2) {
        free(b->data);
        b->data = NULL;
        b->len = 0;
        b->cap = 0;
        return -1;
    }
    if (!b->data) {
        b->data = (char *)malloc(1);
        if (!b->data) return -1;
        b->data[0] = '\0';
        b->len = 0;
    }
    out_meta[0] = (uint64_t)(uintptr_t)b->data;
    out_meta[1] = (uint64_t)b->len;
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
    return 0;
}

// --- Minimal JSON DOM parser ---

typedef enum {
    LBJ_NULL = 0,
    LBJ_BOOL,
    LBJ_NUM,
    LBJ_STR,
    LBJ_ARR,
    LBJ_OBJ
} LbJsonType;

typedef struct LbJson LbJson;

struct LbJson {
    LbJsonType type;
    bool bval;
    double nval;
    char *sval;
    size_t slen;
    char **keys;
    LbJson **items;
    size_t count;
    size_t cap;
};

static inline void lbj_free(LbJson *v) {
    if (!v) return;
    free(v->sval);
    if (v->keys) {
        for (size_t i = 0; i < v->count; i++) free(v->keys[i]);
        free(v->keys);
    }
    if (v->items) {
        for (size_t i = 0; i < v->count; i++) lbj_free(v->items[i]);
        free(v->items);
    }
    free(v);
}

typedef struct {
    const char *s;
    size_t len;
    size_t pos;
} LbJsonParser;

static inline void lbjp_skip_ws(LbJsonParser *p) {
    while (p->pos < p->len) {
        char c = p->s[p->pos];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') p->pos++;
        else break;
    }
}

static inline int lbjp_hex(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static inline void lbjp_push_utf8(LbBuf *out, uint32_t cp) {
    if (cp <= 0x7F) {
        lb_buf_push_ch(out, (char)cp);
    } else if (cp <= 0x7FF) {
        lb_buf_push_ch(out, (char)(0xC0 | (cp >> 6)));
        lb_buf_push_ch(out, (char)(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
        lb_buf_push_ch(out, (char)(0xE0 | (cp >> 12)));
        lb_buf_push_ch(out, (char)(0x80 | ((cp >> 6) & 0x3F)));
        lb_buf_push_ch(out, (char)(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
        lb_buf_push_ch(out, (char)(0xF0 | (cp >> 18)));
        lb_buf_push_ch(out, (char)(0x80 | ((cp >> 12) & 0x3F)));
        lb_buf_push_ch(out, (char)(0x80 | ((cp >> 6) & 0x3F)));
        lb_buf_push_ch(out, (char)(0x80 | (cp & 0x3F)));
    }
}

static inline char *lbjp_parse_raw_str(LbJsonParser *p, size_t *out_len) {
    if (p->pos >= p->len || p->s[p->pos] != '"') return NULL;
    p->pos++;
    LbBuf b;
    lb_buf_init(&b);
    lb_buf_reserve(&b, 16);
    while (p->pos < p->len) {
        char c = p->s[p->pos++];
        if (c == '"') {
            if (out_len) *out_len = b.len;
            if (!b.data) {
                b.data = (char *)calloc(1, 1);
            }
            return b.data;
        }
        if (c == '\\') {
            if (p->pos >= p->len) break;
            char e = p->s[p->pos++];
            switch (e) {
                case '"': lb_buf_push_ch(&b, '"'); break;
                case '\\': lb_buf_push_ch(&b, '\\'); break;
                case '/': lb_buf_push_ch(&b, '/'); break;
                case 'b': lb_buf_push_ch(&b, '\b'); break;
                case 'f': lb_buf_push_ch(&b, '\f'); break;
                case 'n': lb_buf_push_ch(&b, '\n'); break;
                case 'r': lb_buf_push_ch(&b, '\r'); break;
                case 't': lb_buf_push_ch(&b, '\t'); break;
                case 'u': {
                    if (p->pos + 4 <= p->len) {
                        int h0 = lbjp_hex(p->s[p->pos]);
                        int h1 = lbjp_hex(p->s[p->pos + 1]);
                        int h2 = lbjp_hex(p->s[p->pos + 2]);
                        int h3 = lbjp_hex(p->s[p->pos + 3]);
                        if (h0 >= 0 && h1 >= 0 && h2 >= 0 && h3 >= 0) {
                            uint32_t cp = (uint32_t)((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
                            p->pos += 4;
                            if (cp >= 0xD800 && cp <= 0xDBFF && p->pos + 6 <= p->len &&
                                p->s[p->pos] == '\\' && p->s[p->pos + 1] == 'u') {
                                int l0 = lbjp_hex(p->s[p->pos + 2]);
                                int l1 = lbjp_hex(p->s[p->pos + 3]);
                                int l2 = lbjp_hex(p->s[p->pos + 4]);
                                int l3 = lbjp_hex(p->s[p->pos + 5]);
                                if (l0 >= 0 && l1 >= 0 && l2 >= 0 && l3 >= 0) {
                                    uint32_t lo = (uint32_t)((l0 << 12) | (l1 << 8) | (l2 << 4) | l3);
                                    if (lo >= 0xDC00 && lo <= 0xDFFF) {
                                        cp = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                                        p->pos += 6;
                                    }
                                }
                            }
                            lbjp_push_utf8(&b, cp);
                        }
                    }
                    break;
                }
                default: lb_buf_push_ch(&b, e); break;
            }
        } else {
            lb_buf_push_ch(&b, c);
        }
    }
    free(b.data);
    return NULL;
}

static inline LbJson *lbjp_parse_val(LbJsonParser *p, int depth);

static inline LbJson *lbjp_parse_val(LbJsonParser *p, int depth) {
    if (depth > 64) return NULL;
    lbjp_skip_ws(p);
    if (p->pos >= p->len) return NULL;
    char c = p->s[p->pos];
    if (c == '"') {
        size_t slen = 0;
        char *str = lbjp_parse_raw_str(p, &slen);
        if (!str) return NULL;
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) { free(str); return NULL; }
        v->type = LBJ_STR;
        v->sval = str;
        v->slen = slen;
        return v;
    }
    if (c == '{') {
        p->pos++;
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) return NULL;
        v->type = LBJ_OBJ;
        lbjp_skip_ws(p);
        if (p->pos < p->len && p->s[p->pos] == '}') {
            p->pos++;
            return v;
        }
        while (p->pos < p->len) {
            lbjp_skip_ws(p);
            char *k = lbjp_parse_raw_str(p, NULL);
            if (!k) { lbj_free(v); return NULL; }
            lbjp_skip_ws(p);
            if (p->pos >= p->len || p->s[p->pos] != ':') { free(k); lbj_free(v); return NULL; }
            p->pos++;
            LbJson *child = lbjp_parse_val(p, depth + 1);
            if (!child) { free(k); lbj_free(v); return NULL; }
            if (v->count == v->cap) {
                size_t nc = v->cap ? v->cap * 2 : 8;
                char **nk = (char **)realloc(v->keys, nc * sizeof(char *));
                LbJson **ni = (LbJson **)realloc(v->items, nc * sizeof(LbJson *));
                if (!nk || !ni) {
                    if (nk) v->keys = nk;
                    if (ni) v->items = ni;
                    free(k); lbj_free(child); lbj_free(v);
                    return NULL;
                }
                v->keys = nk;
                v->items = ni;
                v->cap = nc;
            }
            v->keys[v->count] = k;
            v->items[v->count] = child;
            v->count++;
            lbjp_skip_ws(p);
            if (p->pos < p->len && p->s[p->pos] == ',') {
                p->pos++;
                continue;
            }
            if (p->pos < p->len && p->s[p->pos] == '}') {
                p->pos++;
                return v;
            }
            lbj_free(v);
            return NULL;
        }
        lbj_free(v);
        return NULL;
    }
    if (c == '[') {
        p->pos++;
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) return NULL;
        v->type = LBJ_ARR;
        lbjp_skip_ws(p);
        if (p->pos < p->len && p->s[p->pos] == ']') {
            p->pos++;
            return v;
        }
        while (p->pos < p->len) {
            LbJson *child = lbjp_parse_val(p, depth + 1);
            if (!child) { lbj_free(v); return NULL; }
            if (v->count == v->cap) {
                size_t nc = v->cap ? v->cap * 2 : 8;
                LbJson **ni = (LbJson **)realloc(v->items, nc * sizeof(LbJson *));
                if (!ni) { lbj_free(child); lbj_free(v); return NULL; }
                v->items = ni;
                v->cap = nc;
            }
            v->items[v->count++] = child;
            lbjp_skip_ws(p);
            if (p->pos < p->len && p->s[p->pos] == ',') {
                p->pos++;
                continue;
            }
            if (p->pos < p->len && p->s[p->pos] == ']') {
                p->pos++;
                return v;
            }
            lbj_free(v);
            return NULL;
        }
        lbj_free(v);
        return NULL;
    }
    if (p->pos + 4 <= p->len && memcmp(p->s + p->pos, "true", 4) == 0) {
        p->pos += 4;
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) return NULL;
        v->type = LBJ_BOOL;
        v->bval = true;
        return v;
    }
    if (p->pos + 5 <= p->len && memcmp(p->s + p->pos, "false", 5) == 0) {
        p->pos += 5;
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) return NULL;
        v->type = LBJ_BOOL;
        v->bval = false;
        return v;
    }
    if (p->pos + 4 <= p->len && memcmp(p->s + p->pos, "null", 4) == 0) {
        p->pos += 4;
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) return NULL;
        v->type = LBJ_NULL;
        return v;
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        size_t start = p->pos;
        if (p->s[p->pos] == '-') p->pos++;
        while (p->pos < p->len && isdigit((unsigned char)p->s[p->pos])) p->pos++;
        if (p->pos < p->len && p->s[p->pos] == '.') {
            p->pos++;
            while (p->pos < p->len && isdigit((unsigned char)p->s[p->pos])) p->pos++;
        }
        if (p->pos < p->len && (p->s[p->pos] == 'e' || p->s[p->pos] == 'E')) {
            p->pos++;
            if (p->pos < p->len && (p->s[p->pos] == '+' || p->s[p->pos] == '-')) p->pos++;
            while (p->pos < p->len && isdigit((unsigned char)p->s[p->pos])) p->pos++;
        }
        size_t nlen = p->pos - start;
        char tmp[128];
        if (nlen >= sizeof(tmp)) nlen = sizeof(tmp) - 1;
        memcpy(tmp, p->s + start, nlen);
        tmp[nlen] = '\0';
        LbJson *v = (LbJson *)calloc(1, sizeof(LbJson));
        if (!v) return NULL;
        v->type = LBJ_NUM;
        v->nval = strtod(tmp, NULL);
        return v;
    }
    return NULL;
}

static inline LbJson *lbj_parse(const uint8_t *data, size_t len) {
    if (!data || len == 0) return NULL;
    LbJsonParser p = { (const char *)data, len, 0 };
    return lbjp_parse_val(&p, 0);
}

static inline const LbJson *lbj_get(const LbJson *obj, const char *key) {
    if (!obj || obj->type != LBJ_OBJ || !key) return NULL;
    for (size_t i = 0; i < obj->count; i++) {
        if (strcmp(obj->keys[i], key) == 0) return obj->items[i];
    }
    return NULL;
}

static inline double lbj_num(const LbJson *obj, const char *key, double fallback) {
    const LbJson *v = lbj_get(obj, key);
    if (v && v->type == LBJ_NUM && isfinite(v->nval)) return v->nval;
    return fallback;
}

static inline bool lbj_bool(const LbJson *obj, const char *key, bool fallback) {
    const LbJson *v = lbj_get(obj, key);
    if (v && v->type == LBJ_BOOL) return v->bval;
    return fallback;
}

static inline const char *lbj_str(const LbJson *obj, const char *key, const char *fallback) {
    const LbJson *v = lbj_get(obj, key);
    if (v && v->type == LBJ_STR && v->sval) return v->sval;
    return fallback;
}

#endif
