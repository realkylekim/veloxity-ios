// Runs the station's own code on this machine: the same files that go onto the chip, with folders and memory in place of
// flash. Radio packets go through a line that loses some.
#include "../core/sm.h"
#include <assert.h>
#include <psa/crypto.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) { printf("FAILED %s:%d  %s\n", __FILE__, __LINE__, #x); exit(1); } } while (0)
static uint64_t clock_ms = 1000;
typedef struct { char name[8]; uint8_t data[8192]; size_t n; } Slot;
typedef struct Bench { char dir[64]; Slot slots[8]; uint64_t disk; int applied, restarts; uint8_t fw[4096]; bool fw_set; sm_station *others[4]; int loss; long packets, lost; sm_station *me; } Bench;
static uint64_t b_now(void *c) { (void)c; return clock_ms; }
static size_t b_load(void *c, const char *n, void *o, size_t cap) { Bench *b = c; for (int i = 0; i < 8; i++) if (!strcmp(b->slots[i].name, n)) { size_t m = b->slots[i].n < cap ? b->slots[i].n : cap; memcpy(o, b->slots[i].data, m); return m; } return 0; }
static bool b_save(void *c, const char *n, const void *d, size_t m) { Bench *b = c; for (int i = 0; i < 8; i++) if (!strcmp(b->slots[i].name, n) || !b->slots[i].name[0]) { strcpy(b->slots[i].name, n); memcpy(b->slots[i].data, d, m); b->slots[i].n = m; return true; } return false; }
static void b_erase(void *c) { memset(((Bench *)c)->slots, 0, sizeof ((Bench *)c)->slots); }
static void b_space(void *c, uint64_t *t, uint64_t *f) { Bench *b = c; *t = b->disk; uint64_t used = b->me ? b->me->mail_bytes + b->me->shelf_bytes : 0; *f = *t > used ? *t - used : 0; }
static void b_heap(void *c, uint32_t *f, uint32_t *l) { (void)c; *f = 100000; *l = 50000; }
static int b_clients(void *c, sm_client *o, int cap) { (void)c; (void)cap; o[0] = (sm_client){{1, 2, 3, 4, 5, 6}, -40, 1, 9}; return 1; }
static void b_power(void *c, sm_power *p) { (void)c; p->known = false; }
static bool b_warm(void *c, float *w) { (void)c; *w = 31.5f; return true; }
static const char *b_woke(void *c) { (void)c; return "power"; }
static void b_apply(void *c, const sm_config *g) { (void)g; ((Bench *)c)->applied++; }
static struct { sm_station *to; uint8_t d[SM_RADIO]; size_t n; int8_t rssi; } air[4000]; static int flying;
static void land(void) { for (int i = 0; i < flying; i++) sm_air(air[i].to, air[i].d, air[i].n, air[i].rssi); flying = 0; }
static bool b_radio(void *c, const uint8_t *d, size_t n) { Bench *b = c; CHECK(n <= SM_RADIO); for (int i = 0; i < 4 && b->others[i]; i++) { b->packets++; if (rand() % 100 < b->loss) { b->lost++; continue; } if (flying < 4000) { air[flying].to = b->others[i]; memcpy(air[flying].d, d, n); air[flying].n = n; air[flying++].rssi = -50 - i; } } return true; }
static bool b_fb(void *c, uint32_t n) { (void)c; return n <= 4096; }
static bool b_fw(void *c, uint32_t at, const uint8_t *d, size_t n) { memcpy(((Bench *)c)->fw + at, d, n); return true; }
static bool b_fe(void *c, bool good) { ((Bench *)c)->fw_set = good; return good; }
static void b_slots(void *c, sm_slots *s) { (void)c; strcpy(s->running, "1.0"); s->build = 1; }
static bool b_back(void *c) { (void)c; return false; }
static void b_restart(void *c) { ((Bench *)c)->restarts++; }
static void b_blink(void *c) { (void)c; }
static sm_key release_key;
static sm_board board(Bench *b, const char *dir) {
    snprintf(b->dir, sizeof b->dir, "%s", dir); mkdir(dir, 0755); if (!b->disk) b->disk = 2000000;
    return (sm_board){.ctx = b, .chip = "esp32s3", .model = "bench", .version = "1.0", .build = 1, .radios = 7, .folder = b->dir, .release = release_key.pub, .letters = 64, .files = 32, .now = b_now, .load = b_load, .save = b_save, .erase = b_erase, .space = b_space, .heap = b_heap, .clients = b_clients, .power = b_power, .warmth = b_warm, .woke = b_woke, .apply = b_apply, .radio = b_radio, .fw_begin = b_fb, .fw_write = b_fw, .fw_end = b_fe, .slots = b_slots, .go_back = b_back, .restart = b_restart, .blink = b_blink};
}

