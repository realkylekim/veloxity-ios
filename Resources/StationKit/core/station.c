#include "sm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { INFO = 1, ENTER, CLAIM, STATUS, CONFIG, CONFIGURE, ASK, PEOPLE, PERSON, CLOCK,
       MAIL_LIST = 16, MAIL_PUT, MAIL_GET, MAIL_GONE, MAIL_KEYS,
       SHELF_LIST = 32, SHELF_PUT, SHELF_GET, SHELF_DROP, SHELF_FLAG,
       FW_BEGIN = 48, FW_DATA, FW_END, FW_BACK, FW_STATE,
       RESTART = 64, RESET, BLINK, BACKUP, RESTORE };

static uint64_t now(sm_station *s) { return s->b.now(s->b.ctx); }
static void short_id(const uint8_t pub[SM_PUB], uint8_t id[8]) { uint8_t h[32]; sm_sha((sm_part[]){{pub, SM_PUB}}, 1, h); memcpy(id, h, 8); }
bool sm_claimed(const sm_station *s) { for (int i = 0; i < s->folk; i++) if (s->people[i].role == SM_OWNER) return true; return false; }
static int known(const sm_station *s, const uint8_t pub[SM_PUB]) { for (int i = 0; i < s->folk; i++) if (!memcmp(s->people[i].pub, pub, SM_PUB)) return i; return -1; }

