#include "sm.h"
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// Closed letters. Every file begins with what is written on the outside; the letter itself is never opened here,
// because nothing in this station could open it.
#define HEAD 160

void sm_hex(const uint8_t *d, size_t n, char *out) { static const char h[] = "0123456789abcdef"; for (size_t i = 0; i < n; i++) { out[2 * i] = h[d[i] >> 4]; out[2 * i + 1] = h[d[i] & 15]; } out[2 * n] = 0; }
static bool unhex(const char *s, uint8_t *out, size_t n) { for (size_t i = 0; i < n; i++) { unsigned v; if (sscanf(s + 2 * i, "%2x", &v) != 1) return false; out[i] = v; } return strlen(s) == 2 * n; }

// MARK: Files on their way in
bool upload_open(sm_station *s, sm_upload *u, uint32_t total) {
    uint8_t name[6]; char hex[13]; sm_random(name, 6); sm_hex(name, 6, hex);
    snprintf(u->path, sizeof u->path, "%s/t/%s", s->b.folder, hex);
    u->file = fopen(u->path, "wb"); u->total = total; u->got = 0; u->sum = sm_sum_new(); u->moved = s->b.now(s->b.ctx);
    if (!u->file || !u->sum) { upload_end(u); return false; } return true;
}
int upload_add(sm_station *s, sm_upload *u, uint32_t at, const uint8_t *d, size_t n) {
    if (!u->file) return SM_MISSING;
    if (at != u->got || n == 0 || n > u->total - u->got) return SM_BAD;
    if (fwrite(d, 1, n, u->file) != n) { upload_end(u); return SM_FULL; }
    sm_sum_add(u->sum, d, n); u->got += n; u->moved = s->b.now(s->b.ctx); return SM_OK;
}
/// Forgets what is not finished.
void upload_end(sm_upload *u) {
    if (u->file) { fclose(u->file); unlink(u->path); }
    if (u->sum) sm_sum_end(u->sum, NULL);
    memset(u, 0, sizeof *u);
}

// MARK: Letters
static void path(const sm_station *s, const uint8_t key[8], char *out, size_t n) { char hex[17]; sm_hex(key, 8, hex); snprintf(out, n, "%s/m/%s", s->b.folder, hex); }
static bool put_head(FILE *f, const sm_letter *l) {
    uint8_t b[HEAD] = {0}; sm_w w = {b, HEAD, 0, false};
    w_arr(&w, 12); w_num(&w, 1); w_bin(&w, l->id, 8); w_bin(&w, l->key, 8); w_bin(&w, l->to, 16); w_bool(&w, l->room); w_bin(&w, l->lock, 32);
    w_num(&w, l->sort); w_num(&w, l->bytes); w_num(&w, l->life); w_num(&w, l->came); w_num(&w, l->before); w_bin(&w, l->by, 4);
    return !w.bad && fwrite(b, 1, HEAD, f) == HEAD;
}
static bool get_head(FILE *f, sm_letter *l) {
    uint8_t b[HEAD]; if (fread(b, 1, HEAD, f) != HEAD) return false;
    sm_r r = {b, HEAD, 0, false}; if (r_arr(&r) != 12 || r_num(&r) != 1) return false;
    r_fix(&r, l->id, 8); r_fix(&r, l->key, 8); r_fix(&r, l->to, 16); l->room = r_bool(&r); r_fix(&r, l->lock, 32);
    l->sort = r_num(&r); l->bytes = r_num(&r); l->life = r_num(&r); l->came = r_num(&r); l->before = r_num(&r); r_fix(&r, l->by, 4); return !r.bad;
}
void mail_start(sm_station *s) {
    char dir[96]; snprintf(dir, sizeof dir, "%s/m", s->b.folder); mkdir(dir, 0755);
    char temp[96]; snprintf(temp, sizeof temp, "%s/t", s->b.folder); mkdir(temp, 0755);
    DIR *d = opendir(temp); struct dirent *e; char file[400];
    while (d && (e = readdir(d))) if (e->d_name[0] != '.') { snprintf(file, sizeof file, "%s/%s", temp, e->d_name); unlink(file); }
    if (d) closedir(d);
    s->mail = calloc(s->b.letters, sizeof *s->mail); if (!s->mail) abort();
    d = opendir(dir);
    while (d && (e = readdir(d))) {
        if (e->d_name[0] == '.') continue;
        snprintf(file, sizeof file, "%s/%s", dir, e->d_name); sm_letter l = {0}; FILE *f = fopen(file, "rb"); struct stat st;
        bool good = f && get_head(f, &l) && stat(file, &st) == 0 && (uint32_t)st.st_size == l.bytes + HEAD && s->letters < s->b.letters; if (f) fclose(f);
        // A clock that lost its place makes nothing older than it is.
        if (good) { if (l.came > s->ticks) l.came = s->ticks; s->mail[s->letters++] = l; s->mail_bytes += l.bytes; } else unlink(file);
    }
    if (d) closedir(d);
}
int mail_find(const sm_station *s, const uint8_t key[8]) { for (int i = 0; i < s->letters; i++) if (!memcmp(s->mail[i].key, key, 8)) return i; return -1; }
static uint32_t left(const sm_station *s, const sm_letter *l) { uint32_t old = s->ticks - l->came; return old >= l->life ? 0 : l->life - old; }
/// What matters less: the lower class, then the one with less time.
static bool less(const sm_station *s, const sm_letter *a, const sm_letter *b) { return a->sort != b->sort ? a->sort < b->sort : left(s, a) < left(s, b); }
void mail_drop(sm_station *s, int at) {
    char file[128]; path(s, s->mail[at].key, file, sizeof file); unlink(file);
    s->mail_bytes -= s->mail[at].bytes; s->mail[at] = s->mail[--s->letters];
}
static uint64_t limit(sm_station *s) { uint64_t total, free; s->b.space(s->b.ctx, &total, &free); return total * s->c.mail_part / 100; }

