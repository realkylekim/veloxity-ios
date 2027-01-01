// StarMesh Station, the part that knows no hardware. It runs the same on an ESP32 and on a Mac, where it is tested.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define SM_PROTO 1
#define SM_FRAME 4096       // the longest frame in either direction, closed
#define SM_DATA 3072        // the most bytes of a file in one answer
#define SM_PUB 65
#define SM_SIG 64
#define SM_LETTER 65536     // pieces of letters are 48 000 bytes, and what is written around them
#define SM_WEEK (7 * 86400u)
#define SM_MEMBERS 48
#define SM_ASKING 12
#define SM_PEERS 12
#define SM_RADIO 250        // one ESP-NOW packet that every chip can take

// MARK: CBOR, in the shortest form
typedef struct { uint8_t *p; size_t cap, n; bool bad; } sm_w;
typedef struct { const uint8_t *p; size_t n, at; bool bad; } sm_r;
void w_num(sm_w *w, uint64_t v);
void w_int(sm_w *w, int64_t v);
void w_arr(sm_w *w, size_t n);
void w_bin(sm_w *w, const void *d, size_t n);
void w_str(sm_w *w, const char *s);
void w_bool(sm_w *w, bool v);
void w_nil(sm_w *w);
void w_raw(sm_w *w, const void *d, size_t n);
uint64_t r_num(sm_r *r);
int64_t r_int(sm_r *r);
size_t r_arr(sm_r *r);
const uint8_t *r_bin(sm_r *r, size_t *n);
bool r_fix(sm_r *r, uint8_t *out, size_t n);
bool r_str(sm_r *r, char *out, size_t cap);
bool r_bool(sm_r *r);
bool r_nil(sm_r *r);         // true and past it when nothing stands here
void r_skip(sm_r *r);

// MARK: Cryptography: P-256, SHA-256, AES-256-GCM through the PSA interface
typedef struct { uint8_t secret[32], pub[SM_PUB]; } sm_key;
typedef struct { const void *p; size_t n; } sm_part;
bool sm_crypto_start(void);
void sm_random(void *out, size_t n);
bool sm_key_new(sm_key *k);
bool sm_key_load(sm_key *k, const uint8_t secret[32]);
bool sm_sign(const sm_key *k, const uint8_t hash[32], uint8_t sig[SM_SIG]);
bool sm_verify(const uint8_t pub[SM_PUB], const uint8_t hash[32], const uint8_t sig[SM_SIG]);
bool sm_agree(const sm_key *k, const uint8_t pub[SM_PUB], uint8_t out[32]);
void sm_sha(const sm_part *parts, int n, uint8_t out[32]);
/// As the app hashes: every part with its length in front.
void sm_hash(const sm_part *parts, int n, uint8_t out[32]);
void sm_hmac(const uint8_t *key, size_t kn, const sm_part *parts, int n, uint8_t out[32]);
void sm_derive(const uint8_t secret[32], const uint8_t salt[32], const char *what, uint8_t out[32]);
bool sm_close(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t an, const uint8_t *in, size_t n, uint8_t *out);
bool sm_open(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t an, const uint8_t *in, size_t n, uint8_t *out);
bool sm_same(const void *a, const void *b, size_t n);
typedef struct sm_sum sm_sum;                 // a running SHA-256
sm_sum *sm_sum_new(void);
void sm_sum_add(sm_sum *s, const void *d, size_t n);
void sm_sum_end(sm_sum *s, uint8_t out[32]);  // also lets go of it. out may be NULL

// MARK: What the board lends
enum { SM_WIFI = 1, SM_BLUE = 2, SM_AIR = 4, SM_MAIL = 8, SM_SHELF = 16, SM_WEB = 32, SM_GUEST_MAIL = 64, SM_MEMBER_SHELF = 128, SM_OWN_BUILDS = 256, SM_OPEN = 512 };
typedef struct {
    char name[33], owner[33], ssid[33], pass[64], land[3];
    uint8_t channel, places, mail_part;       // devices at once; percent of the storage for letters
    uint32_t flags, turn;
    uint8_t fleet[32];                        // shared by the stations of one owner; zeros when there is none
} sm_config;
typedef struct { uint8_t id[6]; int8_t rssi; uint8_t over; uint32_t seconds; } sm_client;   // over: 1 Wi-Fi, 2 Bluetooth
typedef struct { bool known; float volts; int percent; bool usb; } sm_power;
typedef struct { char running[32]; uint32_t build; bool trial; char other[32]; bool can_return; } sm_slots;
typedef struct sm_board {
    void *ctx;
    const char *chip, *model, *version; uint32_t build, radios;
    const char *folder;                       // where files rest
    const uint8_t *release;                   // the key that signs firmware, or NULL
    int letters, files;                       // how many the memory has room to list
    uint64_t (*now)(void *);                  // milliseconds since it started
    size_t (*load)(void *, const char *name, void *out, size_t cap);
    bool (*save)(void *, const char *name, const void *data, size_t n);
    void (*erase)(void *);
    void (*space)(void *, uint64_t *total, uint64_t *free);
    void (*heap)(void *, uint32_t *free, uint32_t *least);
    int (*clients)(void *, sm_client *out, int cap);
    void (*power)(void *, sm_power *);
    bool (*warmth)(void *, float *);
    const char *(*woke)(void *);              // why it started
    void (*apply)(void *, const sm_config *); // the settings have changed
    bool (*radio)(void *, const uint8_t *data, size_t n);
    bool (*fw_begin)(void *, uint32_t size);
    bool (*fw_write)(void *, uint32_t at, const uint8_t *data, size_t n);
    bool (*fw_end)(void *, bool good);        // makes it the next to start when good
    void (*slots)(void *, sm_slots *);
    bool (*go_back)(void *);
    void (*restart)(void *);
    void (*blink)(void *);
} sm_board;

