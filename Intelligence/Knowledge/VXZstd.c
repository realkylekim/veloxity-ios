// A small Zstandard decoder written for Veloxity from the format description in RFC 8878.
// Every length that comes from the data is checked before it is used.
#include "VXZstd.h"
#include <stdlib.h>
#include <string.h>

typedef struct { const uint8_t *p; size_t n; int64_t at; } Back;      // read from the end
typedef struct { const uint8_t *p; size_t n; size_t bit; } Fore;      // read from the start
typedef struct { uint8_t sym[512], bits[512]; uint16_t base[512]; int log; } Fse;
typedef struct { uint8_t sym[4096], bits[4096]; int log; } Huff;
typedef struct {
    uint8_t *out; size_t n, cap, most;
    uint8_t *lit; size_t lits;
    Huff huff; int hasHuff;
    Fse ll, of, ml; int hasLL, hasOF, hasML;
    uint64_t rep[3];
} Unpack;

static int top(uint32_t v) { return 31 - __builtin_clz(v); }
static uint64_t le64(const uint8_t *p, size_t n, size_t byte) {
    uint64_t v = 0;
    if (byte + 8 <= n) { memcpy(&v, p + byte, 8); return v; }
    for (size_t i = 0; byte + i < n && i < 8; i++) v |= (uint64_t)p[byte + i] << (8 * i);
    return v;
}
static uint64_t foreRead(Fore *f, int n) { uint64_t v = (le64(f->p, f->n, f->bit >> 3) >> (f->bit & 7)) & ((1ull << n) - 1); f->bit += n; return v; }
static int backOpen(Back *b, const uint8_t *p, size_t n) { if (!n || !p[n - 1]) return 0; b->p = p; b->n = n; b->at = (int64_t)(n - 1) * 8 + top(p[n - 1]); return 1; }
// Bits before the start read as zero.
static uint64_t backRead(Back *b, int n) {
    if (!n) return 0;
    b->at -= n;
    int64_t at = b->at; int gone = 0;
    if (at < 0) { gone = at < -n ? n : (int)-at; at = 0; }
    int take = n - gone;
    if (take <= 0) return 0;
    uint64_t v = le64(b->p, b->n, (size_t)at >> 3) >> (at & 7);
    int have = 64 - (int)(at & 7);
    if (take > have) v |= (uint64_t)b->p[((size_t)at >> 3) + 8] << have;
    return (v & ((1ull << take) - 1)) << gone;
}

static int fseBuild(Fse *t, const int16_t *freq, int count, int log) {
    int size = 1 << log, high = size; uint16_t next[256];
    t->log = log;
    for (int s = 0; s < count; s++) if (freq[s] == -1) { if (--high < 0) return 0; t->sym[high] = (uint8_t)s; next[s] = 1; }
    int step = (size >> 1) + (size >> 3) + 3, mask = size - 1, at = 0;
    for (int s = 0; s < count; s++) {
        if (freq[s] <= 0) continue;
        next[s] = (uint16_t)freq[s];
        for (int i = 0; i < freq[s]; i++) { t->sym[at] = (uint8_t)s; do { at = (at + step) & mask; } while (at >= high); }
    }
    if (at) return 0;
    for (int i = 0; i < size; i++) { uint16_t n = next[t->sym[i]]++; int bits = log - top(n); t->bits[i] = (uint8_t)bits; t->base[i] = (uint16_t)((n << bits) - size); }
    return 1;
}
static size_t fseHeader(Fse *t, const uint8_t *p, size_t n, int maxLog, int maxSym) {
    if (!n) return 0;
    Fore f = { p, n, 0 };
    int log = (int)foreRead(&f, 4) + 5; if (log > maxLog) return 0;
    int left = 1 << log, sym = 0; int16_t freq[256] = {0};
    while (left > 0) {
        if (sym > maxSym || f.bit > n * 8) return 0;
        int bits = top((uint32_t)left + 1) + 1, low = (1 << (bits - 1)) - 1, edge = (1 << bits) - 1 - (left + 1);
        int v = (int)foreRead(&f, bits);
        if ((v & low) < edge) { f.bit--; v &= low; } else if (v > low) v -= edge;
        int prob = v - 1;
        left -= prob < 0 ? -prob : prob;
        freq[sym++] = (int16_t)prob;
        if (!prob) { int r; do { r = (int)foreRead(&f, 2); if (sym + r > maxSym + 1) return 0; sym += r; } while (r == 3); }
    }
    if (left || !fseBuild(t, freq, sym, log)) return 0;
    size_t used = (f.bit + 7) / 8;
    return used <= n ? used : 0;
}
static void fseOne(Fse *t, uint8_t sym) { t->log = 0; t->sym[0] = sym; t->bits[0] = 0; t->base[0] = 0; }