int mail_begin(sm_station *s, sm_upload *u, const sm_letter *l, const uint8_t by[4]) {
    if (!(s->c.flags & SM_MAIL)) return SM_UNABLE;
    if (l->sort > 2 || l->bytes < 64 || l->bytes > SM_LETTER || l->life == 0 || l->life > SM_WEEK) return SM_BAD;
    if (mail_find(s, l->key) >= 0) return SM_HAVE;
    for (int i = 0; i < s->gones; i++) if (!memcmp(s->gone[i].id, l->id, 8)) {
        uint8_t h[32]; sm_hash((sm_part[]){{s->gone[i].key, 16}}, 1, h); if (!memcmp(h, l->lock, 32)) return SM_HAVE;   // it has arrived already
    }
    uint64_t most = limit(s), same = 0, loud = 0;
    for (int i = 0; i < s->letters; i++) { if (!memcmp(s->mail[i].by, by, 4)) same += s->mail[i].bytes; if (s->mail[i].room) loud += s->mail[i].bytes; }
    // Nobody fills the station alone, and the words for everyone stay a small part.
    if (l->bytes > most / 4 || same + l->bytes > most / 2 || (l->room && loud + l->bytes > most / 8)) return SM_FULL;
    sm_letter mine = *l; memcpy(mine.by, by, 4); mine.came = s->ticks;
    while (s->letters && (s->mail_bytes + l->bytes > most || s->letters >= s->b.letters)) {
        int worst = 0; for (int i = 1; i < s->letters; i++) if (less(s, &s->mail[i], &s->mail[worst])) worst = i;
        if (!less(s, &s->mail[worst], &mine)) return SM_FULL; mail_drop(s, worst);
    }
    upload_end(u); if (!upload_open(s, u, l->bytes)) return SM_FULL;
    u->what = 0; memcpy(u->key, l->key, 8); u->letter = mine;
    if (!put_head(u->file, &mine)) { upload_end(u); return SM_FULL; } return SM_OK;
}

