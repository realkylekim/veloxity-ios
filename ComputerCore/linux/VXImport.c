// Unpacks a .tar.gz into the two halves of an iSH disk: the files, and a database with owners, modes and links.
// The layout follows tools/fakefs.c of iSH (GPL-3.0).
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#include <sqlite3.h>
#define ISH_INTERNAL
#include "fs/fake-db.h"
#include "fs/fix_path.h"
#include "VXLinux.h"

static const char *schema =
    "create table meta (id integer unique default 0, db_inode integer);"
    "insert into meta (db_inode) values (0);"
    "create table stats (inode integer primary key, stat blob);"
    "create table paths (path blob primary key, inode integer references stats(inode));"
    "create index inode_to_path on paths (inode, path);"
    "pragma user_version=3;";

struct disk { sqlite3 *db; sqlite3_stmt *stat, *path, *link; int root; };

static int disk_open(struct disk *disk, const char *folder) {
    char path[PATH_MAX];
    *disk = (struct disk) {.root = -1};
    if (mkdir(folder, 0755) != 0 && errno != EEXIST) return -1;
    snprintf(path, sizeof(path), "%s/data", folder);
    if (mkdir(path, 0755) != 0) return -1;
    if ((disk->root = open(path, O_RDONLY)) < 0) return -1;
    snprintf(path, sizeof(path), "%s/meta.db", folder);
    if (sqlite3_open_v2(path, &disk->db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) != SQLITE_OK) return -1;
    if (sqlite3_exec(disk->db, "pragma journal_mode=wal; begin", NULL, NULL, NULL) != SQLITE_OK || sqlite3_exec(disk->db, schema, NULL, NULL, NULL) != SQLITE_OK) return -1;
    if (sqlite3_prepare_v2(disk->db, "insert into stats (stat) values (?)", -1, &disk->stat, NULL) != SQLITE_OK) return -1;
    if (sqlite3_prepare_v2(disk->db, "insert or replace into paths values (?, ?)", -1, &disk->path, NULL) != SQLITE_OK) return -1;
    return sqlite3_prepare_v2(disk->db, "insert or replace into paths values (?, (select inode from paths where path = ? limit 1))", -1, &disk->link, NULL) == SQLITE_OK ? 0 : -1;
}
static int step(sqlite3_stmt *statement) { int done = sqlite3_step(statement); sqlite3_reset(statement); return done == SQLITE_DONE ? 0 : -1; }
static int disk_note(struct disk *disk, const char *path, uint32_t mode, uint32_t uid, uint32_t gid, uint32_t device) {
    struct ish_stat stat = {.mode = mode, .uid = uid, .gid = gid, .rdev = device};
    sqlite3_bind_blob(disk->stat, 1, &stat, sizeof(stat), SQLITE_TRANSIENT);
    if (step(disk->stat) != 0) return -1;
    sqlite3_bind_blob(disk->path, 1, path, (int) strlen(path), SQLITE_TRANSIENT);
    sqlite3_bind_int64(disk->path, 2, sqlite3_last_insert_rowid(disk->db));
    return step(disk->path);
}
static int disk_close(struct disk *disk, int good) {
    sqlite3_finalize(disk->stat); sqlite3_finalize(disk->path); sqlite3_finalize(disk->link);
    if (disk->db != NULL && good && sqlite3_exec(disk->db, "commit; pragma wal_checkpoint(truncate)", NULL, NULL, NULL) != SQLITE_OK) good = 0;
    sqlite3_close(disk->db);
    if (disk->root >= 0) close(disk->root);
    return good ? 0 : -1;
}
/* An empty disk, for the place where the others are mounted. */
int vx_blank(const char *folder) {
    char path[PATH_MAX];
    struct stat there;
    snprintf(path, sizeof(path), "%s/meta.db", folder);
    if (stat(path, &there) == 0) return 0;
    struct disk disk;
    int good = disk_open(&disk, folder) == 0 && disk_note(&disk, "", S_IFDIR | 0755, 0, 0, 0) == 0;
    return disk_close(&disk, good) == 0 ? 0 : -5;
}

