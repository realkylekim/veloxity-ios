// A VNC client after RFC 6143 and the community's description of the RFB protocol.
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>
#include <CommonCrypto/CommonCrypto.h>
#include <ImageIO/ImageIO.h>
#include <CoreGraphics/CoreGraphics.h>
#include <openssl/bn.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include "VXView.h"

struct VXView {
    VXViewCalls calls;
    char host[256], user[256], password[256], why[256];
    int port, fd, guard;
    int wake[2];
    pthread_t thread;
    pthread_mutex_t picture, line;
    SSL_CTX *tls;
    SSL *ssl;
    uint8_t *pixels;
    int width, height;
    uint8_t in[65536];
    size_t in_at, in_end;
    uint64_t arrived;
    z_stream zlib, zrle, tight[4];
    bool zlib_on, zrle_on, tight_on[4];
    uint8_t *scratch, *plain;
    size_t scratch_room, plain_room;
    volatile int pace;
    volatile bool closing;
    bool shaped, wants_all;
    int quality;
    uint8_t screens[16];
    char *copy;      // what was copied here, kept until the other side asks for it
    bool clips;      // the other side knows the extended clipboard, which has every letter
};
#define ARGB(view, x, y) ((view)->pixels + ((size_t) (y) * (size_t) (view)->width + (size_t) (x)) * 4)

static bool fail(VXView *v, const char *kind, const char *detail) {
    if (v->why[0] == '\0') snprintf(v->why, sizeof(v->why), detail != NULL && detail[0] ? "%s:%s" : "%s", kind, detail != NULL ? detail : "");
    return false;
}
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double) t.tv_sec + (double) t.tv_nsec / 1e9; }

// MARK: Bytes

/* 1 when something can be read, 0 after the time, -1 when the end came. `wakes` also returns 0 for a change of pace. */
static int wait_in(VXView *v, int milliseconds, bool wakes) {
    if (v->in_at < v->in_end) return 1;
    if (v->ssl != NULL) {
        pthread_mutex_lock(&v->line);
        int held = SSL_pending(v->ssl);
        pthread_mutex_unlock(&v->line);
        if (held > 0) return 1;
    }
    struct pollfd both[2] = {{.fd = v->fd, .events = POLLIN}, {.fd = v->wake[0], .events = POLLIN}};
    int n = poll(both, 2, milliseconds);
    if (v->closing) return -1;
    if (n < 0) return errno == EINTR ? 0 : -1;
    if (both[1].revents & POLLIN) { char junk[64]; (void) !read(v->wake[0], junk, sizeof(junk)); if (wakes) return 0; if (!(both[0].revents)) return wait_in(v, milliseconds, wakes); }
    return both[0].revents != 0 ? 1 : 0;
}
static bool fill(VXView *v) {
    for (;;) {
        if (v->closing) return false;
        int state = wait_in(v, 30000, false);
        if (state < 0) return false;
        if (state == 0) return fail(v, "lost", "");
        if (v->in_at < v->in_end) return true;
        ssize_t n;
        if (v->ssl != NULL) {
            pthread_mutex_lock(&v->line);
            n = SSL_read(v->ssl, v->in, sizeof(v->in));
            int error = n <= 0 ? SSL_get_error(v->ssl, (int) n) : 0;
            pthread_mutex_unlock(&v->line);
            if (error == SSL_ERROR_WANT_READ || error == SSL_ERROR_WANT_WRITE) continue;
        } else {
            n = recv(v->fd, v->in, sizeof(v->in), 0);
            if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        }
        if (n <= 0) return fail(v, "lost", "");
        v->in_at = 0; v->in_end = (size_t) n; v->arrived += (uint64_t) n;
        return true;
    }
}
static bool take(VXView *v, void *into, size_t count) {
    uint8_t *to = into;
    while (count > 0) {
        if (v->in_at == v->in_end && !fill(v)) return false;
        size_t n = v->in_end - v->in_at;
        if (n > count) n = count;
        memcpy(to, v->in + v->in_at, n);
        v->in_at += n; to += n; count -= n;
    }
    return true;
}
static bool skip(VXView *v, size_t count) { uint8_t junk[1024]; while (count > 0) { size_t n = count < sizeof(junk) ? count : sizeof(junk); if (!take(v, junk, n)) return false; count -= n; } return true; }
static bool send_all(VXView *v, const void *bytes, size_t count) {
    const uint8_t *from = bytes;
    bool good = true;
    pthread_mutex_lock(&v->line);
    while (count > 0 && !v->closing) {
        ssize_t n;
        short waits = POLLOUT;
        if (v->ssl != NULL) {
            n = SSL_write(v->ssl, from, (int) count);
            if (n <= 0) { int error = SSL_get_error(v->ssl, (int) n); if (error == SSL_ERROR_WANT_READ) waits = POLLIN; else if (error != SSL_ERROR_WANT_WRITE) { good = false; break; } n = 0; }
        } else {
            n = send(v->fd, from, count, 0);
            if (n < 0) { if (errno != EAGAIN && errno != EINTR) { good = false; break; } n = 0; }
        }
        if (n == 0) { struct pollfd one = {.fd = v->fd, .events = waits}; if (poll(&one, 1, 10000) <= 0) { good = false; break; } }
        from += n; count -= (size_t) n;
    }
    pthread_mutex_unlock(&v->line);
    return good;
}
static uint16_t two(const uint8_t *p) { return (uint16_t) (p[0] << 8 | p[1]); }
static uint32_t four(const uint8_t *p) { return (uint32_t) p[0] << 24 | (uint32_t) p[1] << 16 | (uint32_t) p[2] << 8 | p[3]; }
static void put_two(uint8_t *p, uint32_t x) { p[0] = (uint8_t) (x >> 8); p[1] = (uint8_t) x; }
static void put_four(uint8_t *p, uint32_t x) { put_two(p, x >> 16); put_two(p + 2, x); }
static uint8_t *room(uint8_t **buffer, size_t *have, size_t need) {
    if (*have < need) { uint8_t *more = realloc(*buffer, need); if (more == NULL) return NULL; *buffer = more; *have = need; }
    return *buffer;
}