// MARK: What lasts
static void put_config(sm_w *w, const sm_config *c) {
    w_arr(w, 13); w_num(w, 1); w_str(w, c->name); w_str(w, c->owner); w_str(w, c->ssid); w_str(w, c->pass); w_str(w, c->land); w_num(w, c->channel); w_num(w, c->places);
    w_num(w, c->mail_part); w_num(w, c->flags); w_num(w, c->turn); w_bin(w, c->fleet, 32); w_nil(w);
}
static bool get_config(sm_r *r, sm_config *c) {
    if (r_arr(r) != 13 || r_num(r) != 1) return false;
    r_str(r, c->name, sizeof c->name); r_str(r, c->owner, sizeof c->owner); r_str(r, c->ssid, sizeof c->ssid); r_str(r, c->pass, sizeof c->pass); r_str(r, c->land, sizeof c->land);
    c->channel = r_num(r); c->places = r_num(r); c->mail_part = r_num(r); c->flags = r_num(r); c->turn = r_num(r); r_fix(r, c->fleet, 32); r_skip(r); return !r->bad;
}
static void put_people(sm_w *w, const sm_station *s) {
    w_arr(w, 1 + 4 * s->folk); w_num(w, 1);
    for (int i = 0; i < s->folk; i++) { w_bin(w, s->people[i].pub, SM_PUB); w_num(w, s->people[i].role); w_str(w, s->people[i].name); w_num(w, s->people[i].since); }
}
static bool get_people(sm_r *r, sm_station *s) {
    size_t n = r_arr(r); if (n % 4 != 1 || r_num(r) != 1) return false; s->folk = 0;
    for (n /= 4; n--;) { sm_person p; r_fix(r, p.pub, SM_PUB); p.role = r_num(r); r_str(r, p.name, sizeof p.name); p.since = r_num(r); if (r->bad) return false; if (s->folk < SM_MEMBERS && p.role <= SM_OWNER) { short_id(p.pub, p.id); s->people[s->folk++] = p; } }
    return true;
}
static bool save(sm_station *s) {
    size_t cap = SM_MEMBERS * 120 + 64; uint8_t *b = malloc(cap); if (!b) return false;
    sm_w w = {b, cap, 0, false}; put_config(&w, &s->c); bool good = !w.bad && s->b.save(s->b.ctx, "cfg", b, w.n);
    w = (sm_w){b, cap, 0, false}; put_people(&w, s); good = !w.bad && s->b.save(s->b.ctx, "people", b, w.n) && good;
    free(b); return good;
}
static void letters(char *out, int n) {   // no 0 O 1 I L U, which people mix up
    static const char all[] = "ABCDEFGHJKMNPQRSTVWXYZ23456789"; for (int i = 0; i < n; i++) { uint8_t b; do sm_random(&b, 1); while (b >= 240); out[i] = all[b % 30]; } out[n] = 0;
}
static void fresh(sm_station *s) {
    char hex[17]; sm_hex(s->id, 8, hex); memset(&s->c, 0, sizeof s->c);
    snprintf(s->c.name, sizeof s->c.name, "Station %.4s", hex); snprintf(s->c.ssid, sizeof s->c.ssid, "StarMesh %.4s", hex); letters(s->c.pass, 12); strcpy(s->c.land, "01");
    s->c.channel = 6; s->c.places = 6; s->c.mail_part = 50; s->c.flags = SM_WIFI | SM_BLUE | SM_MAIL | SM_SHELF; s->folk = 0; letters(s->code, 10);
}
bool sm_start(sm_station *s, const sm_board *b) {
    memset(s, 0, sizeof *s); s->b = *b; uint8_t secret[32];
    if (b->load(b->ctx, "id", secret, 32) == 32) { if (!sm_key_load(&s->key, secret)) return false; }
    else if (!sm_key_new(&s->key) || !b->save(b->ctx, "id", s->key.secret, 32)) return false;
    memset(secret, 0, 32); short_id(s->key.pub, s->id);
    b->load(b->ctx, "start", &s->start, 4); s->start++; if (!b->save(b->ctx, "start", &s->start, 4)) return false;
    b->load(b->ctx, "ticks", &s->ticks, 4); s->saved_ticks = s->ticks; s->ticked = now(s);
    size_t cap = SM_MEMBERS * 120 + 64; uint8_t *d = malloc(cap); if (!d) return false;
    size_t n = b->load(b->ctx, "cfg", d, cap); sm_r r = {d, n, 0, false}; bool had = n && get_config(&r, &s->c);
    if (had) { n = b->load(b->ctx, "people", d, cap); r = (sm_r){d, n, 0, false}; if (n) get_people(&r, s); n = b->load(b->ctx, "code", s->code, 10); s->code[n == 10 ? 10 : 0] = 0; }
    free(d);
    if (!had) { fresh(s); if (!b->save(b->ctx, "code", s->code, 10) || !save(s)) return false; }
    mail_start(s); shelf_start(s); return true;
}
void sm_stop(sm_station *s) { upload_end(&s->pull.up); if (s->fw_sum) sm_sum_end(s->fw_sum, NULL); free(s->mail); free(s->shelf); s->mail = NULL; s->shelf = NULL; }
void sm_open_claim(sm_station *s) { if (!sm_claimed(s)) s->open_until = now(s) + 120000; }
static void fw_stop(sm_station *s) { if (!s->fw_by) return; s->b.fw_end(s->b.ctx, false); if (s->fw_sum) sm_sum_end(s->fw_sum, NULL); s->fw_sum = NULL; s->fw_by = NULL; }
void sm_tick(sm_station *s) {
    uint64_t t = now(s); uint32_t passed = (t - s->ticked) / 1000;
    if (passed) { s->ticks += passed; s->ticked += (uint64_t)passed * 1000; if (s->ticks % 30 < passed) mail_sweep(s); }
    if (s->ticks - s->saved_ticks >= 1800) { s->saved_ticks = s->ticks; s->b.save(s->b.ctx, "ticks", &s->ticks, 4); }
    if (s->fw_by && t - s->fw_moved > 60000) fw_stop(s);
    air_tick(s);
    if (s->restart_at && t >= s->restart_at) { s->restart_at = 0; s->b.save(s->b.ctx, "ticks", &s->ticks, 4); s->b.restart(s->b.ctx); }
}

// MARK: A line to someone
void sm_session_start(sm_session *c) { memset(c, 0, sizeof *c); }
void sm_session_end(sm_station *s, sm_session *c) { upload_end(&c->up); if (s->fw_by == c) fw_stop(s); memset(c, 0, sizeof *c); }

static size_t meet(sm_station *s, sm_session *c, const uint8_t *in, size_t n, uint8_t *out, size_t cap) {
    // 1, "SMS1", a key made for this line, sixteen random bytes
    if (n != 86 || in[0] != 1 || memcmp(in + 1, "SMS1", 4) || cap < 211) return 0;
    sm_key once; uint8_t h[32], shared[32]; if (!sm_key_new(&once)) return 0;
    out[0] = 2; memcpy(out + 1, s->key.pub, SM_PUB); memcpy(out + 66, once.pub, SM_PUB); sm_random(out + 131, 16);
    sm_sha((sm_part[]){{"starmesh station 1 welcome", 26}, {in, n}, {out, 147}}, 3, h);
    if (!sm_sign(&s->key, h, out + 147) || !sm_agree(&once, in + 5, shared)) return 0;
    sm_sha((sm_part[]){{"starmesh station 1", 18}, {in, n}, {out, 211}}, 3, c->mark);
    sm_derive(shared, c->mark, "to station", c->in); sm_derive(shared, c->mark, "from station", c->out);
    memset(&once, 0, sizeof once); memset(shared, 0, 32); c->state = 1; return 211;
}