// MARK: The other end of a line, written on its own from the description
typedef struct { sm_station *s; sm_session line; uint8_t in[32], out[32], mark[32]; uint64_t sent, got; int number; uint8_t reply[SM_FRAME]; size_t n; sm_key key; } Phone;
static void dial(Phone *p, sm_station *s) {
    p->s = s; sm_session_start(&p->line); p->sent = p->got = 0; sm_key once; CHECK(sm_key_new(&once)); uint8_t a[86] = {1, 'S', 'M', 'S', '1'}, r[SM_FRAME], h[32], x[32]; memcpy(a + 5, once.pub, 65); sm_random(a + 70, 16);
    CHECK(sm_take(s, &p->line, a, 86, r, sizeof r) == 211 && r[0] == 2);
    sm_sha((sm_part[]){{"starmesh station 1 welcome", 26}, {a, 86}, {r, 147}}, 3, h); CHECK(sm_verify(r + 1, h, r + 147)); CHECK(!memcmp(r + 1, s->key.pub, 65));
    CHECK(sm_agree(&once, r + 66, x)); sm_sha((sm_part[]){{"starmesh station 1", 18}, {a, 86}, {r, 211}}, 3, p->mark); sm_derive(x, p->mark, "to station", p->out); sm_derive(x, p->mark, "from station", p->in);
}
static int call(Phone *p, int op, sm_w *args, int count, sm_r *back) {
    uint8_t b[SM_FRAME], c[SM_FRAME], r[SM_FRAME], nonce[12] = {0}; sm_w w = {b, sizeof b, 0, false}; w_arr(&w, 2 + count); w_num(&w, ++p->number); w_num(&w, op); if (args) w_raw(&w, args->p, args->n); CHECK(!w.bad);
    for (int i = 0; i < 8; i++) nonce[4 + i] = p->sent >> 8 * (7 - i); p->sent++; c[0] = 3; CHECK(sm_close(p->out, nonce, "\3", 1, b, w.n, c + 1));
    size_t n = sm_take(p->s, &p->line, c, w.n + 17, r, sizeof r); if (!n) return -1;
    for (int i = 0; i < 8; i++) nonce[4 + i] = p->got >> 8 * (7 - i); p->got++; CHECK(sm_open(p->in, nonce, "\3", 1, r + 1, n - 1, p->reply)); p->n = n - 17;
    *back = (sm_r){p->reply, p->n, 0, false}; CHECK(r_arr(back) == 3 && r_num(back) == (uint64_t)p->number); return (int)r_num(back);
}
#define ARGS uint8_t _b[SM_FRAME]; sm_w a = {_b, sizeof _b, 0, false}; sm_r r
static int enter(Phone *p) { ARGS; uint8_t h[32], sig[64]; sm_sha((sm_part[]){{"starmesh station 1 enter", 24}, {p->mark, 32}}, 2, h); CHECK(sm_sign(&p->key, h, sig)); w_bin(&a, p->key.pub, 65); w_bin(&a, sig, 64); CHECK(call(p, 2, &a, 2, &r) == SM_OK); r_arr(&r); return (int)r_num(&r); }
static int claim(Phone *p, const char *code) { ARGS; uint8_t m[32]; sm_hmac((uint8_t *)code, strlen(code), (sm_part[]){{"claim", 5}, {p->mark, 32}, {p->key.pub, 65}}, 3, m); w_bin(&a, m, 32); w_str(&a, "Mina"); w_str(&a, "Harbour"); return call(p, 3, &a, 3, &r); }