// MARK: Getting in

static bool reach(VXView *v) {
    if (v->fd < 0) {
        struct addrinfo hints = {.ai_socktype = SOCK_STREAM}, *all = NULL;
        char port[8];
        snprintf(port, sizeof(port), "%d", v->port);
        int error = getaddrinfo(v->host, port, &hints, &all);
        if (error != 0) return fail(v, "reach", gai_strerror(error));
        int last = ETIMEDOUT;
        for (struct addrinfo *one = all; one != NULL && v->fd < 0 && !v->closing; one = one->ai_next) {
            int fd = socket(one->ai_family, one->ai_socktype, one->ai_protocol);
            if (fd < 0) continue;
            fcntl(fd, F_SETFL, O_NONBLOCK);
            if (connect(fd, one->ai_addr, one->ai_addrlen) != 0 && errno == EINPROGRESS) {
                struct pollfd both[2] = {{.fd = fd, .events = POLLOUT}, {.fd = v->wake[0], .events = POLLIN}};
                int state = 0; socklen_t size = sizeof(state);
                if (poll(both, 2, 12000) > 0 && (both[0].revents & (POLLOUT | POLLERR | POLLHUP)) && getsockopt(fd, SOL_SOCKET, SO_ERROR, &state, &size) == 0 && state == 0) v->fd = fd;
                else last = state != 0 ? state : ETIMEDOUT;
            } else if (errno == 0 || errno == EISCONN) v->fd = fd;
            else last = errno;
            if (v->fd < 0) close(fd);
        }
        freeaddrinfo(all);
        if (v->fd < 0) return fail(v, "reach", strerror(last));
    }
    fcntl(v->fd, F_SETFL, O_NONBLOCK);
    int on = 1;
    setsockopt(v->fd, IPPROTO_TCP, TCP_NODELAY, &on, sizeof(on));
    setsockopt(v->fd, SOL_SOCKET, SO_KEEPALIVE, &on, sizeof(on));
    setsockopt(v->fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
    return true;
}
static bool vnc_password(VXView *v) {
    uint8_t dare[16], key[8] = {0}, answer[16];
    if (!take(v, dare, 16)) return false;
    size_t n = strlen(v->password), done = 0;
    // The bits of each byte are the other way round, as the first program did it.
    for (size_t i = 0; i < 8 && i < n; i++) for (int bit = 0; bit < 8; bit++) if ((uint8_t) v->password[i] & 1 << bit) key[i] |= (uint8_t) (0x80 >> bit);
    CCCrypt(kCCEncrypt, kCCAlgorithmDES, kCCOptionECBMode, key, 8, NULL, dare, 16, answer, 16, &done);
    return send_all(v, answer, 16);
}
/* Screen Sharing of macOS: Diffie-Hellman, then the name and password under AES. */
static bool apple_password(VXView *v) {
    uint8_t head[4];
    if (!take(v, head, 4)) return false;
    size_t size = two(head + 2);
    if (size < 64 || size > 1024) return fail(v, "kind", "30");
    uint8_t *both = malloc(size * 4);
    bool good = both != NULL && take(v, both, size * 2);
    if (good) {
        uint8_t *mine = both + size * 2, *shared = both + size * 3, key[CC_MD5_DIGEST_LENGTH], words[128], sealed[128];
        BN_CTX *work = BN_CTX_new();
        BIGNUM *g = BN_new(), *p = BN_bin2bn(both, (int) size, NULL), *theirs = BN_bin2bn(both + size, (int) size, NULL), *secret = BN_new(), *open = BN_new(), *common = BN_new();
        BN_set_word(g, two(head));
        good = BN_rand_range(secret, p) == 1 && BN_mod_exp(open, g, secret, p, work) == 1 && BN_mod_exp(common, theirs, secret, p, work) == 1
            && BN_bn2binpad(open, mine, (int) size) == (int) size && BN_bn2binpad(common, shared, (int) size) == (int) size;
        if (good) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            CC_MD5(shared, (CC_LONG) size, key);
#pragma clang diagnostic pop
            arc4random_buf(words, sizeof(words));
            strlcpy((char *) words, v->user, 64);
            strlcpy((char *) words + 64, v->password, 64);
            size_t done = 0;
            CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionECBMode, key, 16, NULL, words, 128, sealed, 128, &done);
            good = send_all(v, sealed, 128) && send_all(v, mine, size);
        }
        memset_s(words, sizeof(words), 0, sizeof(words));
        BN_free(g); BN_free(p); BN_free(theirs); BN_clear_free(secret); BN_free(open); BN_clear_free(common); BN_CTX_free(work);
    }
    free(both);
    return good;
}
static bool seal(VXView *v, bool certificate) {
    v->tls = SSL_CTX_new(TLS_client_method());
    if (v->tls == NULL) return fail(v, "kind", "tls");
    SSL_CTX_set_min_proto_version(v->tls, TLS1_2_VERSION);
    if (!certificate) { SSL_CTX_set_max_proto_version(v->tls, TLS1_2_VERSION); SSL_CTX_set_security_level(v->tls, 0); SSL_CTX_set_cipher_list(v->tls, "ADH+AESGCM:AECDH+AES:ADH+AES"); }
    v->ssl = SSL_new(v->tls);
    SSL_set_fd(v->ssl, v->fd);
    SSL_set_mode(v->ssl, SSL_MODE_ENABLE_PARTIAL_WRITE | SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);
    double end = now() + 15;
    for (;;) {
        int n = SSL_connect(v->ssl);
        if (n == 1) break;
        int error = SSL_get_error(v->ssl, n);
        if ((error != SSL_ERROR_WANT_READ && error != SSL_ERROR_WANT_WRITE) || now() > end || v->closing) return fail(v, "kind", "tls");
        struct pollfd one = {.fd = v->fd, .events = error == SSL_ERROR_WANT_READ ? POLLIN : POLLOUT};
        poll(&one, 1, 1000);
    }
    if (!certificate) return true;
    X509 *theirs = SSL_get1_peer_certificate(v->ssl);
    unsigned char print[32];
    unsigned size = 0;
    if (theirs == NULL || X509_digest(theirs, EVP_sha256(), print, &size) != 1) { X509_free(theirs); return fail(v, "trust", ""); }
    char text[100] = "", name[256], issuer[256];
    for (unsigned i = 0; i < size; i++) snprintf(text + i * 3, 4, i + 1 < size ? "%02x:" : "%02x", print[i]);
    X509_NAME_oneline(X509_get_subject_name(theirs), name, sizeof(name));
    X509_NAME_oneline(X509_get_issuer_name(theirs), issuer, sizeof(issuer));
    X509_free(theirs);
    return v->calls.trusts(v->calls.context, name, issuer, text) ? true : fail(v, "trust", "");
}
static bool plain_password(VXView *v) {
    uint8_t head[8];
    put_four(head, (uint32_t) strlen(v->user)); put_four(head + 4, (uint32_t) strlen(v->password));
    return send_all(v, head, 8) && send_all(v, v->user, strlen(v->user)) && send_all(v, v->password, strlen(v->password));
}
static bool vencrypt(VXView *v, bool *none) {
    uint8_t b[4], kinds[4 * 255];
    if (!take(v, b, 2)) return false;
    if (b[0] == 0 && b[1] < 2) return fail(v, "kind", "19");
    if (!send_all(v, (uint8_t[]) {0, 2}, 2) || !take(v, b, 1)) return false;
    if (b[0] != 0 || !take(v, b, 1) || !take(v, kinds, (size_t) b[0] * 4)) return fail(v, "kind", "19");
    bool named = v->user[0] != '\0', worded = v->password[0] != '\0';
    // Those with a certificate first. Never the one that would send a password in the open.
    uint32_t order[] = {named ? 262 : 0, worded ? 261 : 0, 260, named ? 259 : 0, worded ? 258 : 0, 257}, pick = 0;
    for (size_t i = 0; i < 6 && pick == 0; i++) for (int k = 0; k < b[0]; k++) if (order[i] != 0 && four(kinds + k * 4) == order[i]) pick = order[i];
    if (pick == 0) return fail(v, "auth", "");
    uint8_t word[4], fine;
    put_four(word, pick);
    if (!send_all(v, word, 4) || !take(v, &fine, 1)) return false;
    if (fine != 1) return fail(v, "kind", "19");
    if (!seal(v, pick >= 260)) return false;
    // Without a certificate nobody knows who is at the other end.
    v->guard = pick >= 260 ? 2 : 1;
    if (pick == 262 || pick == 259) return plain_password(v);
    if (pick == 261 || pick == 258) return vnc_password(v);
    *none = true;
    return true;
}
static bool reason(VXView *v, const char *kind) {
    uint8_t size[4];
    char text[200] = "";
    if (take(v, size, 4)) { uint32_t n = four(size); if (n < 4096) { size_t keep = n < sizeof(text) - 1 ? n : sizeof(text) - 1; if (take(v, text, keep)) (void) skip(v, n - keep); } }
    v->why[0] = '\0';
    return fail(v, kind, text);
}
static bool enter(VXView *v) {
    char hello[13] = "";
    if (!take(v, hello, 12)) return fail(v, "reach", "");
    int major = 0, minor = 0;
    if (sscanf(hello, "RFB %d.%d", &major, &minor) != 2 || major < 3) return fail(v, "kind", "rfb");
    int version = major > 3 || minor >= 8 ? 8 : minor == 7 ? 7 : 3;
    char mine[13];
    snprintf(mine, sizeof(mine), "RFB 003.%03d\n", version);
    if (!send_all(v, mine, 12)) return fail(v, "lost", "");
    uint8_t kinds[255], count = 0, pick = 0, b[4];
    bool worded = v->password[0] != '\0', named = v->user[0] != '\0';
    if (version == 3) {
        if (!take(v, b, 4)) return false;
        pick = b[3];
        if (pick == 0) return reason(v, "refused");
    } else {
        if (!take(v, &count, 1)) return false;
        if (count == 0) return reason(v, "refused");
        if (!take(v, kinds, count)) return false;
        const uint8_t order[] = {19, named && worded ? 30 : 0, worded ? 2 : 0, 1};
        for (size_t i = 0; i < sizeof(order) && pick == 0; i++) for (int k = 0; k < count; k++) if (order[i] != 0 && kinds[k] == order[i]) pick = order[i];
        if (pick == 0) { for (int k = 0; k < count; k++) if (kinds[k] == 2 || kinds[k] == 30) return fail(v, "auth", kinds[k] == 30 ? "name" : ""); return fail(v, "kind", "security"); }
        if (!send_all(v, &pick, 1)) return false;
    }
    bool none = pick == 1;
    switch (pick) {
        case 1: break;
        case 2: if (!vnc_password(v)) return false; v->guard = v->guard > 1 ? v->guard : 1; break;
        case 19: if (!vencrypt(v, &none)) return false; break;
        case 30: if (!apple_password(v)) return false; v->guard = v->guard > 1 ? v->guard : 1; break;
        default: return fail(v, "kind", "security");
    }
    if (version == 8 || !none) {
        if (!take(v, b, 4)) return fail(v, "auth", "");
        if (four(b) != 0) return version == 8 ? reason(v, "auth") : fail(v, "auth", "");
    }
    return true;
}

