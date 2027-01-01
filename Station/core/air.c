#include "sm.h"
#include <stdio.h>
#include <string.h>

// Stations of one owner speak to each other over ESP-NOW. Every packet is closed with the key they share. A station says
// what it has; another one that lacks something asks for it, a few pieces at a time. What gets lost is asked for again.
enum { HI = 1, HAVE, WANT, PART, HEAD, GONE };
#define ROOM (SM_RADIO - 38)      // what is left for words: 2 mark, 8 who, 12 nonce, 16 tag
#define SLICE 144
#define RUN 8

static bool fleet(const sm_station *s) { static const uint8_t none[32]; return (s->c.flags & SM_AIR) && memcmp(s->c.fleet, none, 32) && s->b.radio; }
static void say(sm_station *s, const sm_w *w) {
    if (w->bad) return;
    uint8_t p[SM_RADIO], k[32], salt[32] = {0}; p[0] = 'S'; p[1] = SM_PROTO; memcpy(p + 2, s->id, 8); memcpy(salt, s->id, 8);
    // The start is counted in memory that lasts, so a number is never used twice with one key.
    s->count++; for (int i = 0; i < 4; i++) p[10 + i] = s->start >> 8 * (3 - i); for (int i = 0; i < 8; i++) p[14 + i] = s->count >> 8 * (7 - i);
    sm_derive(s->c.fleet, salt, "starmesh air 1", k);
    if (sm_close(k, p + 10, p, 10, w->p, w->n, p + 22) && s->b.radio(s->b.ctx, p, 22 + w->n + 16)) s->bytes_out += w->n + 38;
}
static sm_peer *peer(sm_station *s, const uint8_t id[8], bool make) {
    int old = 0; for (int i = 0; i < s->nears; i++) { if (!memcmp(s->peers[i].id, id, 8)) return &s->peers[i]; if (s->peers[i].heard < s->peers[old].heard) old = i; }
    if (!make) return NULL; sm_peer *p = s->nears < SM_PEERS ? &s->peers[s->nears++] : &s->peers[old]; memset(p, 0, sizeof *p); memcpy(p->id, id, 8); return p;
}
static bool lacks(sm_station *s, uint8_t what, const uint8_t key[8]) {
    if (what ? !(s->c.flags & SM_SHELF) : !(s->c.flags & SM_MAIL)) return false;
    return what ? shelf_find(s, key) < 0 : mail_find(s, key) < 0;
}
static void ask(sm_station *s) {
    uint8_t b[ROOM]; sm_w w = {b, ROOM, 0, false}; w_arr(&w, 6); w_num(&w, WANT); w_bin(&w, s->pull.from, 8); w_num(&w, s->pull.up.what); w_bin(&w, s->pull.up.key, 8); 
    uint32_t left = s->pull.up.file ? (s->pull.up.total - s->pull.up.got + SLICE - 1) / SLICE : RUN; uint8_t all = left >= RUN ? 0xff : (1 << left) - 1;
    s->pull.wanted = all & ~s->pull.held; w_num(&w, s->pull.up.file ? s->pull.up.got : UINT32_MAX); w_num(&w, s->pull.wanted);
    say(s, &w); s->pull.asked = s->b.now(s->b.ctx);
}
static void give_up(sm_station *s) { upload_end(&s->pull.up); s->pull.on = false; }

