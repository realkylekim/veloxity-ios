#include "sm.h"
#include <string.h>

void w_raw(sm_w *w, const void *d, size_t n) { if (w->bad || w->cap - w->n < n) { w->bad = true; return; } if (n) memcpy(w->p + w->n, d, n); w->n += n; }
static void head(sm_w *w, uint8_t kind, uint64_t v) {
    uint8_t b[9]; int size = v < 24 ? 0 : v <= 0xff ? 1 : v <= 0xffff ? 2 : v <= 0xffffffff ? 4 : 8;
    b[0] = kind << 5 | (size == 0 ? (uint8_t)v : size == 1 ? 24 : size == 2 ? 25 : size == 4 ? 26 : 27);
    for (int i = 0; i < size; i++) b[1 + i] = v >> 8 * (size - 1 - i);
    w_raw(w, b, 1 + size);
}
void w_num(sm_w *w, uint64_t v) { head(w, 0, v); }
void w_int(sm_w *w, int64_t v) { if (v < 0) head(w, 1, (uint64_t)(-1 - v)); else head(w, 0, (uint64_t)v); }
void w_arr(sm_w *w, size_t n) { head(w, 4, n); }
void w_bin(sm_w *w, const void *d, size_t n) { head(w, 2, n); w_raw(w, d, n); }
void w_str(sm_w *w, const char *s) { size_t n = strlen(s); head(w, 3, n); w_raw(w, s, n); }
void w_bool(sm_w *w, bool v) { uint8_t b = v ? 0xf5 : 0xf4; w_raw(w, &b, 1); }
void w_nil(sm_w *w) { uint8_t b = 0xf6; w_raw(w, &b, 1); }

static uint64_t take(sm_r *r, uint8_t kind) {
    if (r->bad || r->at >= r->n || r->p[r->at] >> 5 != kind) { r->bad = true; return 0; }
    uint8_t low = r->p[r->at++] & 31;
    if (low < 24) return low;
    if (low > 27) { r->bad = true; return 0; }
    size_t size = (size_t)1 << (low - 24); uint64_t v = 0;
    if (r->n - r->at < size) { r->bad = true; return 0; }
    while (size--) v = v << 8 | r->p[r->at++];
    return v;
}
uint64_t r_num(sm_r *r) { return take(r, 0); }
int64_t r_int(sm_r *r) { if (!r->bad && r->at < r->n && r->p[r->at] >> 5 == 1) return -1 - (int64_t)take(r, 1); return (int64_t)take(r, 0); }
size_t r_arr(sm_r *r) { uint64_t n = take(r, 4); if (n > r->n - r->at) r->bad = true; return r->bad ? 0 : (size_t)n; }
static const uint8_t *body(sm_r *r, uint8_t kind, size_t *n) {
    uint64_t size = take(r, kind); if (r->bad || size > r->n - r->at) { r->bad = true; *n = 0; return NULL; }
    const uint8_t *p = r->p + r->at; r->at += size; *n = size; return p;
}
const uint8_t *r_bin(sm_r *r, size_t *n) { return body(r, 2, n); }
bool r_fix(sm_r *r, uint8_t *out, size_t n) { size_t got; const uint8_t *p = r_bin(r, &got); if (!p || got != n) { r->bad = true; return false; } memcpy(out, p, n); return true; }
bool r_str(sm_r *r, char *out, size_t cap) {
    size_t n; const uint8_t *p = body(r, 3, &n); if (!p || n >= cap || memchr(p, 0, n)) { r->bad = true; out[0] = 0; return false; }
    memcpy(out, p, n); out[n] = 0; return true;
}
bool r_bool(sm_r *r) { if (r->bad || r->at >= r->n || (r->p[r->at] & 0xfe) != 0xf4) { r->bad = true; return false; } return r->p[r->at++] == 0xf5; }
bool r_nil(sm_r *r) { if (r->bad || r->at >= r->n || r->p[r->at] != 0xf6) return false; r->at++; return true; }
static void skip(sm_r *r, int deep) {
    if (r->bad || r->at >= r->n || deep > 8) { r->bad = true; return; }
    uint8_t kind = r->p[r->at] >> 5; size_t n;
    if (kind == 2 || kind == 3) body(r, kind, &n);
    else if (kind == 4) { n = r_arr(r); while (n-- && !r->bad) skip(r, deep + 1); }
    else if (kind == 7) { uint8_t b = r->p[r->at++]; if (b < 0xf4 || b > 0xf6) r->bad = true; }
    else if (kind < 2) take(r, kind); else r->bad = true;
}
void r_skip(sm_r *r) { skip(r, 0); }