static bool allow(const sm_station *s, const sm_session *c, int op) {
    if (c->role == SM_OWNER) return true;
    bool member = c->role == SM_MEMBER;
    switch (op) {
    case INFO: case ENTER: case CLAIM: case ASK: case SHELF_LIST: case SHELF_GET: return true;
    case MAIL_LIST: case MAIL_PUT: case MAIL_GET: case MAIL_GONE: case MAIL_KEYS: return member || (s->c.flags & SM_GUEST_MAIL && c->proved);
    case STATUS: case CLOCK: return member;
    case SHELF_PUT: case SHELF_DROP: return member && s->c.flags & SM_MEMBER_SHELF;
    default: return false;
    }
}
static void info(sm_station *s, const sm_session *c, sm_w *w) {
    w_arr(w, 15); w_num(w, SM_PROTO); w_bin(w, s->id, 8); w_str(w, s->c.name); w_str(w, s->c.owner); w_bool(w, sm_claimed(s)); w_str(w, s->b.chip); w_str(w, s->b.model); w_str(w, s->b.version); w_num(w, s->b.build);
    w_num(w, now(s) / 1000); w_num(w, s->c.flags); w_num(w, s->b.radios); w_num(w, s->c.places); w_num(w, c->role); w_bool(w, now(s) < s->open_until);
}
static void status(sm_station *s, const sm_session *c, sm_w *w) {
    uint64_t total, free; uint32_t heap, least; sm_power p = {0}; float warm; s->b.space(s->b.ctx, &total, &free); s->b.heap(s->b.ctx, &heap, &least); s->b.power(s->b.ctx, &p);
    w_arr(w, 18); w_num(w, now(s) / 1000); w_num(w, heap); w_num(w, least); w_num(w, total); w_num(w, total - free);
    w_num(w, s->letters); w_num(w, s->mail_bytes); w_num(w, s->files); w_num(w, s->shelf_bytes); w_num(w, s->bytes_in); w_num(w, s->bytes_out);
    if (s->b.warmth(s->b.ctx, &warm)) w_int(w, (int64_t)(warm * 10)); else w_nil(w);
    if (p.known) { w_arr(w, 3); w_num(w, (uint64_t)(p.volts * 1000)); w_num(w, p.percent < 0 ? 0 : p.percent); w_bool(w, p.usb); } else w_nil(w);
    w_str(w, s->b.woke(s->b.ctx)); w_num(w, s->delivered); w_num(w, s->relayed);
    sm_client who[16]; int n = s->b.clients(s->b.ctx, who, 16); w_arr(w, 4 * n);
    // Who is on the line is for the owner. Others see how many.
    for (int i = 0; i < n; i++) { w_bin(w, who[i].id, c->role == SM_OWNER ? 6 : 0); w_int(w, who[i].rssi); w_num(w, who[i].over); w_num(w, who[i].seconds); }
    w_arr(w, 6 * s->nears);
    for (int i = 0; i < s->nears; i++) { sm_peer *q = &s->peers[i]; w_bin(w, q->id, 8); w_str(w, q->name); w_int(w, q->rssi); w_num(w, (now(s) - q->heard) / 1000); w_num(w, q->letters); w_arr(w, 2 * q->nears); for (int j = 0; j < q->nears; j++) { w_bin(w, q->near[j].id, 8); w_int(w, q->near[j].rssi); } }
}
static int configure(sm_station *s, sm_r *r) {
    sm_config n = s->c; size_t pairs = r_arr(r) / 2;
    while (pairs-- && !r->bad) switch (r_num(r)) {
        case 1: r_str(r, n.name, sizeof n.name); break; case 2: r_str(r, n.owner, sizeof n.owner); break;
        case 3: r_str(r, n.ssid, sizeof n.ssid); break; case 4: r_str(r, n.pass, sizeof n.pass); break; case 5: r_str(r, n.land, sizeof n.land); break;
        case 6: n.channel = r_num(r); break; case 7: n.places = r_num(r); break; case 8: n.mail_part = r_num(r); break; case 9: n.flags = r_num(r); break; case 10: r_fix(r, n.fleet, 32); break;
        default: r->bad = true;
    }
    if (r->bad || !n.name[0] || !n.ssid[0] || strlen(n.ssid) > 32 || strlen(n.pass) < 8 || strlen(n.land) != 2 || n.channel < 1 || n.channel > 13 || n.places < 1 || n.places > 10 || n.mail_part > 90) return SM_BAD;
    if (!(n.flags & (SM_WIFI | SM_BLUE))) return SM_BAD;   // nobody could reach it any more
    if ((n.flags & (SM_WIFI | SM_BLUE | SM_AIR)) & ~s->b.radios) return SM_UNABLE;
    n.turn++; sm_config old = s->c; s->c = n; if (!save(s)) { s->c = old; return SM_FULL; } s->b.apply(s->b.ctx, &s->c); return SM_OK;
}
static int claim(sm_station *s, sm_session *c, sm_r *r) {
    size_t n; const uint8_t *proof = r_bin(r, &n); char owner[33], name[33]; r_str(r, owner, sizeof owner); r_str(r, name, sizeof name); if (r->bad || !c->proved) return SM_BAD;
    if (sm_claimed(s)) return SM_DENIED; if (now(s) < s->locked) return SM_BUSY;
    uint8_t want[32]; sm_hmac((uint8_t *)s->code, 10, (sm_part[]){{"claim", 5}, {c->mark, 32}, {c->pub, SM_PUB}}, 3, want);
    bool right = strlen(s->code) == 10 && n == 32 && sm_same(proof, want, 32);
    if (!right && now(s) >= s->open_until) { if (n && ++s->wrong >= 5) { s->wrong = 0; s->locked = now(s) + 60000; } return SM_DENIED; }
    sm_person *p = &s->people[s->folk < SM_MEMBERS ? s->folk : SM_MEMBERS - 1]; memset(p, 0, sizeof *p); memcpy(p->pub, c->pub, SM_PUB); memcpy(p->id, c->id, 8); p->role = SM_OWNER; strcpy(p->name, owner); p->since = s->ticks; if (s->folk < SM_MEMBERS) s->folk++;
    strcpy(s->c.owner, owner); if (name[0]) strcpy(s->c.name, name); s->c.turn++; s->open_until = 0; if (!save(s)) { s->folk--; return SM_FULL; } c->role = SM_OWNER; return SM_OK;
}
static int person(sm_station *s, sm_session *c, sm_r *r) {
    uint8_t id[8]; r_fix(r, id, 8); uint64_t what = r_num(r); if (r->bad) return SM_BAD;
    if (what == 1) {   // let in
        for (int i = 0; i < s->asks; i++) if (!memcmp(s->asking[i].id, id, 8)) {
            if (s->folk >= SM_MEMBERS) return SM_FULL; sm_person *p = &s->people[s->folk++]; memset(p, 0, sizeof *p); memcpy(p->pub, s->asking[i].pub, SM_PUB); memcpy(p->id, id, 8); p->role = SM_MEMBER; strcpy(p->name, s->asking[i].name); p->since = s->ticks;
            s->asking[i] = s->asking[--s->asks]; return save(s) ? SM_OK : SM_FULL;
        }
        return SM_MISSING;
    }
    if (what == 2) {   // refuse, or send away
        for (int i = 0; i < s->asks; i++) if (!memcmp(s->asking[i].id, id, 8)) { s->asking[i] = s->asking[--s->asks]; return SM_OK; }
        if (!memcmp(id, c->id, 8)) return SM_BAD;
        for (int i = 0; i < s->folk; i++) if (!memcmp(s->people[i].id, id, 8)) { s->people[i] = s->people[--s->folk]; return save(s) ? SM_OK : SM_FULL; }
        return SM_MISSING;
    }
    if (what == 3 || what == 4) { for (int i = 0; i < s->folk; i++) if (!memcmp(s->people[i].id, id, 8) && memcmp(id, c->id, 8)) { s->people[i].role = what == 3 ? SM_OWNER : SM_MEMBER; return save(s) ? SM_OK : SM_FULL; } return SM_MISSING; }
    if (what == 5) {   // by key, for someone who asked through StarMesh and not here
        uint8_t pub[SM_PUB]; char name[33]; r_fix(r, pub, SM_PUB); r_str(r, name, sizeof name); if (r->bad || pub[0] != 4) return SM_BAD; if (known(s, pub) >= 0) return SM_HAVE; if (s->folk >= SM_MEMBERS) return SM_FULL;
        sm_person *p = &s->people[s->folk++]; memset(p, 0, sizeof *p); memcpy(p->pub, pub, SM_PUB); short_id(pub, p->id); p->role = SM_MEMBER; strcpy(p->name, name); p->since = s->ticks; return save(s) ? SM_OK : SM_FULL;
    }
    return SM_BAD;
}
static int fw_begin(sm_station *s, sm_session *c, sm_r *r) {
    size_t n; const uint8_t *m = r_bin(r, &n); if (!m) return SM_BAD; uint8_t sig[SM_SIG], h[32]; bool signd = !r_nil(r); if (signd) r_fix(r, sig, SM_SIG); if (r->bad) return SM_BAD;
    sm_r q = {m, n, 0, false}; char chip[17], version[33]; if (r_arr(&q) != 6 || r_num(&q) != 1) return SM_BAD;
    r_str(&q, chip, sizeof chip); r_str(&q, version, sizeof version); r_num(&q); uint32_t size = r_num(&q); uint8_t sha[32]; r_fix(&q, sha, 32); if (q.bad || q.at != n) return SM_BAD;
    if (strcmp(chip, s->b.chip)) return SM_UNABLE;
    sm_sha((sm_part[]){{"starmesh firmware 1", 19}, {m, n}}, 2, h); bool good = signd && s->b.release && sm_verify(s->b.release, h, sig);
    // A signature that does not hold is never let through. None at all only passes when the owner builds firmware too.
    if (!good && (signd || !(s->c.flags & SM_OWN_BUILDS))) return SM_UNSIGNED;
    if (s->fw_by && s->fw_by != c) return SM_BUSY; fw_stop(s); if (!s->b.fw_begin(s->b.ctx, size)) return SM_FULL;
    s->fw_by = c; s->fw_size = size; s->fw_got = 0; memcpy(s->fw_sha, sha, 32); s->fw_sum = sm_sum_new(); s->fw_moved = now(s); return SM_OK;
}
static int restore(sm_station *s, sm_session *c, sm_r *r) {
    size_t n; const uint8_t *b = r_bin(r, &n); if (!b) return SM_BAD; sm_r q = {b, n, 0, false}; if (r_arr(&q) != 3 || r_num(&q) != 1) return SM_BAD;
    sm_config old = s->c, new = {0}; static sm_person kept[SM_MEMBERS]; int folk = s->folk; memcpy(kept, s->people, sizeof kept);
    // Whoever puts it back stays the owner, also when the copy does not know them.
    sm_person me = {0}; int at = known(s, c->pub); if (at < 0) return SM_DENIED; me = s->people[at];
    if (!get_config(&q, &new) || !get_people(&q, s) || q.at != n) { memcpy(s->people, kept, sizeof kept); s->folk = folk; return SM_BROKEN; }
    at = known(s, c->pub); if (at < 0) { if (s->folk >= SM_MEMBERS) s->folk--; at = s->folk++; } s->people[at] = me;
    new.flags &= ~((SM_WIFI | SM_BLUE | SM_AIR) & ~s->b.radios); if (!(new.flags & (SM_WIFI | SM_BLUE))) new.flags |= s->b.radios & (SM_WIFI | SM_BLUE); new.turn = old.turn + 1; s->c = new;
    if (!save(s)) { s->c = old; memcpy(s->people, kept, sizeof kept); s->folk = folk; return SM_FULL; } s->b.apply(s->b.ctx, &s->c); return SM_OK;
}