// MARK: The station
enum { SM_OK, SM_BAD, SM_DENIED, SM_MISSING, SM_FULL, SM_UNABLE, SM_BROKEN, SM_BUSY, SM_UNSIGNED, SM_HAVE };
enum { SM_NOBODY, SM_MEMBER, SM_OWNER };
typedef struct { uint8_t pub[SM_PUB], id[8], role; char name[33]; uint32_t since; } sm_person;
typedef struct { uint8_t pub[SM_PUB], id[8]; char name[33], note[65]; uint32_t at; } sm_asking;
typedef struct { uint8_t id[8], key[8], to[16], lock[32], sort; bool room; uint32_t bytes, life, came, before; uint8_t by[4]; } sm_letter;   // before: seconds it lay in other stations
typedef struct { uint8_t id[8], sha[32], by[8]; char name[49], title[97], kind[17]; uint32_t size, flags, added; } sm_file;
enum { SM_PUBLIC = 1, SM_SHARED = 2 };        // guests may read it; other stations of the owner get it
typedef struct { uint8_t id[8]; uint32_t size, flags; } sm_entry;
typedef struct { uint8_t id[8]; char name[33]; int8_t rssi; uint64_t heard; uint32_t letters, turn, start; uint8_t digest[8]; struct { uint8_t id[8]; int8_t rssi; } near[8]; int nears; } sm_peer;
typedef struct { void *file; char path[96]; uint8_t what, key[8]; uint32_t total, got; sm_sum *sum; sm_letter letter; sm_file meta; uint64_t moved; } sm_upload;

typedef struct {
    uint8_t state, role; bool proved;
    uint8_t out[32], in[32], mark[32], pub[SM_PUB], id[8];
    uint64_t sent, got;
    sm_upload up;
} sm_session;

typedef struct sm_station {
    sm_board b; sm_key key; uint8_t id[8]; sm_config c;
    sm_person people[SM_MEMBERS]; int folk;
    sm_asking asking[SM_ASKING]; int asks;
    char code[11]; bool code_used; int wrong; uint64_t locked, open_until;
    sm_letter *mail; int letters; uint32_t mail_bytes;
    struct { uint8_t id[8], key[16]; } gone[96]; int gones, gone_at;
    sm_entry *shelf; int files; uint32_t shelf_bytes;
    uint32_t ticks; uint64_t ticked; int64_t wall; uint64_t wall_at; uint32_t saved_ticks;
    uint64_t bytes_in, bytes_out; uint32_t delivered, relayed;
    // firmware on its way
    const sm_session *fw_by; uint32_t fw_size, fw_got; uint8_t fw_sha[32]; sm_sum *fw_sum; uint64_t fw_moved;
    // other stations
    uint32_t start; uint64_t count; uint32_t turn; uint8_t mine[32];
    sm_peer peers[SM_PEERS]; int nears; uint64_t hi_at, have_at; int have_page;
    struct { bool on; uint8_t what, from[8]; int fails; uint64_t asked; sm_upload up; uint8_t held, wanted, window[8 * 144]; } pull;
    struct { uint8_t what, key[8]; uint32_t at; uint8_t parts; } serve[4];   // parts: one bit for each piece that is wanted
    uint8_t failed[8]; uint64_t failed_at;
    uint64_t restart_at;
} sm_station;

bool sm_start(sm_station *s, const sm_board *b);
void sm_stop(sm_station *s);
/// Once in about 100 ms.
void sm_tick(sm_station *s);
/// The button was held: for two minutes the station can be claimed without its code.
void sm_open_claim(sm_station *s);
void sm_session_start(sm_session *c);
void sm_session_end(sm_station *s, sm_session *c);
/// Takes one frame and writes the answer. Zero means that the line should be closed.
size_t sm_take(sm_station *s, sm_session *c, const uint8_t *in, size_t n, uint8_t *out, size_t cap);
/// A packet from another station.
void sm_air(sm_station *s, const uint8_t *in, size_t n, int8_t rssi);
bool sm_claimed(const sm_station *s);

// mail.c, shelf.c
void mail_start(sm_station *s);
int mail_begin(sm_station *s, sm_upload *u, const sm_letter *l, const uint8_t by[4]);
int mail_commit(sm_station *s, sm_upload *u);
int mail_find(const sm_station *s, const uint8_t key[8]);
int mail_read(sm_station *s, const uint8_t key[8], uint32_t at, uint8_t *out, size_t *n, sm_letter *l);
void mail_drop(sm_station *s, int at);
bool mail_gone(sm_station *s, const uint8_t id[8], const uint8_t key[16]);
void mail_sweep(sm_station *s);
void mail_digest(const sm_station *s, uint8_t out[8]);
void shelf_start(sm_station *s);
int shelf_begin(sm_station *s, sm_upload *u, const sm_file *f);
int shelf_commit(sm_station *s, sm_upload *u);
int shelf_find(const sm_station *s, const uint8_t id[8]);
bool shelf_meta(sm_station *s, const uint8_t id[8], sm_file *f);
bool shelf_flags(sm_station *s, const uint8_t id[8], uint32_t flags);
int shelf_read(sm_station *s, const uint8_t id[8], uint32_t at, uint8_t *out, size_t *n);
bool shelf_drop(sm_station *s, const uint8_t id[8]);
bool upload_open(sm_station *s, sm_upload *u, uint32_t total);
int upload_add(sm_station *s, sm_upload *u, uint32_t at, const uint8_t *d, size_t n);
void upload_end(sm_upload *u);
void sm_hex(const uint8_t *d, size_t n, char *out);
void air_tick(sm_station *s);