void air_tick(sm_station *s) {
    if (!fleet(s)) { if (s->pull.on) give_up(s); s->nears = 0; return; }
    uint64_t now = s->b.now(s->b.ctx); uint8_t b[ROOM];
    for (int i = s->nears - 1; i >= 0; i--) if (now - s->peers[i].heard > 45000) s->peers[i] = s->peers[--s->nears];
    if (now >= s->hi_at) {
        uint8_t jitter; sm_random(&jitter, 1); s->hi_at = now + 4500 + jitter * 4;
        uint8_t digest[8]; mail_digest(s, digest); sm_w w = {b, ROOM, 0, false}; int n = s->nears > 8 ? 8 : s->nears;
        w_arr(&w, 6); w_num(&w, HI); w_num(&w, ++s->turn); w_num(&w, s->letters); w_bin(&w, digest, 8); w_str(&w, s->c.name); w_arr(&w, 2 * n);
        for (int i = 0; i < n; i++) { w_bin(&w, s->peers[i].id, 8); w_int(&w, s->peers[i].rssi); }
        say(s, &w);
    }
    // Only when someone holds something else.
    uint8_t digest[8]; mail_digest(s, digest); bool differs = false; for (int i = 0; i < s->nears; i++) if (memcmp(s->peers[i].digest, digest, 8)) differs = true;
    if (differs && now >= s->have_at) {
        s->have_at = now + 1200; int all = s->letters + s->files; if (s->have_page * 18 >= all) s->have_page = 0;
        sm_w w = {b, ROOM, 0, false}; uint8_t body[ROOM]; sm_w list = {body, ROOM, 0, false}; int n = 0;
        for (int i = s->have_page * 18; i < all && n < 18; i++) {
            bool file = i >= s->letters; if (file && (!(s->shelf[i - s->letters].flags & SM_SHARED) || s->shelf[i - s->letters].size > 1u << 20)) continue;
            uint8_t one[9]; one[0] = file; memcpy(one + 1, file ? s->shelf[i - s->letters].id : s->mail[i].key, 8); w_raw(&list, one, 9); n++;
        }
        s->have_page++; w_arr(&w, 2); w_num(&w, HAVE); w_bin(&w, body, list.n); if (n) say(s, &w);
        n = 0; list.n = 0; for (int i = 0; i < s->gones && n < 6; i++, n++) { int at = (s->gone_at - 1 - i + 96) % 96; w_bin(&list, s->gone[at].id, 8); w_bin(&list, s->gone[at].key, 16); }
        if (n) { w = (sm_w){b, ROOM, 0, false}; w_arr(&w, 2); w_num(&w, GONE); w_arr(&w, 2 * n); w_raw(&w, body, list.n); say(s, &w); }
    }
    if (s->pull.on && now - s->pull.asked > 350) { if (++s->pull.fails > 40) { memcpy(s->failed, s->pull.up.key, 8); s->failed_at = now; give_up(s); } else ask(s); }
    for (int i = 0; i < 4; i++) for (int k = 0; k < RUN && s->serve[i].parts; k++) {
        if (!(s->serve[i].parts & 1 << k)) continue; s->serve[i].parts &= ~(1 << k);
        uint8_t data[SLICE]; size_t n = SLICE; uint32_t at = s->serve[i].at + k * SLICE; sm_letter l; int r = s->serve[i].what ? shelf_read(s, s->serve[i].key, at, data, &n) : mail_read(s, s->serve[i].key, at, data, &n, &l);
        if (r != SM_OK || !n) { s->serve[i].parts = 0; break; }
        sm_w w = {b, ROOM, 0, false}; w_arr(&w, 4); w_num(&w, PART); w_bin(&w, s->serve[i].key, 8); w_num(&w, at); w_bin(&w, data, n); say(s, &w);
        if (!s->serve[i].what) s->relayed += n;
    }
}
static void send_head(sm_station *s, uint8_t what, const uint8_t key[8]) {
    uint8_t b[ROOM]; sm_w w = {b, ROOM, 0, false}; w_num(&w, 0); w.n = 0;
    if (what) {
        sm_file f; if (!shelf_meta(s, key, &f) || !(f.flags & SM_SHARED)) return; 
        // Cut between two letters, never inside one.
        int cut = 40; while (cut > 0 && ((uint8_t)f.title[cut] & 0xc0) == 0x80) cut--; f.title[cut] = 0;
        w_arr(&w, 10); w_num(&w, HEAD); w_num(&w, 1); w_bin(&w, f.id, 8); w_str(&w, f.name); w_str(&w, f.title); w_str(&w, f.kind); w_num(&w, f.size); w_bin(&w, f.sha, 32); w_num(&w, f.flags); w_num(&w, f.added);
    } else {
        int i = mail_find(s, key); if (i < 0) return; sm_letter *l = &s->mail[i]; uint32_t old = s->ticks - l->came; if (old >= l->life) return;
        w_arr(&w, 10); w_num(&w, HEAD); w_num(&w, 0); w_bin(&w, l->key, 8); w_bin(&w, l->id, 8); w_bin(&w, l->to, 16); w_bool(&w, l->room); w_bin(&w, l->lock, 32); w_num(&w, l->sort); w_num(&w, l->bytes); w_arr(&w, 2); w_num(&w, l->life - old); w_num(&w, l->before + old);
    }
    say(s, &w);
}
void sm_air(sm_station *s, const uint8_t *in, size_t n, int8_t rssi) {
    if (!fleet(s) || n < 40 || n > SM_RADIO || in[0] != 'S' || in[1] != SM_PROTO || !memcmp(in + 2, s->id, 8)) return;
    uint8_t k[32], salt[32] = {0}, b[SM_RADIO]; memcpy(salt, in + 2, 8); sm_derive(s->c.fleet, salt, "starmesh air 1", k);
    if (!sm_open(k, in + 10, in, 10, in + 22, n - 22, b)) return;
    s->bytes_in += n; uint8_t from[8]; memcpy(from, in + 2, 8); uint64_t now = s->b.now(s->b.ctx);
    sm_r r = {b, n - 38, 0, false}; size_t parts = r_arr(&r); uint64_t kind = r_num(&r); if (r.bad) return;
    uint32_t start = (uint32_t)in[10] << 24 | in[11] << 16 | in[12] << 8 | in[13];
    if (kind == HI && parts == 6) {
        uint32_t turn = r_num(&r), letters = r_num(&r); uint8_t digest[8]; char name[33]; r_fix(&r, digest, 8); r_str(&r, name, sizeof name); size_t near = r_arr(&r) / 2; if (r.bad) return;
        sm_peer *p = peer(s, from, false); if (p && (start < p->start || (start == p->start && turn <= p->turn))) return;   // an old one, played again
        p = peer(s, from, true); p->start = start; p->turn = turn; p->letters = letters; p->heard = now; p->rssi = rssi; memcpy(p->digest, digest, 8); strcpy(p->name, name); p->nears = 0;
        while (near-- && p->nears < 8) { r_fix(&r, p->near[p->nears].id, 8); p->near[p->nears].rssi = r_int(&r); if (r.bad) break; p->nears++; }
        return;
    }
    if (!peer(s, from, false)) return;   // first it says who it is
    if (kind == HAVE && parts == 2 && !s->pull.on) {
        size_t size; const uint8_t *all = r_bin(&r, &size); if (!all) return;
        for (size_t i = 0; i + 9 <= size; i += 9) if (all[i] < 2 && lacks(s, all[i], all + i + 1) && !(now - s->failed_at < 30000 && !memcmp(s->failed, all + i + 1, 8))) {
            memset(&s->pull, 0, sizeof s->pull); s->pull.on = true; memcpy(s->pull.from, from, 8); s->pull.up.what = all[i]; memcpy(s->pull.up.key, all + i + 1, 8); ask(s); return;
        }
    } else if (kind == WANT && parts == 6) {
        uint8_t to[8], key[8]; r_fix(&r, to, 8); uint64_t what = r_num(&r); r_fix(&r, key, 8); uint64_t at = r_num(&r), wanted = r_num(&r); if (r.bad || memcmp(to, s->id, 8) || what > 1 || wanted > 255) return;
        if (what) { int i = shelf_find(s, key); if (i < 0 || !(s->shelf[i].flags & SM_SHARED)) return; }
        if (at == UINT32_MAX) { send_head(s, what, key); at = 0; }
        int slot = -1; for (int i = 0; i < 4; i++) if (s->serve[i].parts && !memcmp(s->serve[i].key, key, 8)) slot = i; for (int i = 0; slot < 0 && i < 4; i++) if (!s->serve[i].parts) slot = i;
        if (slot >= 0) { s->serve[slot].what = what; memcpy(s->serve[slot].key, key, 8); s->serve[slot].at = at; s->serve[slot].parts = wanted; }
    } else if (kind == HEAD && parts == 10 && s->pull.on && !s->pull.up.file && !memcmp(from, s->pull.from, 8)) {
        uint64_t what = r_num(&r); uint8_t key[8]; r_fix(&r, key, 8); if (r.bad || what != s->pull.up.what || memcmp(key, s->pull.up.key, 8)) return; int result;
        if (what) { sm_file f = {0}; memcpy(f.id, key, 8); r_str(&r, f.name, sizeof f.name); r_str(&r, f.title, sizeof f.title); r_str(&r, f.kind, sizeof f.kind); f.size = r_num(&r); r_fix(&r, f.sha, 32); f.flags = r_num(&r); f.added = r_num(&r); memcpy(f.by, from, 8); if (r.bad) return; result = shelf_begin(s, &s->pull.up, &f); }
        else {
            sm_letter l = {0}; memcpy(l.key, key, 8); r_fix(&r, l.id, 8); r_fix(&r, l.to, 16); l.room = r_bool(&r); r_fix(&r, l.lock, 32); l.sort = r_num(&r); l.bytes = r_num(&r); r_arr(&r); l.life = r_num(&r); l.before = r_num(&r); if (r.bad) return;
            result = mail_begin(s, &s->pull.up, &l, from);
        }
        if (result != SM_OK) { memcpy(s->failed, key, 8); s->failed_at = now; s->pull.on = false; } else { s->pull.fails = 0; s->pull.held = 0; s->pull.asked = now; }
    } else if (kind == PART && parts == 4 && s->pull.on && s->pull.up.file && !memcmp(from, s->pull.from, 8)) {
        uint8_t key[8]; r_fix(&r, key, 8); uint64_t at = r_num(&r); size_t size; const uint8_t *data = r_bin(&r, &size); sm_upload *u = &s->pull.up;
        if (r.bad || memcmp(key, u->key, 8) || at < u->got || (at - u->got) % SLICE || at >= u->total) return;
        // Pieces may come in any order inside a run of eight. Only what is missing is asked for again.
        unsigned slot = (at - u->got) / SLICE; if (slot >= RUN || size != (u->total - at < SLICE ? u->total - at : SLICE) || s->pull.held & 1 << slot) return;
        memcpy(s->pull.window + slot * SLICE, data, size); s->pull.held |= 1 << slot; s->pull.fails = 0;
        uint32_t left = (u->total - u->got + SLICE - 1) / SLICE; uint8_t all = left >= RUN ? 0xff : (1 << left) - 1;
        if (s->pull.held != all) { if (!(s->pull.wanted >> slot >> 1)) ask(s); return; }   // the last one of this round is here
        uint32_t whole = u->total - u->got < RUN * SLICE ? u->total - u->got : RUN * SLICE; s->pull.held = 0;
        if (upload_add(s, u, u->got, s->pull.window, whole) != SM_OK) { give_up(s); return; }
        if (u->got == u->total) { int result = u->what ? shelf_commit(s, u) : mail_commit(s, u); if (result == SM_BROKEN) { memcpy(s->failed, key, 8); s->failed_at = now; } s->pull.on = false; }
        else ask(s);
    } else if (kind == GONE && parts == 2) {
        size_t all = r_arr(&r) / 2; while (all--) { uint8_t id[8], key[16]; if (!r_fix(&r, id, 8) || !r_fix(&r, key, 16)) return; mail_gone(s, id, key); }
    }
}