/// Runs one request. What it says beyond the state goes into `w`.
static int serve(sm_station *s, sm_session *c, int op, sm_r *r, sm_w *w, uint8_t *data) {
    if (!allow(s, c, op)) return SM_DENIED;
    switch (op) {
    case INFO: info(s, c, w); return SM_OK;
    case ENTER: {
        uint8_t pub[SM_PUB], sig[SM_SIG], h[32]; r_fix(r, pub, SM_PUB); r_fix(r, sig, SM_SIG); if (r->bad) return SM_BAD;
        sm_sha((sm_part[]){{"starmesh station 1 enter", 24}, {c->mark, 32}}, 2, h); if (!sm_verify(pub, h, sig)) return SM_DENIED;
        memcpy(c->pub, pub, SM_PUB); short_id(pub, c->id); c->proved = true; int i = known(s, pub); c->role = i < 0 ? SM_NOBODY : s->people[i].role;
        bool waits = false; for (int j = 0; j < s->asks; j++) if (!memcmp(s->asking[j].pub, pub, SM_PUB)) waits = true; w_arr(w, 2); w_num(w, c->role); w_bool(w, waits); return SM_OK;
    }
    case CLAIM: return claim(s, c, r);
    case STATUS: status(s, c, w); return SM_OK;
    case CONFIG: put_config(w, &s->c); return SM_OK;
    case CONFIGURE: return configure(s, r);
    case ASK: {
        sm_asking a = {0}; r_str(r, a.name, sizeof a.name); r_str(r, a.note, sizeof a.note); if (r->bad || !c->proved || !a.name[0]) return SM_BAD; if (!sm_claimed(s)) return SM_UNABLE; if (c->role) return SM_HAVE;
        memcpy(a.pub, c->pub, SM_PUB); memcpy(a.id, c->id, 8); a.at = s->ticks;
        for (int i = 0; i < s->asks; i++) if (!memcmp(s->asking[i].id, a.id, 8)) { s->asking[i] = a; return SM_OK; }
        if (s->asks >= SM_ASKING) return SM_FULL; s->asking[s->asks++] = a; return SM_OK;
    }
    case PEOPLE: {
        size_t from = r_num(r); if (r->bad) return SM_BAD; int n = s->folk - (int)from; if (n < 0) n = 0; if (n > 20) n = 20;
        w_arr(w, 3); w_num(w, s->folk); w_arr(w, 5 * n); for (int i = from; i < (int)from + n; i++) { w_bin(w, s->people[i].id, 8); w_bin(w, s->people[i].pub, SM_PUB); w_num(w, s->people[i].role); w_str(w, s->people[i].name); w_num(w, s->ticks - s->people[i].since); }
        int k = from ? 0 : s->asks; w_arr(w, 4 * k); for (int i = 0; i < k; i++) { w_bin(w, s->asking[i].id, 8); w_str(w, s->asking[i].name); w_str(w, s->asking[i].note); w_num(w, s->ticks - s->asking[i].at); } return SM_OK;
    }
    case PERSON: return person(s, c, r);
    case CLOCK: {
        int64_t wall = r_int(r); if (r->bad || wall < 1700000000000) return SM_BAD;
        // While it had no power it did not count. The first clock of someone it knows makes up for that.
        if (!s->wall) { int64_t last = 0; s->b.load(s->b.ctx, "wall", &last, 8); uint32_t up = now(s) / 1000; int64_t away = (wall - last) / 1000 - up; if (last && away > 60 && away < 30 * 86400) { s->ticks += away; mail_sweep(s); } }
        s->wall = wall; s->wall_at = now(s); s->b.save(s->b.ctx, "wall", &wall, 8); return SM_OK;
    }
    case MAIL_LIST: {
        uint64_t from = r_num(r); if (r->bad) return SM_BAD; int n = from < (uint64_t)s->letters ? s->letters - (int)from : 0; if (n > 60) n = 60;
        w_arr(w, 2); w_num(w, s->letters); w_arr(w, 6 * n); for (int i = from; i < (int)from + n; i++) { sm_letter *l = &s->mail[i]; uint32_t old = s->ticks - l->came; w_bin(w, l->key, 8); w_bin(w, l->id, 8); w_bin(w, l->to, l->room ? 0 : 16); w_num(w, l->sort); w_num(w, l->bytes); w_num(w, old >= l->life ? 0 : l->life - old); } return SM_OK;
    }
    case MAIL_PUT: {
        uint8_t key[8]; r_fix(r, key, 8); uint32_t total = r_num(r), at = r_num(r); size_t n; const uint8_t *d = r_bin(r, &n); if (r->bad) return SM_BAD;
        if (at == 0) { sm_letter l = {0}; memcpy(l.key, key, 8); l.bytes = total; r_fix(r, l.id, 8); size_t to; const uint8_t *who = r_bin(r, &to); if (!who || (to && to != 16)) return SM_BAD; l.room = !to; if (to) memcpy(l.to, who, 16); l.sort = r_num(r); l.life = r_num(r); r_fix(r, l.lock, 32); if (r->bad) return SM_BAD; int result = mail_begin(s, &c->up, &l, c->id); if (result != SM_OK) return result; }
        if (!c->up.file || c->up.what != 0 || memcmp(c->up.key, key, 8)) return SM_MISSING; int result = upload_add(s, &c->up, at, d, n); if (result == SM_OK && c->up.got == c->up.total) result = mail_commit(s, &c->up); return result;
    }
    case MAIL_GET: {
        uint8_t key[8]; r_fix(r, key, 8); uint64_t at = r_num(r); if (r->bad) return SM_BAD; size_t n = SM_DATA; sm_letter l; int result = mail_read(s, key, at, data, &n, &l); if (result != SM_OK) return result;
        w_arr(w, 3); w_num(w, l.bytes); w_num(w, s->ticks - l.came + l.before); w_bin(w, data, n); return SM_OK;
    }
    case MAIL_GONE: { size_t n = r_arr(r) / 2; int took = 0; while (n--) { uint8_t id[8], key[16]; if (!r_fix(r, id, 8) || !r_fix(r, key, 16)) return SM_BAD; took += mail_gone(s, id, key); } w_num(w, took); return SM_OK; }
    case MAIL_KEYS: w_arr(w, 2 * s->gones); for (int i = 0; i < s->gones; i++) { w_bin(w, s->gone[i].id, 8); w_bin(w, s->gone[i].key, 16); } return SM_OK;
    case SHELF_LIST: {
        uint64_t from = r_num(r); if (r->bad) return SM_BAD; static sm_file f; int shown = 0, i = from; sm_w list = {data, SM_DATA, 0, false};
        for (; i < s->files && shown < 12; i++) if ((c->role || s->shelf[i].flags & SM_PUBLIC) && shelf_meta(s, s->shelf[i].id, &f)) {
            sm_w one = list; w_bin(&one, f.id, 8); w_str(&one, f.name); w_str(&one, f.title); w_str(&one, f.kind); w_num(&one, f.size); w_bin(&one, f.sha, 32); w_num(&one, f.flags); w_bool(&one, !memcmp(f.by, c->id, 8)); if (one.bad) break; list = one; shown++;
        }
        w_arr(w, 3); w_num(w, s->files); w_num(w, i); w_arr(w, 8 * shown); w_raw(w, data, list.n); return SM_OK;
    }
    case SHELF_PUT: {
        uint8_t id[8]; r_fix(r, id, 8); uint32_t total = r_num(r), at = r_num(r); size_t n; const uint8_t *d = r_bin(r, &n); if (r->bad) return SM_BAD;
        if (at == 0) { sm_file f = {0}; memcpy(f.id, id, 8); f.size = total; r_str(r, f.name, sizeof f.name); r_str(r, f.title, sizeof f.title); r_str(r, f.kind, sizeof f.kind); r_fix(r, f.sha, 32); f.flags = r_num(r) & (SM_PUBLIC | SM_SHARED); memcpy(f.by, c->id, 8); f.added = s->ticks; if (r->bad) return SM_BAD; int result = shelf_begin(s, &c->up, &f); if (result != SM_OK) return result; }
        if (!c->up.file || c->up.what != 1 || memcmp(c->up.key, id, 8)) return SM_MISSING; int result = upload_add(s, &c->up, at, d, n); if (result == SM_OK && c->up.got == c->up.total) result = shelf_commit(s, &c->up); return result;
    }
    case SHELF_GET: {
        uint8_t id[8]; r_fix(r, id, 8); uint64_t at = r_num(r); if (r->bad) return SM_BAD; int i = shelf_find(s, id); if (i < 0) return SM_MISSING; if (!c->role && !(s->shelf[i].flags & SM_PUBLIC)) return SM_DENIED;
        size_t n = SM_DATA; int result = shelf_read(s, id, at, data, &n); if (result != SM_OK) return result; w_arr(w, 2); w_num(w, s->shelf[i].size); w_bin(w, data, n); return SM_OK;
    }
    case SHELF_DROP: { uint8_t id[8]; sm_file f; r_fix(r, id, 8); if (r->bad) return SM_BAD; if (c->role != SM_OWNER && (!shelf_meta(s, id, &f) || memcmp(f.by, c->id, 8))) return SM_DENIED; return shelf_drop(s, id) ? SM_OK : SM_MISSING; }
    case SHELF_FLAG: { uint8_t id[8]; r_fix(r, id, 8); uint32_t flags = r_num(r); if (r->bad) return SM_BAD; return shelf_flags(s, id, flags) ? SM_OK : SM_MISSING; }
    case FW_BEGIN: return fw_begin(s, c, r);
    case FW_DATA: {
        uint32_t at = r_num(r); size_t n; const uint8_t *d = r_bin(r, &n); if (r->bad) return SM_BAD; if (s->fw_by != c) return SM_MISSING; if (at != s->fw_got || !n || n > s->fw_size - at) return SM_BAD;
        if (!s->b.fw_write(s->b.ctx, at, d, n)) { fw_stop(s); return SM_FULL; } sm_sum_add(s->fw_sum, d, n); s->fw_got += n; s->fw_moved = now(s); return SM_OK;
    }
    case FW_END: {
        if (s->fw_by != c) return SM_MISSING; if (s->fw_got != s->fw_size) return SM_BAD; uint8_t sum[32]; sm_sum_end(s->fw_sum, sum); s->fw_sum = NULL; s->fw_by = NULL;
        bool same = !memcmp(sum, s->fw_sha, 32); bool set = s->b.fw_end(s->b.ctx, same); if (!same) return SM_BROKEN; if (!set) return SM_FULL; s->restart_at = now(s) + 800; return SM_OK;
    }
    case FW_BACK: if (!s->b.go_back(s->b.ctx)) return SM_MISSING; s->restart_at = now(s) + 800; return SM_OK;
    case FW_STATE: { sm_slots f = {0}; s->b.slots(s->b.ctx, &f); w_arr(w, 6); w_str(w, f.running); w_num(w, f.build); w_bool(w, f.trial); if (f.other[0]) w_str(w, f.other); else w_nil(w); w_bool(w, f.can_return); w_bool(w, s->b.release != NULL); return SM_OK; }
    case RESTART: s->restart_at = now(s) + 800; return SM_OK;
    case RESET: { char word[6]; r_str(r, word, sizeof word); if (r->bad || strcmp(word, "erase")) return SM_BAD; while (s->letters) mail_drop(s, 0); while (s->files) shelf_drop(s, s->shelf[0].id); s->b.erase(s->b.ctx); s->restart_at = now(s) + 800; return SM_OK; }
    case BLINK: if (!s->b.blink) return SM_UNABLE; s->b.blink(s->b.ctx); return SM_OK;
    // The secret of the station is not in it. A copy can be put back on any station that this person owns.
    case BACKUP: w_arr(w, 3); w_num(w, 1); put_config(w, &s->c); if (s->folk > 24) { w->bad = true; return SM_FULL; } put_people(w, s); return SM_OK;
    case RESTORE: return restore(s, c, r);
    }
    return SM_UNABLE;
}