static int huffBuild(Huff *h, uint8_t *w, int count) {
    uint32_t sum = 0;
    for (int i = 0; i < count; i++) { if (w[i] > 12) return 0; if (w[i]) sum += 1u << (w[i] - 1); }
    if (!sum || count > 255) return 0;
    int log = top(sum) + 1; uint32_t left = (1u << log) - sum;
    if (log > 12 || (left & (left - 1))) return 0;
    w[count++] = (uint8_t)(top(left) + 1);
    h->log = log; int at = 0;
    for (int weight = 1; weight <= log; weight++) for (int s = 0; s < count; s++) if (w[s] == weight) {
        int span = 1 << (weight - 1); if (at + span > 1 << log) return 0;
        memset(h->sym + at, s, (size_t)span); memset(h->bits + at, log + 1 - weight, (size_t)span); at += span;
    }
    return at == 1 << log;
}
static size_t huffHeader(Huff *h, const uint8_t *p, size_t n) {
    if (!n) return 0;
    uint8_t w[257] = {0}; int count = 0; size_t used;
    if (p[0] >= 128) {
        count = p[0] - 127; used = 1 + (size_t)(count + 1) / 2; if (used > n) return 0;
        for (int i = 0; i < count; i++) w[i] = i & 1 ? p[1 + i / 2] & 15 : p[1 + i / 2] >> 4;
    } else {
        used = 1 + (size_t)p[0]; if (used > n || p[0] < 2) return 0;
        Fse t; size_t head = fseHeader(&t, p + 1, p[0], 6, 12); if (!head || head >= p[0]) return 0;
        Back b; if (!backOpen(&b, p + 1 + head, p[0] - head)) return 0;
        uint32_t a = (uint32_t)backRead(&b, t.log), c = (uint32_t)backRead(&b, t.log);
        while (count < 254) {
            w[count++] = t.sym[a]; int need = t.bits[a]; a = t.base[a] + (uint32_t)backRead(&b, need);
            if (b.at < 0) { w[count++] = t.sym[c]; break; }
            w[count++] = t.sym[c]; need = t.bits[c]; c = t.base[c] + (uint32_t)backRead(&b, need);
            if (b.at < 0) { w[count++] = t.sym[a]; break; }
        }
    }
    return huffBuild(h, w, count) ? used : 0;
}
static int huffStream(const Huff *h, const uint8_t *p, size_t n, uint8_t *out, size_t count) {
    Back b; if (!backOpen(&b, p, n)) return 0;
    uint32_t mask = (1u << h->log) - 1, s = (uint32_t)backRead(&b, h->log);
    for (size_t i = 0; i < count; i++) { out[i] = h->sym[s]; int k = h->bits[s]; s = ((s << k) | (uint32_t)backRead(&b, k)) & mask; }
    return b.at == -h->log;
}