// MARK: Pictures

static bool resize(VXView *v, int width, int height) {
    if (width < 1 || height < 1 || width > 16384 || height > 16384) return fail(v, "kind", "size");
    uint8_t *fresh = calloc((size_t) width * (size_t) height, 4);
    if (fresh == NULL) return fail(v, "kind", "memory");
    pthread_mutex_lock(&v->picture);
    free(v->pixels);
    v->pixels = fresh; v->width = width; v->height = height;
    pthread_mutex_unlock(&v->picture);
    v->wants_all = true;
    return true;
}
static void paint(VXView *v, int x, int y, int w, int h, const uint8_t bgr[3]) {
    uint32_t value = (uint32_t) bgr[0] | (uint32_t) bgr[1] << 8 | (uint32_t) bgr[2] << 16 | 0xff000000u;
    for (int row = 0; row < h; row++) { uint32_t *to = (uint32_t *) (void *) ARGB(v, x, y + row); for (int i = 0; i < w; i++) to[i] = value; }
}
static void dot(uint8_t *to, const uint8_t *bgr) { to[0] = bgr[0]; to[1] = bgr[1]; to[2] = bgr[2]; to[3] = 255; }

static bool raw(VXView *v, int x, int y, int w, int h) {
    for (int row = 0; row < h; row++) {
        uint8_t *to = ARGB(v, x, y + row);
        if (!take(v, to, (size_t) w * 4)) return false;
        for (int i = 0; i < w; i++) to[i * 4 + 3] = 255;
    }
    return true;
}
/* Everything one block unpacks to, in `plain`. */
static bool unpack(VXView *v, z_stream *stream, bool *on, size_t packed, size_t expected, size_t *made) {
    if (packed > 64u << 20) return fail(v, "kind", "block");
    if (room(&v->scratch, &v->scratch_room, packed + 1) == NULL || !take(v, v->scratch, packed)) return false;
    if (!*on) { memset(stream, 0, sizeof(*stream)); if (inflateInit(stream) != Z_OK) return fail(v, "kind", "zlib"); *on = true; }
    if (room(&v->plain, &v->plain_room, expected + 64) == NULL) return fail(v, "kind", "memory");
    stream->next_in = v->scratch; stream->avail_in = (uInt) packed;
    size_t done = 0;
    while (true) {
        if (done == v->plain_room && (v->plain_room > 256u << 20 || room(&v->plain, &v->plain_room, v->plain_room * 2) == NULL)) return fail(v, "kind", "memory");
        stream->next_out = v->plain + done; stream->avail_out = (uInt) (v->plain_room - done);
        int state = inflate(stream, Z_SYNC_FLUSH);
        done = v->plain_room - stream->avail_out;
        if (state == Z_BUF_ERROR || (state == Z_OK && stream->avail_in == 0 && stream->avail_out > 0)) break;
        if (state != Z_OK && state != Z_STREAM_END) return fail(v, "kind", "zlib");
        if (state == Z_STREAM_END) break;
    }
    *made = done;
    return true;
}
static bool hextile(VXView *v, int x, int y, int w, int h) {
    uint8_t back[4] = {0}, front[4] = {0};
    for (int ty = 0; ty < h; ty += 16) for (int tx = 0; tx < w; tx += 16) {
        int tw = w - tx < 16 ? w - tx : 16, th = h - ty < 16 ? h - ty : 16;
        uint8_t kind, count, piece[6];
        if (!take(v, &kind, 1)) return false;
        if (kind & 1) { if (!raw(v, x + tx, y + ty, tw, th)) return false; continue; }
        if ((kind & 2) && !take(v, back, 4)) return false;
        paint(v, x + tx, y + ty, tw, th, back);
        if ((kind & 4) && !take(v, front, 4)) return false;
        if (!(kind & 8)) continue;
        if (!take(v, &count, 1)) return false;
        size_t size = kind & 16 ? 6 : 2;
        for (int i = 0; i < count; i++) {
            if (!take(v, piece, size)) return false;
            const uint8_t *at = piece + size - 2;
            int px = at[0] >> 4, py = at[0] & 15, pw = (at[1] >> 4) + 1, ph = (at[1] & 15) + 1;
            if (px + pw > tw || py + ph > th) return fail(v, "kind", "hextile");
            paint(v, x + tx + px, y + ty + py, pw, ph, kind & 16 ? piece : front);
        }
    }
    return true;
}
static bool zrle(VXView *v, int x, int y, int w, int h) {
    uint8_t head[4];
    size_t size = 0;
    if (!take(v, head, 4) || !unpack(v, &v->zrle, &v->zrle_on, four(head), (size_t) w * (size_t) h * 3 + 4096, &size)) return false;
    const uint8_t *p = v->plain, *end = p + size;
#define HAVE(n) do { if ((size_t) (end - p) < (size_t) (n)) return fail(v, "kind", "zrle"); } while (0)
    for (int ty = 0; ty < h; ty += 64) for (int tx = 0; tx < w; tx += 64) {
        int tw = w - tx < 64 ? w - tx : 64, th = h - ty < 64 ? h - ty : 64, total = tw * th;
        HAVE(1);
        int kind = *p++;
        const uint8_t *colors = p;
        int many = kind & 127;
#define PLACE(i) ARGB(v, x + tx + (i) % tw, y + ty + (i) / tw)
        if (kind == 0) { HAVE(total * 3); for (int i = 0; i < total; i++, p += 3) dot(PLACE(i), p); }
        else if (kind == 1) { HAVE(3); paint(v, x + tx, y + ty, tw, th, p); p += 3; }
        else if (kind <= 16) {
            HAVE(many * 3); p += many * 3;
            int bits = many == 2 ? 1 : many <= 4 ? 2 : 4;
            for (int row = 0; row < th; row++) {
                int stride = (tw * bits + 7) / 8;
                HAVE(stride);
                for (int i = 0; i < tw; i++) { int index = p[i * bits / 8] >> (8 - bits - i * bits % 8) & ((1 << bits) - 1); if (index >= many) return fail(v, "kind", "zrle"); dot(PLACE(row * tw + i), colors + index * 3); }
                p += stride;
            }
        } else if (kind == 128 || kind >= 130) {
            if (kind != 128) { HAVE(many * 3); p += many * 3; }
            for (int i = 0; i < total;) {
                const uint8_t *color;
                int run = 1;
                bool long_ = true;
                if (kind == 128) { HAVE(3); color = p; p += 3; }
                else { HAVE(1); int index = *p & 127; long_ = *p & 128; p++; if (index >= many) return fail(v, "kind", "zrle"); color = colors + index * 3; }
                if (long_) { uint8_t more; do { HAVE(1); more = *p++; run += more; } while (more == 255); }
                if (run > total - i) return fail(v, "kind", "zrle");
                while (run-- > 0) { dot(PLACE(i), color); i++; }
            }
        } else return fail(v, "kind", "zrle");
    }
    return true;
}
static bool jpeg(VXView *v, int x, int y, int w, int h, size_t size) {
    if (room(&v->scratch, &v->scratch_room, size + 1) == NULL || !take(v, v->scratch, size)) return false;
    CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, v->scratch, (CFIndex) size, kCFAllocatorNull);
    CGImageSourceRef source = data != NULL ? CGImageSourceCreateWithData(data, NULL) : NULL;
    CGImageRef image = source != NULL ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    bool good = image != NULL && (int) CGImageGetWidth(image) == w && (int) CGImageGetHeight(image) == h;
    if (good) {
        // No conversion of colours: the pixels belong to the other screen.
        CGColorSpaceRef space = CGImageGetColorSpace(image);
        CGColorSpaceRef own = space != NULL && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB ? CGColorSpaceRetain(space) : CGColorSpaceCreateDeviceRGB();
        CGContextRef into = CGBitmapContextCreate(ARGB(v, x, y), (size_t) w, (size_t) h, 8, (size_t) v->width * 4, own, (uint32_t) kCGImageAlphaNoneSkipFirst | (uint32_t) kCGBitmapByteOrder32Little);
        good = into != NULL;
        if (good) { CGContextSetBlendMode(into, kCGBlendModeCopy); CGContextDrawImage(into, CGRectMake(0, 0, w, h), image); }
        CGContextRelease(into);
        CGColorSpaceRelease(own);
        for (int row = 0; row < h; row++) { uint8_t *to = ARGB(v, x, y + row); for (int i = 0; i < w; i++) to[i * 4 + 3] = 255; }
    }
    CGImageRelease(image);
    if (source != NULL) CFRelease(source);
    if (data != NULL) CFRelease(data);
    return good ? true : fail(v, "kind", "jpeg");
}
static bool compact(VXView *v, size_t *size) {
    uint8_t b; size_t value = 0;
    for (int i = 0; i < 3; i++) { if (!take(v, &b, 1)) return false; value |= (size_t) (i == 2 ? b : b & 127) << (7 * i); if (!(b & 128)) break; }
    *size = value;
    return true;
}
static bool tight(VXView *v, int x, int y, int w, int h) {
    uint8_t control, rgb[3], colors[256 * 3], filter = 0, most;
    if (!take(v, &control, 1)) return false;
    for (int i = 0; i < 4; i++) if ((control & 1 << i) && v->tight_on[i]) { inflateEnd(&v->tight[i]); v->tight_on[i] = false; }
    int kind = control >> 4;
    if (kind == 8) { if (!take(v, rgb, 3)) return false; paint(v, x, y, w, h, (uint8_t[]) {rgb[2], rgb[1], rgb[0]}); return true; }
    size_t size;
    if (kind == 9) return compact(v, &size) && jpeg(v, x, y, w, h, size);
    if (kind > 7) return fail(v, "kind", "tight");
    if ((kind & 4) && !take(v, &filter, 1)) return false;
    int many = 0;
    if (filter == 1) { if (!take(v, &most, 1)) return false; many = most + 1; if (!take(v, colors, (size_t) many * 3)) return false; }
    else if (filter > 2) return fail(v, "kind", "tight");
    size_t row = many == 0 ? (size_t) w * 3 : many == 2 ? ((size_t) w + 7) / 8 : (size_t) w, whole = row * (size_t) h, made = 0;
    if (whole < 12) { if (room(&v->plain, &v->plain_room, 64) == NULL || !take(v, v->plain, whole)) return false; }
    else { if (!compact(v, &size) || !unpack(v, &v->tight[kind & 3], &v->tight_on[kind & 3], size, whole, &made)) return false; if (made < whole) return fail(v, "kind", "tight"); }
    const uint8_t *p = v->plain;
    for (int j = 0; j < h; j++, p += row) {
        uint8_t *to = ARGB(v, x, y + j);
        const uint8_t *above = j > 0 ? ARGB(v, x, y + j - 1) : NULL;
        for (int i = 0; i < w; i++) {
            if (many > 0) {
                int index = many == 2 ? p[i / 8] >> (7 - i % 8) & 1 : p[i];
                if (index >= many) return fail(v, "kind", "tight");
                const uint8_t *c = colors + index * 3;
                dot(to + i * 4, (uint8_t[]) {c[2], c[1], c[0]});
            } else if (filter == 2) {
                for (int c = 0; c < 3; c++) {
                    int left = i > 0 ? to[(i - 1) * 4 + 2 - c] : 0, up = above != NULL ? above[i * 4 + 2 - c] : 0, corner = above != NULL && i > 0 ? above[(i - 1) * 4 + 2 - c] : 0, guess = left + up - corner;
                    to[i * 4 + 2 - c] = (uint8_t) (p[i * 3 + c] + (guess < 0 ? 0 : guess > 255 ? 255 : guess));
                }
                to[i * 4 + 3] = 255;
            } else dot(to + i * 4, (uint8_t[]) {p[i * 3 + 2], p[i * 3 + 1], p[i * 3]});
        }
    }
    return true;
}
static bool cursor(VXView *v, int hx, int hy, int w, int h) {
    size_t row = ((size_t) w + 7) / 8, colors = (size_t) w * (size_t) h * 4;
    if (w > 1024 || h > 1024) return fail(v, "kind", "cursor");
    if (w == 0 || h == 0) { v->calls.pointer(v->calls.context, NULL, 0, 0, 0, 0); return true; }
    uint8_t *data = malloc(colors + row * (size_t) h);
    bool good = data != NULL && take(v, data, colors + row * (size_t) h);
    if (good) {
        // The picture is handed over with its transparency already multiplied in.
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { uint8_t *p = data + (y * w + x) * 4; if (data[colors + (size_t) y * row + (size_t) x / 8] & 0x80 >> x % 8) p[3] = 255; else memset(p, 0, 4); }
        v->calls.pointer(v->calls.context, data, w, h, hx, hy);
    }
    free(data);
    return good;
}