static void counted(uint64_t n, uint8_t nonce[12]) { memset(nonce, 0, 4); for (int i = 0; i < 8; i++) nonce[4 + i] = n >> 8 * (7 - i); }
size_t sm_take(sm_station *s, sm_session *c, const uint8_t *in, size_t n, uint8_t *out, size_t cap) {
    s->bytes_in += n; if (c->state == 0) return meet(s, c, in, n, out, cap);
    if (n < 18 || n > SM_FRAME || in[0] != 3 || cap < SM_FRAME) return 0;
    uint8_t nonce[12], *plain = malloc(SM_FRAME + SM_FRAME + SM_DATA); if (!plain) return 0; uint8_t *said = plain + SM_FRAME, *data = said + SM_FRAME; size_t size = 0;
    counted(c->got++, nonce); if (!sm_open(c->in, nonce, "\3", 1, in + 1, n - 1, plain)) goto end;
    // A role can be taken away while the line is open.
    if (c->proved) { int i = known(s, c->pub); c->role = i < 0 ? SM_NOBODY : s->people[i].role; }
    sm_r r = {plain, n - 17, 0, false}; size_t parts = r_arr(&r); uint64_t number = r_num(&r), op = r_num(&r); if (r.bad || parts < 2) goto end;
    sm_w w = {said, SM_FRAME - 17, 0, false}; w_arr(&w, 3); w_num(&w, number); size_t at = w.n; w_num(&w, SM_OK); size_t body = w.n;
    int result = op > 255 ? SM_UNABLE : serve(s, c, (int)op, &r, &w, data); if (w.bad && result == SM_OK) result = SM_FULL;
    if (result != SM_OK) { w.bad = false; w.n = at; w_num(&w, result); w_nil(&w); } else if (w.n == body) w_nil(&w);
    counted(c->sent++, nonce); out[0] = 3; if (sm_close(c->out, nonce, "\3", 1, said, w.n, out + 1)) size = w.n + 17;
end:
    memset(plain, 0, SM_FRAME); free(plain); s->bytes_out += size; return size;
}