static int room(Unpack *u, size_t more) {
    if (more > u->most || u->n > u->most - more) return 0;
    if (u->n + more <= u->cap) return 1;
    size_t cap = u->cap ? u->cap : 1 << 18; while (cap < u->n + more) cap *= 2;
    uint8_t *p = realloc(u->out, cap + 16); if (!p) return 0;
    u->out = p; u->cap = cap; return 1;
}
static size_t literals(Unpack *u, const uint8_t *p, size_t n) {
    if (n < 1) return 0;
    int kind = p[0] & 3, form = (p[0] >> 2) & 3; size_t size, head;
    if (kind < 2) {
        if (!(form & 1)) { size = p[0] >> 3; head = 1; }
        else if (form == 1) { if (n < 2) return 0; size = (p[0] >> 4) | ((size_t)p[1] << 4); head = 2; }
        else { if (n < 3) return 0; size = (p[0] >> 4) | ((size_t)p[1] << 4) | ((size_t)p[2] << 12); head = 3; }
        if (size > 1 << 17) return 0;
        if (kind == 0) { if (head + size > n) return 0; memcpy(u->lit, p + head, size); u->lits = size; return head + size; }
        if (head + 1 > n) return 0;
        memset(u->lit, p[head], size); u->lits = size; return head + 1;
    }
    int bits = form < 2 ? 10 : form == 2 ? 14 : 18; head = form < 2 ? 3 : form == 2 ? 4 : 5;
    if (n < head) return 0;
    uint64_t v = le64(p, head, 0) >> 4; size_t packed;
    size = v & ((1u << bits) - 1); packed = (v >> bits) & ((1u << bits) - 1);
    if (size > 1 << 17 || head + packed > n) return 0;
    const uint8_t *q = p + head; size_t left = packed;
    if (kind == 2) { size_t used = huffHeader(&u->huff, q, left); if (!used) return 0; u->hasHuff = 1; q += used; left -= used; } else if (!u->hasHuff) return 0;
    if (form == 0) { if (!huffStream(&u->huff, q, left, u->lit, size)) return 0; }
    else {
        if (left < 6) return 0;
        size_t a = q[0] | q[1] << 8, b = q[2] | q[3] << 8, c = q[4] | q[5] << 8, part = (size + 3) / 4;
        if (6 + a + b + c > left || part * 3 > size) return 0;
        const uint8_t *s = q + 6;
        if (!huffStream(&u->huff, s, a, u->lit, part) || !huffStream(&u->huff, s + a, b, u->lit + part, part) || !huffStream(&u->huff, s + a + b, c, u->lit + part * 2, part)
            || !huffStream(&u->huff, s + a + b + c, left - 6 - a - b - c, u->lit + part * 3, size - part * 3)) return 0;
    }
    u->lits = size; return head + packed;
}

static const uint32_t llBase[36] = {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,18,20,22,24,28,32,40,48,64,128,256,512,1024,2048,4096,8192,16384,32768,65536};
static const uint8_t llBits[36] = {0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,2,2,3,3,4,6,7,8,9,10,11,12,13,14,15,16};
static const uint32_t mlBase[53] = {3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,37,39,41,43,47,51,59,67,83,99,131,259,515,1027,2051,4099,8195,16387,32771,65539};
static const uint8_t mlBits[53] = {0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,2,2,3,3,4,4,5,7,8,9,10,11,12,13,14,15,16};
static const int16_t llFreq[36] = {4,3,2,2,2,2,2,2,2,2,2,2,2,1,1,1,2,2,2,2,2,2,2,2,2,3,2,1,1,1,1,1,-1,-1,-1,-1};
static const int16_t ofFreq[29] = {1,1,1,1,1,1,2,2,2,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,-1,-1,-1,-1,-1};
static const int16_t mlFreq[53] = {1,4,3,2,2,2,2,2,2,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,-1,-1,-1,-1,-1,-1,-1};