// MARK: The conversation

static bool say_encodings(VXView *v) {
    int32_t all[] = {7, 16, 5, 6, 1, 0, -32 + v->quality, -256 + 6, -239, -223, -308, -224, (int32_t) 0xc0a1e5ceu};
    size_t count = sizeof(all) / sizeof(all[0]);
    uint8_t b[4 + sizeof(all)] = {2, 0};
    put_two(b + 2, (uint32_t) count);
    for (size_t i = 0; i < count; i++) put_four(b + 4 + i * 4, (uint32_t) all[i]);
    return send_all(v, b, 4 + count * 4);
}
static bool ask(VXView *v) {
    uint8_t b[10] = {3, v->wants_all ? 0 : 1};
    put_two(b + 6, (uint32_t) v->width); put_two(b + 8, (uint32_t) v->height);
    v->wants_all = false;
    return send_all(v, b, 10);
}
/* What an update changed, as a few pieces. A cursor and a clock in the other corner stay two small ones. Two become one when
   that costs hardly more, or when there are too many. */
#define PIECES 12
struct piece { int left, top, right, bottom; };
struct change { struct piece all[PIECES + 1]; int count; };
static struct piece both(struct piece a, struct piece b) {
    return (struct piece) {a.left < b.left ? a.left : b.left, a.top < b.top ? a.top : b.top, a.right > b.right ? a.right : b.right, a.bottom > b.bottom ? a.bottom : b.bottom};
}
static int64_t extent(struct piece a) { return (int64_t) (a.right - a.left) * (a.bottom - a.top); }
static void changed(struct change *c, struct piece one) {
    for (int i = 0; i < c->count; i++) {
        struct piece sum = both(c->all[i], one);
        if (extent(sum) > extent(c->all[i]) + extent(one) + 4096) continue;
        c->all[i] = c->all[--c->count];
        one = sum; i = -1;  // grown, it may touch another now
    }
    c->all[c->count++] = one;
    if (c->count <= PIECES) return;
    int a = 0, b = 1; int64_t least = INT64_MAX;
    for (int i = 0; i < c->count; i++) for (int j = i + 1; j < c->count; j++) {
        int64_t more = extent(both(c->all[i], c->all[j])) - extent(c->all[i]) - extent(c->all[j]);
        if (more < least) { least = more; a = i; b = j; }
    }
    struct piece sum = both(c->all[a], c->all[b]);
    c->all[b] = c->all[--c->count];
    c->all[a] = c->all[--c->count];
    changed(c, sum);
}
static bool update(VXView *v) {
    uint8_t b[12];
    if (!take(v, b, 3)) return false;
    int count = two(b + 1);
    struct change change = {.count = 0};
    for (int i = 0; i < count; i++) {
        if (!take(v, b, 12)) return false;
        int x = two(b), y = two(b + 2), w = two(b + 4), h = two(b + 6);
        int32_t kind = (int32_t) four(b + 8);
        if (kind == -224) break;
        if (kind == -239) { if (!cursor(v, x, y, w, h)) return false; continue; }
        if (kind == -223 || kind == -308) {
            if (kind == -308) {
                uint8_t n[4];
                if (!take(v, n, 4)) return false;
                for (int k = 0; k < n[0]; k++) { uint8_t one[16]; if (!take(v, one, 16)) return false; if (k == 0) memcpy(v->screens, one, 16); }
                v->shaped = true;
                if (x == 1 && y != 0) continue;  // the wish for another size was turned down
            }
            if (w != v->width || h != v->height) { if (!resize(v, w, h)) return false; v->calls.sized(v->calls.context, w, h); change.count = 0; }
            continue;
        }
        if (x + w > v->width || y + h > v->height) return fail(v, "kind", "place");
        if (w == 0 || h == 0) continue;
        bool good;
        pthread_mutex_lock(&v->picture);
        switch (kind) {
            case 0: good = raw(v, x, y, w, h); break;
            case 1: {
                uint8_t from[4];
                good = take(v, from, 4);
                int fx = two(from), fy = two(from + 2);
                if (good && (fx + w > v->width || fy + h > v->height)) good = fail(v, "kind", "place");
                if (good) for (int k = 0; k < h; k++) { int j = fy < y ? h - 1 - k : k; memmove(ARGB(v, x, y + j), ARGB(v, fx, fy + j), (size_t) w * 4); }
                break;
            }
            case 5: good = hextile(v, x, y, w, h); break;
            case 6: {
                uint8_t size[4]; size_t made = 0;
                good = take(v, size, 4) && unpack(v, &v->zlib, &v->zlib_on, four(size), (size_t) w * (size_t) h * 4, &made);
                if (good && made < (size_t) w * (size_t) h * 4) good = fail(v, "kind", "zlib");
                if (good) for (int j = 0; j < h; j++) for (int k = 0; k < w; k++) dot(ARGB(v, x + k, y + j), v->plain + ((size_t) j * (size_t) w + (size_t) k) * 4);
                break;
            }
            case 7: good = tight(v, x, y, w, h); break;
            case 16: good = zrle(v, x, y, w, h); break;
            default: { char text[16]; snprintf(text, sizeof(text), "%d", (int) kind); good = fail(v, "kind", text); }
        }
        pthread_mutex_unlock(&v->picture);
        if (!good) return false;
        changed(&change, (struct piece) {x, y, x + w, y + h});
    }
    for (int i = 0; i < change.count; i++) {
        struct piece p = change.all[i];
        v->calls.drew(v->calls.context, p.left, p.top, p.right - p.left, p.bottom - p.top);
    }
    return true;
}
/* The extended clipboard. What is copied is announced, and only sent when somebody pastes it. */
enum { CLIP_TEXT = 1, CLIP_CAPS = 1 << 24, CLIP_REQUEST = 1 << 25, CLIP_PEEK = 1 << 26, CLIP_NOTIFY = 1 << 27, CLIP_PROVIDE = 1 << 28 };
static bool clip_say(VXView *v, uint32_t flags, const uint8_t *data, size_t count) {
    uint8_t *b = calloc(1, 12 + count);
    if (b == NULL) return true;
    b[0] = 6;
    put_four(b + 4, (uint32_t) -(int32_t) (4 + count));
    put_four(b + 8, flags);
    if (count > 0) memcpy(b + 12, data, count);
    bool good = send_all(v, b, 12 + count);
    free(b);
    return good;
}
static bool clip_provide(VXView *v) {
    pthread_mutex_lock(&v->picture);
    char *text = v->copy != NULL ? strdup(v->copy) : NULL;
    pthread_mutex_unlock(&v->picture);
    if (text == NULL) return true;
    // Lines end as on Windows there, and a zero comes last.
    size_t n = strlen(text), at = 4;
    uint8_t *plain = malloc(n * 2 + 5);
    uLongf size = compressBound((uLong) (n * 2 + 5));
    uint8_t *packed = malloc(size);
    bool good = true;
    if (plain != NULL && packed != NULL) {
        for (size_t i = 0; i < n; i++) { if (text[i] == '\n' && (i == 0 || text[i - 1] != '\r')) plain[at++] = '\r'; plain[at++] = (uint8_t) text[i]; }
        plain[at++] = 0;
        put_four(plain, (uint32_t) (at - 4));
        if (compress(packed, &size, plain, (uLong) at) == Z_OK) good = clip_say(v, CLIP_PROVIDE | CLIP_TEXT, packed, size);
    }
    free(text); free(plain); free(packed);
    return good;
}
static bool clip_came(VXView *v, uint32_t n) {
    uint8_t b[4];
    if (n < 4 || n > 32u << 20) return fail(v, "kind", "clipboard");
    if (!take(v, b, 4)) return false;
    uint32_t flags = four(b);
    n -= 4;
    if (flags & CLIP_CAPS) {
        v->clips = true;
        uint8_t most[4];
        put_four(most, 1u << 20);
        return skip(v, n) && clip_say(v, CLIP_CAPS | CLIP_TEXT | CLIP_REQUEST | CLIP_PEEK | CLIP_NOTIFY | CLIP_PROVIDE, most, 4);
    }
    if (flags & CLIP_PROVIDE) {
        uint8_t *packed = malloc((size_t) n + 1), *plain = NULL;
        bool good = packed != NULL && take(v, packed, n);
        if (good && (flags & CLIP_TEXT)) {
            z_stream z = {.next_in = packed, .avail_in = n};
            uint8_t size[4];
            z.next_out = size; z.avail_out = 4;
            if (inflateInit(&z) == Z_OK) {
                int state = inflate(&z, Z_SYNC_FLUSH);
                uint32_t count = z.avail_out == 0 ? four(size) : 0;
                if ((state == Z_OK || state == Z_STREAM_END) && count > 0 && count <= 4u << 20 && (plain = calloc(1, (size_t) count + 1)) != NULL) {
                    z.next_out = plain; z.avail_out = count;
                    (void) inflate(&z, Z_SYNC_FLUSH);
                    size_t to = 0, end = count - z.avail_out;
                    for (size_t i = 0; i < end; i++) if (plain[i] != '\r' || (i + 1 < end && plain[i + 1] != '\n')) plain[to++] = plain[i];
                    plain[to] = 0;
                    if (plain[0] != 0) v->calls.copied(v->calls.context, (const char *) plain);
                }
                inflateEnd(&z);
            }
        }
        free(packed); free(plain);
        return good;
    }
    if (!skip(v, n)) return false;
    if ((flags & CLIP_NOTIFY) && (flags & CLIP_TEXT)) return clip_say(v, CLIP_REQUEST | CLIP_TEXT, NULL, 0);
    if (flags & CLIP_REQUEST) return clip_provide(v);
    if (flags & CLIP_PEEK) return clip_say(v, CLIP_NOTIFY | (v->copy != NULL ? CLIP_TEXT : 0), NULL, 0);
    return true;
}
static bool cut_text(VXView *v) {
    uint8_t b[7];
    if (!take(v, b, 7)) return false;
    uint32_t n = four(b + 3);
    if ((int32_t) n < 0) return clip_came(v, (uint32_t) -(int32_t) n);
    if (n > 1u << 20) return skip(v, n);
    uint8_t *text = malloc((size_t) n + 1);
    char *wide = malloc((size_t) n * 2 + 1);
    bool good = text != NULL && wide != NULL && take(v, text, n);
    if (good) {
        size_t at = 0;
        for (uint32_t i = 0; i < n; i++) if (text[i] < 0x80) wide[at++] = (char) text[i]; else { wide[at++] = (char) (0xc0 | text[i] >> 6); wide[at++] = (char) (0x80 | (text[i] & 63)); }
        wide[at] = '\0';
        v->calls.copied(v->calls.context, wide);
    }
    free(text); free(wide);
    return good;
}
static bool talk(VXView *v) {
    uint8_t b[24];
    char name[256] = "";
    if (!send_all(v, (uint8_t[]) {1}, 1) || !take(v, b, 24)) return false;
    int width = two(b), height = two(b + 2);
    uint32_t size = four(b + 20);
    size_t keep = size < sizeof(name) - 1 ? size : sizeof(name) - 1;
    if (size > 1u << 16 || !take(v, name, keep) || !skip(v, size - keep) || !resize(v, width, height)) return false;
    // Blue, green, red and one empty byte: what the screen of the phone wants.
    const uint8_t form[20] = {0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0};
    if (!send_all(v, form, 20) || !say_encodings(v)) return false;
    v->calls.ready(v->calls.context, width, height, name, v->guard);
    bool waiting = false;
    double asked = 0;
    while (!v->closing) {
        int pace = v->pace;
        double due = asked + pace / 1000.0;
        if (!waiting && pace > 0 && now() >= due) { asked = now(); if (!ask(v)) return fail(v, "lost", ""); waiting = true; }
        int state = wait_in(v, waiting || pace == 0 ? 20000 : (int) ((due - now()) * 1000) + 1, true);
        if (state < 0) return v->closing ? true : fail(v, "lost", "");
        if (state == 0) continue;
        uint8_t kind;
        if (!take(v, &kind, 1)) return false;
        switch (kind) {
            case 0: {
                uint64_t before = v->arrived; double start = now();
                if (!update(v)) return false;
                waiting = false;
                // Slow lines get coarser pictures, and finer ones again when they keep up.
                double took = now() - start;
                int next = v->quality;
                if (took > 0.5 && v->arrived - before > 40000) next = v->quality - 2; else if (took < 0.08 && v->arrived - before > 60000) next = v->quality + 1;
                next = next < 2 ? 2 : next > 8 ? 8 : next;
                if (next != v->quality) { v->quality = next; if (!say_encodings(v)) return false; }
                break;
            }
            case 1: if (!take(v, b, 5) || !skip(v, (size_t) two(b + 3) * 6)) return false; break;
            case 2: break;
            case 3: if (!cut_text(v)) return false; break;
            default: return fail(v, "kind", "message");
        }
    }
    return true;
}
static void *run(void *argument) {
    VXView *v = argument;
    pthread_setname_np("computer.vnc");
    (void) (reach(v) && enter(v) && talk(v));
    v->calls.ended(v->calls.context, v->closing ? "" : v->why[0] ? v->why : "lost");
    return NULL;
}