typedef struct { uint8_t data[60000]; size_t n; uint8_t id[8], key[8], to[16], lock[32], proof[16]; } Letter;
static void letter(Letter *l, const char *name, size_t size) {
    char from[33], to[33], a[100], b[100]; sm_random(l->to, 16); sm_hex(l->to, 16, to); uint8_t f[16]; sm_random(f, 16); sm_hex(f, 16, from); snprintf(a, 100, "//%s/letter", to); snprintf(b, 100, "//%s/%s", from, name);
    sm_w w = {l->data, sizeof l->data, 0, false}; uint8_t open = 0x9f, end = 0xff; w_raw(&w, &open, 1); w_arr(&w, 9); w_num(&w, 7); w_num(&w, 0); w_num(&w, 2); w_arr(&w, 2); w_num(&w, 1); w_str(&w, a); w_arr(&w, 2); w_num(&w, 1); w_str(&w, b); w_arr(&w, 2); w_num(&w, 1); w_num(&w, 0); w_arr(&w, 2); w_num(&w, 5); w_num(&w, 0); w_num(&w, 1000); w_bin(&w, "abcd", 4);
    uint8_t *body = malloc(size); sm_random(body, size); w_bin(&w, body, size); free(body); w_raw(&w, &end, 1); CHECK(!w.bad); l->n = w.n;
    uint8_t h[32]; sm_hash((sm_part[]){{"starmesh bundle", 15}, {from, 32}, {name, strlen(name)}}, 3, h); memcpy(l->id, h, 8); memcpy(l->key, h, 8); sm_random(l->proof, 16); sm_hash((sm_part[]){{l->proof, 16}}, 1, l->lock);
}
static int post(Phone *p, const Letter *l, int life) {
    int result = 0; for (size_t at = 0; at < l->n && !result; at += SM_DATA) { ARGS; size_t n = l->n - at < SM_DATA ? l->n - at : SM_DATA; w_bin(&a, l->key, 8); w_num(&a, l->n); w_num(&a, at); w_bin(&a, l->data + at, n); if (!at) { w_bin(&a, l->id, 8); w_bin(&a, l->to, 16); w_num(&a, 1); w_num(&a, life); w_bin(&a, l->lock, 32); } result = call(p, 17, &a, at ? 4 : 9, &r); } return result;
}
static int fetch(Phone *p, const Letter *l, uint8_t *out, size_t *n, uint32_t *lain) { *n = 0; for (;;) { ARGS; w_bin(&a, l->key, 8); w_num(&a, *n); int result = call(p, 18, &a, 2, &r); if (result) return result; r_arr(&r); size_t total = r_num(&r); *lain = r_num(&r); size_t m; const uint8_t *d = r_bin(&r, &m); CHECK(d); memcpy(out + *n, d, m); *n += m; if (*n >= total) return 0; CHECK(m); } }
static int shelve(Phone *p, const uint8_t *d, size_t n, const char *name, int flags, uint8_t id[8]) {
    uint8_t sha[32]; sm_sha((sm_part[]){{d, n}}, 1, sha); memcpy(id, sha, 8); int result = 0;
    for (size_t at = 0; at < n && !result; at += SM_DATA) { ARGS; size_t m = n - at < SM_DATA ? n - at : SM_DATA; w_bin(&a, id, 8); w_num(&a, n); w_num(&a, at); w_bin(&a, d + at, m); if (!at) { w_str(&a, name); w_str(&a, "潮汐時刻表與避難路線，港區的每一個人都應該帶著它"); w_str(&a, "text/plain"); w_bin(&a, sha, 32); w_num(&a, flags); } result = call(p, 33, &a, at ? 4 : 9, &r); } return result;
}
static int configure(Phone *p, sm_w *pairs, int n) { ARGS; w_arr(&a, 2 * n); w_raw(&a, pairs->p, pairs->n); return call(p, 6, &a, 1, &r); }
static uint8_t buffer[70000];

