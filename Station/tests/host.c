// The station's own code on this machine, with a door on localhost: a bench on which the app is tested against the real
// core. It has no radio and is never part of the app. host <folder> <port> [port of a neighbour …]
#include "../core/sm.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static sm_station station; static int port, near[6], nears, air = -1; static bool leave;
static char other[32]; static FILE *image;
static uint64_t now(void *c) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static size_t load(void *c, const char *n, void *o, size_t cap) { char p[40]; snprintf(p, 40, "slot-%s", n); FILE *f = fopen(p, "rb"); if (!f) return 0; size_t m = fread(o, 1, cap, f); fclose(f); return m; }
static bool save(void *c, const char *n, const void *d, size_t m) { char p[40]; snprintf(p, 40, "slot-%s", n); FILE *f = fopen(p, "wb"); if (!f) return false; bool ok = fwrite(d, 1, m, f) == m; fclose(f); return ok; }
static void erase(void *c) { if (system("rm -f slot-*")) {} }
static void space(void *c, uint64_t *t, uint64_t *f) { *t = 8000000; uint64_t used = station.mail_bytes + station.shelf_bytes; *f = *t > used ? *t - used : 0; }
static void heap(void *c, uint32_t *f, uint32_t *l) { *f = *l = 0; }
typedef struct { int s; uint8_t *in; size_t n; sm_session line; uint64_t since; } Line;
static Line lines[8];
static int clients(void *c, sm_client *o, int cap) { int n = 0; for (int i = 0; i < 8 && n < cap; i++) if (lines[i].s > 0) { memset(o + n, 0, sizeof *o); o[n].id[5] = i; o[n].over = 1; o[n].seconds = (now(NULL) - lines[i].since) / 1000; n++; } return n; }
static void power(void *c, sm_power *p) { p->known = false; }
static bool warmth(void *c, float *w) { return false; }
static const char *woke(void *c) { return "power"; }
static void apply(void *c, const sm_config *g) {}
static bool radio(void *c, const uint8_t *d, size_t n) { for (int i = 0; i < nears; i++) { struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons(near[i]), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)}; sendto(air, d, n, 0, (void *)&to, sizeof to); } return true; }
static bool fw_begin(void *c, uint32_t n) { if (image) fclose(image); image = fopen("firmware", "wb"); return image; }
static bool fw_write(void *c, uint32_t at, const uint8_t *d, size_t n) { fseek(image, at, SEEK_SET); return fwrite(d, 1, n, image) == n; }
static bool fw_end(void *c, bool good) { if (image) fclose(image); image = NULL; if (good) strcpy(other, "written"); return good; }
static void slots(void *c, sm_slots *s) { memset(s, 0, sizeof *s); strcpy(s->running, "bench"); s->build = 1; strcpy(s->other, other); }
static bool back(void *c) { return false; }
static void restart(void *c) { leave = true; }
static void blink(void *c) { puts("BLINK"); fflush(stdout); }
static void end(Line *l) { sm_session_end(&station, &l->line); close(l->s); free(l->in); memset(l, 0, sizeof *l); }
static bool all(int s, const uint8_t *d, size_t n) { while (n) { ssize_t m = write(s, d, n); if (m < 0 && errno == EAGAIN) { poll(&(struct pollfd){s, POLLOUT, 0}, 1, 1000); continue; } if (m <= 0) return false; d += m; n -= m; } return true; }

int main(int argc, char **argv) {
    const pid_t parent = getppid();
    if (argc < 3 || chdir(argv[1]) || !sm_crypto_start()) return 1; port = atoi(argv[2]); for (int i = 3; i < argc && nears < 6; i++) near[nears++] = atoi(argv[i]);
    signal(SIGPIPE, SIG_IGN); mkdir("files", 0755);
    struct sockaddr_in at = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)}; int door = socket(AF_INET, SOCK_STREAM, 0), yes = 1; setsockopt(door, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
    air = socket(AF_INET, SOCK_DGRAM, 0); fcntl(air, F_SETFL, O_NONBLOCK); if (bind(door, (void *)&at, sizeof at) || listen(door, 8) || bind(air, (void *)&at, sizeof at)) return 2;
    sm_board b = {.chip = "esp32s3", .model = "bench on a computer", .version = "bench", .build = 1, .radios = 7, .folder = "files", .letters = 64, .files = 32, .now = now, .load = load, .save = save, .erase = erase, .space = space, .heap = heap, .clients = clients, .power = power, .warmth = warmth, .woke = woke, .apply = apply, .radio = radio, .fw_begin = fw_begin, .fw_write = fw_write, .fw_end = fw_end, .slots = slots, .go_back = back, .restart = restart, .blink = blink};
    for (;;) {
        if (!sm_start(&station, &b)) return 3; printf("READY %s\n", sm_claimed(&station) ? "-" : station.code); fflush(stdout); leave = false;
        while (!leave) {
            // XCTest can exit before it gets to terminate its child.
            if (getppid() != parent) return 0;
            struct pollfd p[10] = {{door, POLLIN, 0}, {air, POLLIN, 0}}; for (int i = 0; i < 8; i++) p[i + 2] = (struct pollfd){lines[i].s > 0 ? lines[i].s : -1, POLLIN, 0}; poll(p, 10, 10); sm_tick(&station);
            if (p[1].revents) { uint8_t d[1500]; ssize_t n; while ((n = recv(air, d, sizeof d, 0)) > 0) sm_air(&station, d, n, -52); }
            if (p[0].revents) { int s = accept(door, NULL, NULL), i = 0; while (i < 8 && lines[i].s > 0) i++; if (s < 0) continue; if (i == 8) { close(s); continue; } fcntl(s, F_SETFL, O_NONBLOCK); lines[i] = (Line){.s = s, .in = malloc(SM_FRAME + 4), .since = now(NULL)}; sm_session_start(&lines[i].line); }
            for (int i = 0; i < 8; i++) if (lines[i].s > 0 && p[i + 2].fd == lines[i].s && p[i + 2].revents) {
                Line *l = lines + i; size_t want = l->n < 4 ? 4 : 4 + ((size_t)l->in[0] << 24 | l->in[1] << 16 | l->in[2] << 8 | l->in[3]); if (want <= 4 && l->n >= 4) { end(l); continue; } if (want > SM_FRAME + 4) { end(l); continue; }
                ssize_t m = read(l->s, l->in + l->n, want - l->n); if (m <= 0) { end(l); continue; } l->n += m; if (l->n < 5 || l->n < want) continue;
                static uint8_t out[SM_FRAME + 4]; size_t n = sm_take(&station, &l->line, l->in + 4, want - 4, out + 4, SM_FRAME); l->n = 0; if (!n) { end(l); continue; } out[0] = n >> 24; out[1] = n >> 16; out[2] = n >> 8; out[3] = n; if (!all(l->s, out, n + 4)) end(l);
            }
        }
        for (int i = 0; i < 8; i++) if (lines[i].s > 0) end(lines + i); sm_stop(&station);
    }
}