// The first block of a bundle (RFC 9171) says who it is from and for. The station reads that much, so that nobody can
// put something else down under the number of a letter.
static bool place(sm_r *r, char *node, char *service) {
    node[0] = service[0] = 0; if (r_arr(r) != 2 || r_num(r) != 1) return false;
    if (!r->bad && r->at < r->n && r->p[r->at] >> 5 == 0) { r_num(r); return !r->bad; }
    char text[160]; if (!r_str(r, text, sizeof text) || strncmp(text, "//", 2)) return false;
    char *cut = strchr(text + 2, '/'); if (!cut || cut - text - 2 > 64 || strlen(cut + 1) > 64) return false;
    *cut = 0; strcpy(node, text + 2); strcpy(service, cut + 1); return true;
}
static bool genuine(const sm_letter *l, const uint8_t *b, size_t n) {
    sm_r r = {b, n, 1, false}; char to[65], kind[65], from[65], name[65];
    if (n < 8 || b[0] != 0x9f || r_arr(&r) < 8 || r_num(&r) != 7) return false;
    r_num(&r); r_num(&r); if (!place(&r, to, kind) || !place(&r, from, name)) return false;
    uint8_t h[32], end[16]; sm_hash((sm_part[]){{"starmesh bundle", 15}, {from, strlen(from)}, {name, strlen(name)}}, 3, h); if (memcmp(h, l->id, 8)) return false;
    if (l->room) return !strcmp(to, "~starmesh");
    return strlen(to) == 32 && unhex(to, end, 16) && !memcmp(end, l->to, 16);
}
int mail_commit(sm_station *s, sm_upload *u) {
    if (!u->file || u->got != u->total) return SM_BAD;
    fclose(u->file); u->file = NULL; char file[128]; path(s, u->letter.key, file, sizeof file);
    uint8_t first[400]; FILE *f = fopen(u->path, "rb"); size_t n = 0; if (f) { fseek(f, HEAD, SEEK_SET); n = fread(first, 1, sizeof first, f); fclose(f); }
    int result = genuine(&u->letter, first, n) ? SM_OK : SM_BROKEN;
    if (result == SM_OK && (s->letters >= s->b.letters || mail_find(s, u->letter.key) >= 0)) result = SM_HAVE;
    if (result == SM_OK && rename(u->path, file) != 0) result = SM_FULL;
    if (result == SM_OK) { s->mail[s->letters++] = u->letter; s->mail_bytes += u->letter.bytes; } else unlink(u->path);
    upload_end(u); return result;
}
int mail_read(sm_station *s, const uint8_t key[8], uint32_t at, uint8_t *out, size_t *n, sm_letter *l) {
    int i = mail_find(s, key); if (i < 0 || !left(s, &s->mail[i])) return SM_MISSING;
    *l = s->mail[i]; if (at > l->bytes) return SM_BAD;
    char file[128]; path(s, key, file, sizeof file); FILE *f = fopen(file, "rb"); if (!f) return SM_MISSING;
    size_t want = l->bytes - at < *n ? l->bytes - at : *n; fseek(f, HEAD + (long)at, SEEK_SET); *n = fread(out, 1, want, f); fclose(f); return *n == want ? SM_OK : SM_BROKEN;
}
/// The key that opens the lock proves that the letter was read. Every copy can go.
bool mail_gone(sm_station *s, const uint8_t id[8], const uint8_t key[16]) {
    uint8_t h[32]; sm_hash((sm_part[]){{key, 16}}, 1, h); bool had = false;
    for (int i = s->letters - 1; i >= 0; i--) if (!memcmp(s->mail[i].id, id, 8)) { if (memcmp(s->mail[i].lock, h, 32)) return false; if (!s->mail[i].room) had = true; mail_drop(s, i); }
    for (int i = 0; i < s->gones; i++) if (!memcmp(s->gone[i].id, id, 8)) { if (!had) return false; memcpy(s->gone[i].key, key, 16); return true; }
    memcpy(s->gone[s->gone_at].id, id, 8); memcpy(s->gone[s->gone_at].key, key, 16);
    s->gone_at = (s->gone_at + 1) % 96; if (s->gones < 96) s->gones++; if (had) s->delivered++; return true;
}
void mail_sweep(sm_station *s) {
    for (int i = s->letters - 1; i >= 0; i--) if (!left(s, &s->mail[i])) mail_drop(s, i);
    uint64_t most = limit(s); while (s->letters && s->mail_bytes > most) { int worst = 0; for (int i = 1; i < s->letters; i++) if (less(s, &s->mail[i], &s->mail[worst])) worst = i; mail_drop(s, worst); }
}
/// The same for two stations that hold the same, in whatever order it came.
void mail_digest(const sm_station *s, uint8_t out[8]) {
    memset(out, 0, 8); for (int i = 0; i < s->letters; i++) for (int j = 0; j < 8; j++) out[j] ^= s->mail[i].key[j];
    for (int i = 0; i < s->files; i++) if (s->shelf[i].flags & SM_SHARED) for (int j = 0; j < 8; j++) out[j] ^= s->shelf[i].id[(j + 3) % 8];
}
