// Runs one command in a disk of the emulator, on the Mac that builds the image. Its input and output are ours.
//   host import <archive.tar.gz> <disk>
//   host run <disk> <command>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "VXLinux.h"
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t news = PTHREAD_COND_INITIALIZER; static int over = -1;
static void end(void *c, int pid, int status) { (void)c; (void)pid; pthread_mutex_lock(&lock); over = status; pthread_cond_signal(&news); pthread_mutex_unlock(&lock); }
struct pipe { int from, to; };
static void *carry(void *p) { struct pipe *w = p; char b[65536]; ssize_t n; while ((n = read(w->from, b, sizeof b)) > 0) for (ssize_t at = 0; at < n;) { ssize_t k = write(w->to, b + at, n - at); if (k <= 0) return NULL; at += k; } if (w->to > 2) close(w->to); return NULL; }
int main(int argc, char **v) {
    if (argc == 4 && !strcmp(v[1], "import")) { char why[300] = ""; int r = VXLinuxImport(v[2], v[3], NULL, NULL, why, sizeof why); if (r < 0) fprintf(stderr, "%s\n", why); return r < 0; }
    if (argc != 4 || strcmp(v[1], "run")) return 2;
    char hub[1024], sockets[64]; snprintf(hub, sizeof hub, "%s.hub", v[2]); snprintf(sockets, sizeof sockets, "/tmp/vxb%d", getpid());
    int r = VXLinuxStart(hub, sockets, "dot"); if (r < 0) { fprintf(stderr, "start %d\n", r); return 1; }
    if ((r = VXLinuxAttach(v[2], "image")) < 0) { fprintf(stderr, "attach %d\n", r); return 1; }
    VXLinuxNames("image");
    size_t n = strlen(v[3]); char *words = calloc(1, n + 32); memcpy(words, "/bin/sh\0-c\0", 11); memcpy(words + 11, v[3], n);
    static const char env[] = "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\0HOME=/root\0LANG=C.UTF-8\0SOURCE_DATE_EPOCH=1767225600\0";
    int in, out, err, pid = VXLinuxRun("image", words, 3, env, "/", 0, 0, &in, &out, &err, end, NULL);
    if (pid < 0) { fprintf(stderr, "run %d\n", pid); return 1; }
    pthread_t a, b, c; struct pipe i = {0, in}, o = {out, 1}, e = {err, 2};
    pthread_create(&a, NULL, carry, &i); pthread_create(&b, NULL, carry, &o); pthread_create(&c, NULL, carry, &e);
    pthread_mutex_lock(&lock); while (over == -1) pthread_cond_wait(&news, &lock); pthread_mutex_unlock(&lock);
    pthread_join(b, NULL); pthread_join(c, NULL);
    int status = over & 127 ? 128 + (over & 127) : over >> 8 & 255;
    // Everything that was written has to reach the disk before we go.
    for (int k = 0; k < 50 && VXLinuxDetach("image") == -16; k++) usleep(100000);
    return status;
}
