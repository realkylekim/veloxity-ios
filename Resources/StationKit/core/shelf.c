#include "sm.h"
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// The library: files that the station hands out. Unlike letters they are not closed, and the app says so.
#define SPARE 65536u

static void path(const sm_station *s, const uint8_t id[8], bool meta, char *out, size_t n) { char hex[17]; sm_hex(id, 8, hex); snprintf(out, n, "%s/l/%s%s", s->b.folder, hex, meta ? ".m" : ""); }
static bool write_meta(sm_station *s, const sm_file *f) {
    uint8_t b[320]; sm_w w = {b, sizeof b, 0, false};
    w_arr(&w, 10); w_num(&w, 1); w_bin(&w, f->id, 8); w_str(&w, f->name); w_str(&w, f->title); w_str(&w, f->kind); w_num(&w, f->size); w_bin(&w, f->sha, 32); w_num(&w, f->flags); w_bin(&w, f->by, 8); w_num(&w, f->added);
    char file[128]; path(s, f->id, true, file, sizeof file); FILE *out = w.bad ? NULL : fopen(file, "wb"); if (!out) return false;
    bool good = fwrite(b, 1, w.n, out) == w.n; return fclose(out) == 0 && good;
}
bool shelf_meta(sm_station *s, const uint8_t id[8], sm_file *f) {
    char file[128]; path(s, id, true, file, sizeof file); FILE *in = fopen(file, "rb"); if (!in) return false;
    uint8_t b[320]; size_t n = fread(b, 1, sizeof b, in); fclose(in); sm_r r = {b, n, 0, false};
    if (r_arr(&r) != 10 || r_num(&r) != 1) return false;
    r_fix(&r, f->id, 8); r_str(&r, f->name, sizeof f->name); r_str(&r, f->title, sizeof f->title); r_str(&r, f->kind, sizeof f->kind); f->size = r_num(&r); r_fix(&r, f->sha, 32); f->flags = r_num(&r); r_fix(&r, f->by, 8); f->added = r_num(&r);
    return !r.bad && !memcmp(f->id, id, 8);
}
void shelf_start(sm_station *s) {
    char dir[96]; snprintf(dir, sizeof dir, "%s/l", s->b.folder); mkdir(dir, 0755);
    s->shelf = calloc(s->b.files, sizeof *s->shelf); if (!s->shelf) abort();
    DIR *d = opendir(dir); struct dirent *e;
    while (d && (e = readdir(d))) {
        size_t n = strlen(e->d_name); if (n != 18 || strcmp(e->d_name + 16, ".m")) continue;
        uint8_t id[8]; bool good = true; for (int i = 0; i < 8; i++) { unsigned v; if (sscanf(e->d_name + 2 * i, "%2x", &v) != 1) good = false; else id[i] = v; }
        sm_file f; char file[128]; struct stat st; if (!good) continue; path(s, id, false, file, sizeof file);
        if (shelf_meta(s, id, &f) && stat(file, &st) == 0 && (uint32_t)st.st_size == f.size && s->files < s->b.files) { sm_entry *n = &s->shelf[s->files++]; memcpy(n->id, id, 8); n->size = f.size; n->flags = f.flags; s->shelf_bytes += f.size; }
    }
    if (d) closedir(d);
}
int shelf_find(const sm_station *s, const uint8_t id[8]) { for (int i = 0; i < s->files; i++) if (!memcmp(s->shelf[i].id, id, 8)) return i; return -1; }
int shelf_begin(sm_station *s, sm_upload *u, const sm_file *f) {
    if (!(s->c.flags & SM_SHELF)) return SM_UNABLE;
    if (!f->size || !f->name[0] || strchr(f->name, '/') || memcmp(f->id, f->sha, 8)) return SM_BAD;
    if (shelf_find(s, f->id) >= 0) return SM_HAVE;
    uint64_t total, free; s->b.space(s->b.ctx, &total, &free);
    // Room that belongs to the letters is not taken by files.
    uint64_t mail = total * s->c.mail_part / 100, kept = mail > s->mail_bytes ? mail - s->mail_bytes : 0;
    if (s->files >= s->b.files || (uint64_t)f->size + kept + SPARE > free) return SM_FULL;
    upload_end(u); if (!upload_open(s, u, f->size)) return SM_FULL; u->what = 1; memcpy(u->key, f->id, 8); u->meta = *f; return SM_OK;
}
int shelf_commit(sm_station *s, sm_upload *u) {
    if (!u->file || u->got != u->total) return SM_BAD;
    uint8_t sum[32]; sm_sum_end(u->sum, sum); u->sum = NULL; bool wrote = fclose(u->file) == 0; u->file = NULL;
    char file[128]; path(s, u->meta.id, false, file, sizeof file); int result = !wrote ? SM_FULL : memcmp(sum, u->meta.sha, 32) ? SM_BROKEN : SM_OK;
    if (result == SM_OK && (s->files >= s->b.files || shelf_find(s, u->meta.id) >= 0)) result = SM_HAVE;
    if (result == SM_OK && rename(u->path, file) != 0) result = SM_FULL;
    if (result == SM_OK && !write_meta(s, &u->meta)) { unlink(file); result = SM_FULL; }
    if (result == SM_OK) { sm_entry *n = &s->shelf[s->files++]; memcpy(n->id, u->meta.id, 8); n->size = u->meta.size; n->flags = u->meta.flags; s->shelf_bytes += n->size; } else unlink(u->path);
    upload_end(u); return result;
}
int shelf_read(sm_station *s, const uint8_t id[8], uint32_t at, uint8_t *out, size_t *n) {
    int i = shelf_find(s, id); if (i < 0) return SM_MISSING; uint32_t size = s->shelf[i].size; if (at > size) return SM_BAD;
    char file[128]; path(s, id, false, file, sizeof file); FILE *f = fopen(file, "rb"); if (!f) return SM_MISSING;
    size_t want = size - at < *n ? size - at : *n; fseek(f, (long)at, SEEK_SET); *n = fread(out, 1, want, f); fclose(f); return *n == want ? SM_OK : SM_BROKEN;
}
bool shelf_flags(sm_station *s, const uint8_t id[8], uint32_t flags) {
    int i = shelf_find(s, id); sm_file f; if (i < 0 || !shelf_meta(s, id, &f)) return false;
    f.flags = flags & (SM_PUBLIC | SM_SHARED); if (!write_meta(s, &f)) return false; s->shelf[i].flags = f.flags; return true;
}
bool shelf_drop(sm_station *s, const uint8_t id[8]) {
    int i = shelf_find(s, id); if (i < 0) return false; char file[128];
    path(s, id, true, file, sizeof file); unlink(file); path(s, id, false, file, sizeof file); unlink(file);
    s->shelf_bytes -= s->shelf[i].size; s->shelf[i] = s->shelf[--s->files]; return true;
}