struct header { char name[100], mode[8], uid[8], gid[8], size[12], time[12], sum[8], type, link[100], magic[6], version[2], user[32], group[32], major[8], minor[8], prefix[155], rest[12]; };

static uint64_t number(const char *text, size_t size) {
    uint64_t value = 0;
    if ((unsigned char) text[0] & 0x80) { for (size_t i = 1; i < size; i++) value = value << 8 | (unsigned char) text[i]; return value; }
    for (size_t i = 0; i < size && text[i]; i++) if (text[i] >= '0' && text[i] <= '7') value = value * 8 + (uint64_t) (text[i] - '0');
    return value;
}
/* "/a/b" for any way of writing it. No way up is accepted. */
static int tidy(const char *path, char *out, size_t room) {
    size_t used = 0;
    while (*path) {
        while (*path == '/') path++;
        size_t n = strcspn(path, "/");
        if (n == 0) break;
        if (n == 2 && path[0] == '.' && path[1] == '.') return -1;
        if (!(n == 1 && path[0] == '.')) {
            if (used + n + 2 > room) return -1;
            out[used++] = '/'; memcpy(out + used, path, n); used += n;
        }
        path += n;
    }
    out[used] = '\0';
    return 0;
}
static int take(gzFile file, void *into, size_t size) { return gzread(file, into, (unsigned) size) == (int) size ? 0 : -1; }
static int skip(gzFile file, uint64_t size) { char junk[4096]; while (size > 0) { size_t n = size < sizeof(junk) ? size : sizeof(junk); if (take(file, junk, n) != 0) return -1; size -= n; } return 0; }
static void pax(char *text, size_t size, char *path, char *link, size_t room) {
    size_t at = 0;
    while (at < size) {
        char *end; unsigned long length = strtoul(text + at, &end, 10);
        if (length == 0 || at + length > size || *end != ' ') return;
        char *key = end + 1, *stop = text + at + length - 1, *equals = memchr(key, '=', (size_t) (stop - key));
        if (equals != NULL) {
            size_t n = (size_t) (stop - equals - 1);
            char *into = strncmp(key, "path=", 5) == 0 ? path : strncmp(key, "linkpath=", 9) == 0 ? link : NULL;
            if (into != NULL && n < room) { memcpy(into, equals + 1, n); into[n] = '\0'; }
        }
        at += length;
    }
}
int VXLinuxImport(const char *archive, const char *folder, int (*progress)(void *, double), void *context, char *why, size_t room) {
#define FAIL(...) do { snprintf(why, room, __VA_ARGS__); goto out; } while (0)
    struct disk disk = {.root = -1};
    struct stat whole;
    int good = 0, top = 0;
    char long_path[PATH_MAX] = "", long_link[PATH_MAX] = "";
    static const size_t piece = 1 << 16;
    char *buffer = malloc(piece);
    gzFile file = gzopen(archive, "rb");
    if (file == NULL || buffer == NULL || stat(archive, &whole) != 0) FAIL("The image could not be opened.");
    if (disk_open(&disk, folder) != 0) FAIL("The disk could not be made: %s", strerror(errno));
    for (;;) {
        struct header head;
        int got = gzread(file, &head, sizeof(head));
        if (got != (int) sizeof(head)) FAIL("The image ends too early.");
        if (head.name[0] == '\0') break;
        unsigned sum = 0;
        for (size_t i = 0; i < sizeof(head); i++) sum += i >= 148 && i < 156 ? ' ' : ((unsigned char *) &head)[i];
        if (sum != number(head.sum, 8)) FAIL("The image is damaged.");
        uint64_t size = number(head.size, 12), pad = (512 - size % 512) % 512;
        if (head.type == 'x' || head.type == 'g' || head.type == 'L' || head.type == 'K') {
            if (size >= piece) FAIL("The image has an entry that is too long.");
            if (take(file, buffer, size) != 0 || skip(file, pad) != 0) FAIL("The image ends too early.");
            buffer[size] = '\0';
            if (head.type == 'x') pax(buffer, size, long_path, long_link, PATH_MAX);
            else if (head.type != 'g') strlcpy(head.type == 'L' ? long_path : long_link, buffer, PATH_MAX);
            continue;
        }
        char raw[PATH_MAX], link[PATH_MAX], path[PATH_MAX];
        if (long_path[0]) strlcpy(raw, long_path, sizeof(raw));
        else if (memcmp(head.magic, "ustar", 5) == 0 && head.prefix[0]) snprintf(raw, sizeof(raw), "%.155s/%.100s", head.prefix, head.name);
        else snprintf(raw, sizeof(raw), "%.100s", head.name);
        if (long_link[0]) strlcpy(link, long_link, sizeof(link)); else snprintf(link, sizeof(link), "%.100s", head.link);
        long_path[0] = long_link[0] = '\0';
        if (progress != NULL && !progress(context, whole.st_size > 0 ? (double) gzoffset(file) / (double) whole.st_size : 0)) FAIL("Stopped.");
        if (tidy(raw, path, sizeof(path)) != 0) { if (skip(file, size + pad) != 0) FAIL("The image ends too early."); continue; }
        // The folders on the way there.
        for (char *slash = path; (slash = strchr(slash + 1, '/')) != NULL;) {
            *slash = '\0';
            int made = mkdirat(disk.root, fix_path(path), 0755);
            *slash = '/';
            if (made != 0 && errno != EEXIST) FAIL("%s: %s", path, strerror(errno));
        }
        uint32_t mode = (uint32_t) number(head.mode, 8) & 07777, device = 0;
        if (head.type == '1') {
            char target[PATH_MAX];
            if (tidy(link, target, sizeof(target)) != 0) continue;
            if (linkat(disk.root, fix_path(target), disk.root, fix_path(path), 0) != 0) FAIL("%s: %s", path, strerror(errno));
            sqlite3_bind_blob(disk.link, 1, path, (int) strlen(path), SQLITE_TRANSIENT);
            sqlite3_bind_blob(disk.link, 2, target, (int) strlen(target), SQLITE_TRANSIENT);
            if (step(disk.link) != 0) FAIL("The database of the disk could not be written.");
            continue;
        }
        if (head.type == '5') {
            if (path[0] && mkdirat(disk.root, fix_path(path), 0755) != 0 && errno != EEXIST) FAIL("%s: %s", path, strerror(errno));
            mode |= S_IFDIR;
            if (!path[0]) top = 1;
        } else {
            int into = openat(disk.root, fix_path(path), O_WRONLY | O_CREAT | O_TRUNC, 0644);
            if (into < 0) FAIL("%s: %s", path, strerror(errno));
            int wrote = 0;
            if (head.type == '2') { mode |= S_IFLNK; wrote = write(into, link, strlen(link)) < 0; }
            else if (head.type == '3' || head.type == '4') { mode |= head.type == '3' ? S_IFCHR : S_IFBLK; device = (uint32_t) (number(head.major, 8) << 8 | number(head.minor, 8)); }
            else if (head.type == '6') mode |= S_IFIFO;
            else {
                mode |= S_IFREG;
                for (uint64_t left = size; left > 0 && !wrote;) {
                    size_t n = left < piece ? left : piece;
                    if (take(file, buffer, n) != 0) { close(into); FAIL("The image ends too early."); }
                    wrote = write(into, buffer, n) != (ssize_t) n;
                    left -= n;
                }
                size = 0;
            }
            struct timespec times[2] = {{.tv_nsec = UTIME_OMIT}, {.tv_sec = (time_t) number(head.time, 12)}};
            futimens(into, times);
            close(into);
            if (wrote) FAIL("%s: %s", path, strerror(errno));
            if (head.type == '6') { unlinkat(disk.root, fix_path(path), 0); }
        }
        if (disk_note(&disk, path, mode, (uint32_t) number(head.uid, 8), (uint32_t) number(head.gid, 8), device) != 0) FAIL("The database of the disk could not be written.");
        if (skip(file, size + pad) != 0) FAIL("The image ends too early.");
    }
    if (!top && disk_note(&disk, "", S_IFDIR | 0755, 0, 0, 0) != 0) FAIL("The database of the disk could not be written.");
    good = 1;
out:
    free(buffer);
    if (file != NULL) gzclose(file);
    if (disk_close(&disk, good) != 0 && good) { good = 0; snprintf(why, room, "The disk could not be finished."); }
    return good ? 0 : -5;
}