static int tableFor(Fse *t, int *has, int mode, const uint8_t **p, size_t *n, const int16_t *freq, int count, int log, int maxLog, int maxSym) {
    if (mode == 0) { if (!fseBuild(t, freq, count, log)) return 0; }
    else if (mode == 1) { if (*n < 1 || **p > maxSym) return 0; fseOne(t, **p); (*p)++; (*n)--; }
    else if (mode == 2) { size_t used = fseHeader(t, *p, *n, maxLog, maxSym); if (!used) return 0; *p += used; *n -= used; }
    else if (!*has) return 0;
    *has = 1; return 1;
}
static int block(Unpack *u, const uint8_t *p, size_t n) {
    size_t used = literals(u, p, n); if (!used) return 0;
    p += used; n -= used;
    if (n < 1) return 0;
    uint32_t count = p[0];
    if (count == 0) { if (!room(u, u->lits)) return 0; memcpy(u->out + u->n, u->lit, u->lits); u->n += u->lits; return n == 1; }
    if (count < 128) { p++; n--; } else if (count < 255) { if (n < 2) return 0; count = ((count - 128) << 8) + p[1]; p += 2; n -= 2; } else { if (n < 3) return 0; count = p[1] + (p[2] << 8) + 0x7F00; p += 3; n -= 3; }
    if (n < 1) return 0;
    int modes = *p++; n--;
    if (!tableFor(&u->ll, &u->hasLL, modes >> 6, &p, &n, llFreq, 36, 6, 9, 35) || !tableFor(&u->of, &u->hasOF, (modes >> 4) & 3, &p, &n, ofFreq, 29, 5, 8, 31)
        || !tableFor(&u->ml, &u->hasML, (modes >> 2) & 3, &p, &n, mlFreq, 53, 6, 9, 52)) return 0;
    Back b; if (!backOpen(&b, p, n)) return 0;
    uint32_t ls = (uint32_t)backRead(&b, u->ll.log), os = (uint32_t)backRead(&b, u->of.log), ms = (uint32_t)backRead(&b, u->ml.log);
    size_t lit = 0;
    for (uint32_t i = 0; i < count; i++) {
        int oc = u->of.sym[os], lc = u->ll.sym[ls], mc = u->ml.sym[ms];
        if (oc > 31 || lc > 35 || mc > 52) return 0;
        uint64_t ov = (1ull << oc) + backRead(&b, oc);
        size_t ml = mlBase[mc] + (size_t)backRead(&b, mlBits[mc]), ll = llBase[lc] + (size_t)backRead(&b, llBits[lc]);
        if (i + 1 < count) {
            int k = u->ll.bits[ls]; ls = u->ll.base[ls] + (uint32_t)backRead(&b, k);
            k = u->ml.bits[ms]; ms = u->ml.base[ms] + (uint32_t)backRead(&b, k);
            k = u->of.bits[os]; os = u->of.base[os] + (uint32_t)backRead(&b, k);
        }
        if (b.at < 0) return 0;
        uint64_t off;
        if (ov > 3) { off = ov - 3; u->rep[2] = u->rep[1]; u->rep[1] = u->rep[0]; u->rep[0] = off; }
        else {
            int idx = (int)ov - 1 + (ll == 0);
            if (idx == 0) off = u->rep[0];
            else { off = idx < 3 ? u->rep[idx] : u->rep[0] - 1; if (idx > 1) u->rep[2] = u->rep[1]; u->rep[1] = u->rep[0]; u->rep[0] = off; }
        }
        if (ll > u->lits - lit || !room(u, ll + ml)) return 0;
        memcpy(u->out + u->n, u->lit + lit, ll); u->n += ll; lit += ll;
        if (!off || off > u->n) return 0;
        uint8_t *to = u->out + u->n; const uint8_t *from = to - off;
        if (off >= ml) memcpy(to, from, ml); else for (size_t k = 0; k < ml; k++) to[k] = from[k];
        u->n += ml;
    }
    if (b.at != 0) return 0;
    size_t rest = u->lits - lit; if (!room(u, rest)) return 0;
    memcpy(u->out + u->n, u->lit + lit, rest); u->n += rest;
    return 1;
}
int vx_zstd_unpack(const uint8_t *src, size_t size, size_t most, uint8_t **out, size_t *length) {
    *out = NULL; *length = 0;
    if (size < 6 || le64(src, 4, 0) != 0xFD2FB528u) return 0;
    int d = src[4], single = d >> 5 & 1, fcs = d >> 6; size_t at = 5;
    if (d & 8) return 0;
    if (!single) at++;
    static const int dict[4] = {0, 1, 2, 4}, sizes[4] = {0, 2, 4, 8};
    if (d & 3) return 0; // Made with a dictionary we do not have.
    at += (size_t)dict[d & 3] + (size_t)(fcs == 0 ? single : sizes[fcs]);
    Unpack *u = calloc(1, sizeof(Unpack)); if (!u) return 0;
    u->most = most; u->lit = malloc((1 << 17) + 16); u->rep[0] = 1; u->rep[1] = 4; u->rep[2] = 8;
    int ok = 0;
    while (u->lit && at + 3 <= size) {
        uint32_t h = src[at] | src[at + 1] << 8 | (uint32_t)src[at + 2] << 16; at += 3;
        int last = h & 1, kind = h >> 1 & 3; size_t n = h >> 3;
        if (kind == 0) { if (n > size - at || !room(u, n)) break; memcpy(u->out + u->n, src + at, n); u->n += n; at += n; }
        else if (kind == 1) { if (at >= size || !room(u, n)) break; memset(u->out + u->n, src[at], n); u->n += n; at++; }
        else if (kind == 2) { if (n > size - at || !block(u, src + at, n)) break; at += n; }
        else break;
        if (last) { ok = 1; break; }
    }
    free(u->lit);
    if (ok) { *out = u->out ? u->out : malloc(1); *length = u->n; } else free(u->out);
    free(u);
    return ok && *out;
}