int main(int argc, char **argv) {
    CHECK(argc == 2 && !chdir(argv[1])); CHECK(sm_crypto_start()); CHECK(sm_key_new(&release_key)); srand(4);
    static Bench b1, b2, b3; static sm_station s1, s2, s3; sm_board c = board(&b1, "one"); b1.me = &s1; CHECK(sm_start(&s1, &c));
    CHECK(!sm_claimed(&s1) && strlen(s1.code) == 10 && strlen(s1.c.pass) == 12); char code[11]; strcpy(code, s1.code);

    // Ownership
    static Phone owner, friend, other; sm_key_new(&owner.key); sm_key_new(&friend.key); sm_key_new(&other.key); sm_r r;
    dial(&owner, &s1); CHECK(call(&owner, 4, NULL, 0, &r) == SM_DENIED); CHECK(enter(&owner) == SM_NOBODY); CHECK(claim(&owner, "WRONGCODE2") == SM_DENIED);
    for (int i = 0; i < 4; i++) claim(&owner, "WRONGCODE2"); CHECK(claim(&owner, code) == SM_BUSY); clock_ms += 61000; CHECK(claim(&owner, code) == SM_OK); CHECK(sm_claimed(&s1));
    dial(&other, &s1); CHECK(enter(&other) == SM_NOBODY); CHECK(claim(&other, code) == SM_DENIED); CHECK(call(&other, 5, NULL, 0, &r) == SM_DENIED); puts("ok  claimed once, by the code, and never again");

    // A line that was touched ends
    { uint8_t bad[60] = {3}, out[SM_FRAME]; sm_random(bad + 1, 59); Phone t = owner; dial(&t, &s1); CHECK(sm_take(&s1, &t.line, bad, 60, out, sizeof out) == 0); }
    { static Phone t; t.key = owner.key; dial(&t, &s1); uint8_t h[32] = {7}, sig[64]; sm_sign(&other.key, h, sig); ARGS; w_bin(&a, owner.key.pub, 65); w_bin(&a, sig, 64); CHECK(call(&t, 2, &a, 2, &r) == SM_DENIED); CHECK(call(&t, 5, NULL, 0, &r) == SM_DENIED); } puts("ok  a stranger with the owner's name stays a stranger");

    // Letting someone in
    dial(&friend, &s1); CHECK(enter(&friend) == SM_NOBODY); { ARGS; w_str(&a, "Jun"); w_str(&a, "From the next house"); CHECK(call(&friend, 7, &a, 2, &r) == SM_OK); }
    { ARGS; w_num(&a, 0); CHECK(call(&owner, 8, &a, 1, &r) == SM_OK); r_arr(&r); CHECK(r_num(&r) == 1); r_skip(&r); CHECK(r_arr(&r) == 4); uint8_t id[8]; CHECK(r_fix(&r, id, 8)); a.n = 0; w_bin(&a, id, 8); w_num(&a, 1); CHECK(call(&owner, 9, &a, 2, &r) == SM_OK); }
    CHECK(call(&friend, 4, NULL, 0, &r) == SM_OK); CHECK(call(&friend, 5, NULL, 0, &r) == SM_DENIED); puts("ok  someone asks and is let in, and the settings stay closed to them");

    // Letters
    static Letter l1, l2, big; letter(&l1, "a1", 5000); letter(&l2, "a2", 48000); size_t n; uint32_t lain;
    sm_tick(&s1); CHECK(post(&other, &l1, 3600) == SM_DENIED); CHECK(post(&friend, &l1, 3600) == SM_OK); CHECK(post(&friend, &l1, 3600) == SM_HAVE); CHECK(post(&owner, &l2, 7200) == SM_OK);
    { Letter bad = l1; bad.key[0] ^= 1; bad.id[0] ^= 1; CHECK(post(&friend, &bad, 3600) == SM_BROKEN); }
    clock_ms += 100000; sm_tick(&s1); CHECK(fetch(&owner, &l1, buffer, &n, &lain) == SM_OK && n == l1.n && !memcmp(buffer, l1.data, n) && lain == 100); puts("ok  a letter waits, comes back byte for byte, and knows how long it lay");
    // Power off and on
    sm_stop(&s1); CHECK(sm_start(&s1, &c)); CHECK(s1.letters == 2 && s1.folk == 2 && !memcmp(s1.key.pub, owner.s->key.pub, 65)); dial(&owner, &s1); CHECK(enter(&owner) == SM_OWNER); dial(&friend, &s1); CHECK(enter(&friend) == SM_MEMBER); CHECK(fetch(&owner, &l2, buffer, &n, &lain) == SM_OK && !memcmp(buffer, l2.data, n)); puts("ok  everything is still there after a restart");
    { ARGS; w_arr(&a, 2); w_bin(&a, l1.id, 8); w_bin(&a, l2.proof, 16); CHECK(call(&friend, 19, &a, 1, &r) == SM_OK && r_num(&r) == 0 && s1.letters == 2); a.n = 0; w_arr(&a, 2); w_bin(&a, l1.id, 8); w_bin(&a, l1.proof, 16); CHECK(call(&friend, 19, &a, 1, &r) == SM_OK && r_num(&r) == 1 && s1.letters == 1); CHECK(post(&owner, &l1, 3600) == SM_HAVE); } puts("ok  only the true proof takes a letter away, and it does not come back");
    int full = 0, put = 0; for (int i = 0; i < 40; i++) { char name[8]; snprintf(name, 8, "f%d", i); letter(&big, name, 40000); int x = post(&friend, &big, 600 + i); if (x == SM_FULL) full++; else if (x == SM_OK) put++; } CHECK(put > 5 && full > 5 && s1.mail_bytes <= 1000000); CHECK(mail_find(&s1, l2.key) >= 0); puts("ok  one person cannot fill it");
    clock_ms += 8000000; for (int i = 0; i < 40; i++) { clock_ms += 1000; sm_tick(&s1); } CHECK(s1.letters == 0 && s1.mail_bytes == 0); puts("ok  what has run out is gone");

    // The library
    static uint8_t book[300000]; sm_random(book, sizeof book); uint8_t id[8]; CHECK(shelve(&friend, book, sizeof book, "tides.txt", SM_PUBLIC, id) == SM_DENIED); CHECK(shelve(&owner, book, sizeof book, "tides.txt", SM_PUBLIC | SM_SHARED, id) == SM_OK); uint8_t hidden[8]; CHECK(shelve(&owner, book, 2000, "notes.txt", 0, hidden) == SM_OK);
    dial(&other, &s1); { ARGS; w_num(&a, 0); CHECK(call(&other, 32, &a, 1, &r) == SM_OK); r_arr(&r); r_num(&r); r_num(&r); CHECK(r_arr(&r) == 8); a.n = 0; w_bin(&a, hidden, 8); w_num(&a, 0); CHECK(call(&other, 34, &a, 2, &r) == SM_DENIED); }
    size_t at = 0; while (at < sizeof book) { ARGS; w_bin(&a, id, 8); w_num(&a, at); CHECK(call(&other, 34, &a, 2, &r) == SM_OK); r_arr(&r); r_num(&r); size_t m; const uint8_t *d = r_bin(&r, &m); CHECK(d && !memcmp(d, book + at, m)); at += m; } puts("ok  a guest reads what is open to all, and does not see the rest");

    // Settings, copies
    { uint8_t pb[200]; sm_w p = {pb, 200, 0, false}; w_num(&p, 4); w_str(&p, "short"); CHECK(configure(&owner, &p, 1) == SM_BAD); p.n = 0; w_num(&p, 9); w_num(&p, 0); CHECK(configure(&owner, &p, 1) == SM_BAD); }
    CHECK(call(&owner, 67, NULL, 0, &r) == SM_OK); static uint8_t copy[SM_FRAME]; size_t copied = r.n - r.at; memcpy(copy, r.p + r.at, copied); { uint8_t pb[200]; sm_w p = {pb, 200, 0, false}; w_num(&p, 1); w_str(&p, "Lighthouse"); CHECK(configure(&owner, &p, 1) == SM_OK && !strcmp(s1.c.name, "Lighthouse") && b1.applied == 1); }
    { ARGS; w_bin(&a, copy, copied); CHECK(call(&owner, 68, &a, 1, &r) == SM_OK && !strcmp(s1.c.name, "Harbour") && s1.folk == 2); a.n = 0; w_bin(&a, copy, copied - 1); CHECK(call(&owner, 68, &a, 1, &r) == SM_BROKEN && s1.folk == 2); } CHECK(enter(&owner) == SM_OWNER); puts("ok  settings are kept, checked, copied and put back");

    // Firmware
    static uint8_t image[4000]; sm_random(image, sizeof image); uint8_t mb[128], h[32], sig[64], sha[32]; sm_sha((sm_part[]){{image, sizeof image}}, 1, sha);
    for (int round = 0; round < 5; round++) {
        sm_w m = {mb, 128, 0, false}; w_arr(&m, 6); w_num(&m, 1); w_str(&m, round == 1 ? "esp32c3" : "esp32s3"); w_str(&m, "1.1"); w_num(&m, 2); w_num(&m, sizeof image); w_bin(&m, sha, 32); sm_sha((sm_part[]){{"starmesh firmware 1", 19}, {mb, m.n}}, 2, h); sm_sign(round == 2 ? &owner.key : &release_key, h, sig);
        ARGS; w_bin(&a, mb, m.n); if (round == 3) w_nil(&a); else w_bin(&a, sig, 64); int x = call(&owner, 48, &a, 2, &r); CHECK(x == (round == 1 ? SM_UNABLE : round == 2 || round == 3 ? SM_UNSIGNED : SM_OK)); if (x) continue;
        for (size_t at = 0; at < sizeof image; at += 1000) { a.n = 0; w_num(&a, at); uint8_t part[1000]; memcpy(part, image + at, 1000); if (round == 0 && at == 2000) part[5] ^= 1; w_bin(&a, part, 1000); CHECK(call(&owner, 49, &a, 2, &r) == SM_OK); }
        CHECK(call(&owner, 50, NULL, 0, &r) == (round == 0 ? SM_BROKEN : SM_OK)); CHECK(b1.fw_set == (round != 0)); CHECK(call(&friend, 48, &a, 1, &r) == SM_DENIED);
    }
    clock_ms += 1000; sm_tick(&s1); CHECK(b1.restarts == 1); puts("ok  firmware is only taken whole, for this chip, and with the right signature");

    // Three stations, of which the outer two do not hear each other, on a line that loses every third packet
    sm_board c2 = board(&b2, "two"), c3 = board(&b3, "three"); b2.me = &s2; b3.me = &s3; CHECK(sm_start(&s2, &c2) && sm_start(&s3, &c3)); static Phone o2, o3; o2.key = o3.key = owner.key; dial(&o2, &s2); enter(&o2); CHECK(claim(&o2, s2.code) == SM_OK); dial(&o3, &s3); enter(&o3); CHECK(claim(&o3, s3.code) == SM_OK);
    uint8_t fleet[32]; sm_random(fleet, 32); Phone *all[3] = {&owner, &o2, &o3}; for (int i = 0; i < 3; i++) { uint8_t pb[200]; sm_w p = {pb, 200, 0, false}; w_num(&p, 9); w_num(&p, 31); w_num(&p, 10); w_bin(&p, fleet, 32); CHECK(configure(all[i], &p, 2) == SM_OK); }
    b1.others[0] = &s2; b2.others[0] = &s1; b2.others[1] = &s3; b3.others[0] = &s2; b1.loss = b2.loss = b3.loss = 33; b1.packets = b1.lost = 0;
    letter(&l1, "far", 47000); CHECK(post(&owner, &l1, 86400) == SM_OK); uint64_t began = clock_ms; while ((s3.letters == 0 || shelf_find(&s3, id) < 0) && clock_ms - began < 900000) { clock_ms += 50; sm_tick(&s1); sm_tick(&s2); sm_tick(&s3); land(); }
    CHECK(s3.letters == 1 && shelf_find(&s3, id) >= 0); CHECK(shelf_find(&s3, hidden) < 0); CHECK(fetch(&o3, &l1, buffer, &n, &lain) == SM_OK && n == l1.n && !memcmp(buffer, l1.data, n)); CHECK(lain >= (clock_ms - began) / 1000 - 3); CHECK(s3.nears == 1 && s2.nears == 2 && s1.peers[0].nears == 2); printf("ok  a letter and 300 KB of library crossed three stations in %.0f s with %.0f%% lost\n", (clock_ms - began) / 1000.0, 100.0 * b1.lost / b1.packets);
    { ARGS; w_arr(&a, 2); w_bin(&a, l1.id, 8); w_bin(&a, l1.proof, 16); CHECK(call(&o3, 19, &a, 1, &r) == SM_OK); } began = clock_ms; while (s1.letters && clock_ms - began < 300000) { clock_ms += 50; sm_tick(&s1); sm_tick(&s2); sm_tick(&s3); land(); } CHECK(s1.letters == 0 && s2.letters == 0 && s3.letters == 0); puts("ok  once read, every copy on the way is let go");

    // Random bytes everywhere do no harm (this build looks for reads outside of memory)
    b1.loss = 100; for (int i = 0; i < 60000; i++) { uint8_t junk[400]; size_t m = rand() % 400; for (size_t j = 0; j < m; j++) junk[j] = rand(); if (i % 3 == 0 && m > 2) { ARGS; w_raw(&a, junk, m > 60 ? 60 : m); int op = junk[0] % 70; if (op != 50 && op != 65 && op != 6) call(&owner, op, &a, 1 + junk[1] % 6, &r); } else if (flying = 0, i % 3 == 1) sm_air(&s2, junk, m, 0); else { sm_session x; uint8_t out[SM_FRAME]; sm_session_start(&x); sm_take(&s1, &x, junk, m, out, sizeof out); sm_session_end(&s1, &x); } } puts("ok  60 000 broken requests");
    sm_stop(&s1); sm_stop(&s2); sm_stop(&s3); puts("ALL PASSED"); return 0;
}