VXView *VXViewOpen(const char *host, int port, int socket, const char *user, const char *password, VXViewCalls calls) {
    signal(SIGPIPE, SIG_IGN);
    VXView *v = calloc(1, sizeof(*v));
    if (v == NULL) return NULL;
    v->calls = calls; v->port = port; v->fd = socket; v->pace = 33; v->quality = 6;
    strlcpy(v->host, host != NULL ? host : "", sizeof(v->host));
    strlcpy(v->user, user != NULL ? user : "", sizeof(v->user));
    strlcpy(v->password, password != NULL ? password : "", sizeof(v->password));
    // A tunnel is encrypted all the way to the other computer.
    v->guard = socket >= 0 ? 2 : 0;
    pthread_mutex_init(&v->picture, NULL);
    pthread_mutex_init(&v->line, NULL);
    if (pipe(v->wake) != 0) { free(v); return NULL; }
    fcntl(v->wake[0], F_SETFL, O_NONBLOCK); fcntl(v->wake[1], F_SETFL, O_NONBLOCK);
    if (pthread_create(&v->thread, NULL, run, v) != 0) { close(v->wake[0]); close(v->wake[1]); free(v); return NULL; }
    return v;
}
static void nudge(VXView *v) { (void) !write(v->wake[1], "x", 1); }
void VXViewLook(VXView *v, void *context, void (*look)(void *, const uint8_t *, int, int, int)) {
    pthread_mutex_lock(&v->picture);
    if (v->pixels != NULL) look(context, v->pixels, v->width, v->height, v->width * 4);
    pthread_mutex_unlock(&v->picture);
}
void VXViewPoint(VXView *v, uint8_t buttons, uint16_t x, uint16_t y) { uint8_t b[6] = {5, buttons}; put_two(b + 2, x); put_two(b + 4, y); (void) send_all(v, b, 6); }
void VXViewKey(VXView *v, uint32_t keysym, int down) { uint8_t b[8] = {4, down != 0}; put_four(b + 4, keysym); (void) send_all(v, b, 8); }
void VXViewCopy(VXView *v, const char *text) {
    char *kept = strdup(text);
    pthread_mutex_lock(&v->picture);
    free(v->copy);
    v->copy = kept;
    pthread_mutex_unlock(&v->picture);
    if (v->clips) { (void) clip_say(v, CLIP_NOTIFY | CLIP_TEXT, NULL, 0); return; }
    // The old message only knows Latin-1.
    size_t n = strlen(text), at = 8;
    uint8_t *b = calloc(1, n + 8);
    if (b == NULL) return;
    b[0] = 6;
    for (size_t i = 0; i < n;) {
        uint8_t c = (uint8_t) text[i];
        if (c < 0x80) { b[at++] = c; i++; }
        else if ((c == 0xc2 || c == 0xc3) && i + 1 < n) { b[at++] = (uint8_t) ((c & 3) << 6 | ((uint8_t) text[i + 1] & 63)); i += 2; }
        else { b[at++] = '?'; i++; while (i < n && ((uint8_t) text[i] & 0xc0) == 0x80) i++; }
    }
    put_four(b + 4, (uint32_t) (at - 8));
    (void) send_all(v, b, at);
    free(b);
}
int VXViewSize(VXView *v, int width, int height) {
    if (!v->shaped) return 0;
    uint8_t b[24] = {251};
    put_two(b + 2, (uint32_t) width); put_two(b + 4, (uint32_t) height);
    b[6] = 1;
    memcpy(b + 8, v->screens, 4);
    put_two(b + 16, (uint32_t) width); put_two(b + 18, (uint32_t) height);
    return send_all(v, b, 24);
}
void VXViewPace(VXView *v, int milliseconds) { if (v->pace != milliseconds) { v->pace = milliseconds; nudge(v); } }
uint64_t VXViewArrived(VXView *v) { return v->arrived; }
void VXViewClose(VXView *v) { v->closing = true; nudge(v); if (v->fd >= 0) shutdown(v->fd, SHUT_RDWR); }
void VXViewFree(VXView *v) {
    VXViewClose(v);
    pthread_join(v->thread, NULL);
    if (v->ssl != NULL) SSL_free(v->ssl);
    if (v->tls != NULL) SSL_CTX_free(v->tls);
    if (v->fd >= 0) close(v->fd);
    close(v->wake[0]); close(v->wake[1]);
    free(v->copy);
    if (v->zlib_on) inflateEnd(&v->zlib);
    if (v->zrle_on) inflateEnd(&v->zrle);
    for (int i = 0; i < 4; i++) if (v->tight_on[i]) inflateEnd(&v->tight[i]);
    memset_s(v->password, sizeof(v->password), 0, sizeof(v->password));
    free(v->pixels); free(v->scratch); free(v->plain);
    pthread_mutex_destroy(&v->picture);
    pthread_mutex_destroy(&v->line);
    free(v);
}