static int give(gzFile file, const void *bytes, size_t size) { return size == 0 || gzwrite(file, bytes, (unsigned) size) == (int) size ? 0 : -1; }
static int fill(gzFile file, uint64_t size) { static const char none[512]; return give(file, none, (size_t) ((512 - size % 512) % 512)); }
static int put_head(gzFile file, const char *name, const char *link, char type, uint32_t mode, uint32_t uid, uint32_t gid, uint64_t size, int64_t time, uint32_t device) {
    struct header head = {.type = type, .magic = "ustar", .version = {'0', '0'}};
    strncpy(head.name, name, sizeof(head.name)); strncpy(head.link, link, sizeof(head.link));
    snprintf(head.mode, 8, "%07o", mode & 07777); snprintf(head.uid, 8, "%07o", uid & 07777777); snprintf(head.gid, 8, "%07o", gid & 07777777);
    // More than eight octal digits hold only fits in the binary form.
    if (size >> 33) { head.size[0] = (char) 0x80; for (int i = 0; i < 8; i++) head.size[11 - i] = (char) (size >> (8 * i)); } else { char t[16]; snprintf(t, sizeof(t), "%011llo", (unsigned long long) size); memcpy(head.size, t, 12); }
    { char t[32]; snprintf(t, sizeof(t), "%011llo", (unsigned long long) (time < 0 ? 0 : time) & 077777777777ull); memcpy(head.time, t, 12); }
    snprintf(head.major, 8, "%07o", device >> 8 & 07777777); snprintf(head.minor, 8, "%07o", device & 0xff);
    memset(head.sum, ' ', 8);
    unsigned sum = 0;
    for (size_t i = 0; i < sizeof(head); i++) sum += ((unsigned char *) &head)[i];
    snprintf(head.sum, 7, "%06o", sum);
    return give(file, &head, sizeof(head));
}
/* A name of any length and any letters goes into a record of its own before the entry. */
static size_t record(char *out, size_t room, const char *key, const char *value) {
    size_t body = strlen(key) + strlen(value) + 3, length = body, before = 0;
    char digits[24];
    while (length != before) { before = length; length = body + (size_t) snprintf(digits, sizeof(digits), "%zu", length); }
    return (size_t) snprintf(out, room, "%zu %s=%s\n", length, key, value);
}
static int put(gzFile file, const char *path, const char *link, char type, const struct ish_stat *stat, uint64_t size, int64_t time) {
    char name[PATH_MAX + 2];
    snprintf(name, sizeof(name), ".%s%s", path, type == '5' ? "/" : "");
    if (strlen(name) > 100 || strlen(link) > 100) {
        char extra[2 * PATH_MAX + 64]; size_t used = 0;
        if (strlen(name) > 100) used += record(extra, sizeof(extra), "path", name);
        if (strlen(link) > 100) used += record(extra + used, sizeof(extra) - used, "linkpath", link);
        if (put_head(file, "./PaxHeader", "", 'x', 0644, 0, 0, used, 0, 0) != 0 || give(file, extra, used) != 0 || fill(file, used) != 0) return -1;
    }
    return put_head(file, name, link, type, stat->mode, stat->uid, stat->gid, size, time, stat->rdev);
}
/* The other way: a disk as a .tar.gz that VXLinuxImport and every other Linux can read. */
int VXLinuxExport(const char *folder, const char *archive, int (*progress)(void *, double), void *context, char *why, size_t room) {
    char path[PATH_MAX], first[PATH_MAX] = "", *buffer = NULL;
    sqlite3 *db = NULL; sqlite3_stmt *rows = NULL;
    int root = -1, good = 0, next;
    long long done = 0, all = 1, last = -1;
    static const size_t piece = 1 << 16;
    gzFile file = NULL;
    snprintf(path, sizeof(path), "%s/data", folder);
    if ((root = open(path, O_RDONLY)) < 0) FAIL("The disk could not be opened: %s", strerror(errno));
    snprintf(path, sizeof(path), "%s/meta.db", folder);
    if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) FAIL("The database of the disk could not be opened.");
    if (sqlite3_prepare_v2(db, "select count(*) from paths", -1, &rows, NULL) == SQLITE_OK && sqlite3_step(rows) == SQLITE_ROW) all = sqlite3_column_int64(rows, 0);
    sqlite3_finalize(rows); rows = NULL;
    if ((file = gzopen(archive, "wb6")) == NULL || (buffer = malloc(piece)) == NULL) FAIL("The file could not be made.");
    gzbuffer(file, 1 << 17);
    // Names of one file come one after the other, the first of them carries what is in it.
    if (sqlite3_prepare_v2(db, "select path, inode, stat from paths join stats using (inode) order by (select min(path) from paths p where p.inode = paths.inode), path", -1, &rows, NULL) != SQLITE_OK) FAIL("The database of the disk could not be read.");
    while ((next = sqlite3_step(rows)) == SQLITE_ROW) {
        int length = sqlite3_column_bytes(rows, 0);
        struct ish_stat stat; struct stat real;
        if (length >= PATH_MAX || sqlite3_column_bytes(rows, 2) != (int) sizeof(stat)) FAIL("The database of the disk is damaged.");
        if (length > 0) memcpy(path, sqlite3_column_blob(rows, 0), (size_t) length);
        path[length] = '\0';
        memcpy(&stat, sqlite3_column_blob(rows, 2), sizeof(stat));
        if (progress != NULL && !progress(context, (double) done++ / (double) all)) FAIL("Stopped.");
        if (fstatat(root, fix_path(path), &real, AT_SYMLINK_NOFOLLOW) != 0) { if (errno == ENOENT) continue; FAIL("%s: %s", path, strerror(errno)); }
        long long inode = sqlite3_column_int64(rows, 1);
        int64_t time = real.st_mtimespec.tv_sec;
        if (inode == last && !S_ISDIR(stat.mode)) {
            char target[PATH_MAX + 1]; snprintf(target, sizeof(target), ".%s", first);
            if (put(file, path, target, '1', &stat, 0, time) != 0) FAIL("The file could not be written.");
            continue;
        }
        last = inode; strlcpy(first, path, sizeof(first));
        int bad = 0;
        if (S_ISDIR(stat.mode)) bad = put(file, path, "", '5', &stat, 0, time);
        else if (S_ISCHR(stat.mode) || S_ISBLK(stat.mode)) bad = put(file, path, "", S_ISCHR(stat.mode) ? '3' : '4', &stat, 0, time);
        else if (S_ISREG(stat.mode) || S_ISLNK(stat.mode)) {
            int from = openat(root, fix_path(path), O_RDONLY | O_NOFOLLOW);
            if (from < 0 || fstat(from, &real) != 0) { if (from >= 0) close(from); FAIL("%s: %s", path, strerror(errno)); }
            if (S_ISLNK(stat.mode)) {
                char target[PATH_MAX]; ssize_t n = read(from, target, sizeof(target) - 1);
                target[n < 0 ? 0 : n] = '\0';
                bad = n < 0 || put(file, path, target, '2', &stat, 0, time);
            } else {
                uint64_t left = (uint64_t) real.st_size;
                bad = put(file, path, "", '0', &stat, left, time);
                while (left > 0 && !bad) { ssize_t n = read(from, buffer, left < piece ? left : piece); bad = n <= 0 || give(file, buffer, (size_t) n); left -= (uint64_t) (n > 0 ? n : 0); }
                bad = bad || fill(file, (uint64_t) real.st_size);
            }
            close(from);
        } // sockets and pipes are made anew by whoever needs them
        if (bad) FAIL("The file could not be written.");
    }
    if (next != SQLITE_DONE) FAIL("The database of the disk could not be read.");
    static const char end[1024];
    if (give(file, end, sizeof(end)) != 0) FAIL("The file could not be written.");
    good = 1;
out:
    sqlite3_finalize(rows); sqlite3_close(db); free(buffer);
    if (root >= 0) close(root);
    if (file != NULL && gzclose(file) != Z_OK && good) { good = 0; snprintf(why, room, "The file could not be written."); }
    return good ? 0 : -5;
}
