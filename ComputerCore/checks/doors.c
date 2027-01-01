// A Mac host for one guest program. Standard output is reserved for the events being checked.
#include <assert.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "VXLinux.h"

static int done[2];
static void end(void *context, int pid, int status) {
    assert(write(done[1], &status, sizeof(status)) == sizeof(status));
}
static void heard(void *context, const char *name, int pid, int port, int open, const char *program) {
    char hex[801] = "";
    size_t n = strlen(program);
    assert(n <= 400);
    for (size_t i = 0; i < n; i++) sprintf(hex + 2*i, "%02x", (unsigned char) program[i]);
    printf("%s %d %s %d %d %s\n", (char *) context, open, name, pid, port, hex);
}
int main(int argc, char **argv) {
    assert(argc >= 4 && pipe(done) == 0);
    setbuf(stdout, NULL);
    alarm(90);
    char hub[1024], sockets[1024], words[8192] = "";
    snprintf(hub, sizeof hub, "%s.hub", argv[1]);
    snprintf(sockets, sizeof sockets, "%s.sock", argv[1]);
    assert(VXLinuxStart(hub, sockets, "dot") == 0);
    assert(VXLinuxAttach(argv[1], "guest-1") == 0);
    assert(VXLinuxShare("other", 1) == 0);
    if (atoi(argv[2])) assert(VXLinuxShare("guest-1", 1) == 0);
    assert(VXLinuxDoors(heard, "first") == 0);
    size_t n = 0;
    for (int i = 3; i < argc; i++) {
        assert(n + strlen(argv[i]) + 2 <= sizeof words);
        strcpy(words + n, argv[i]);
        n += strlen(argv[i]) + 1;
    }
    int in, out, err, status = -1;
    int pid = VXLinuxRun("guest-1", words, argc - 3, "PATH=/usr/bin:/bin\0HOME=/root\0", "/tmp",
        0, 0, &in, &out, &err, end, NULL);
    assert(pid > 0);
    printf("pid %d\n", pid);

    struct pollfd f[] = {{0, POLLIN}, {out, POLLIN}, {err, POLLIN}, {done[0], POLLIN}};
    while (status < 0 || f[1].fd >= 0 || f[2].fd >= 0) {
        assert(poll(f, 4, -1) > 0);
        for (int i = 1; i <= 2; i++) if (f[i].revents) {
            char buf[4096];
            ssize_t count = read(f[i].fd, buf, sizeof buf);
            if (i == 1 && count == 1 && buf[0] == '!') puts("ready");
            else if (count > 0) write(2, buf, count);
            else { close(f[i].fd); f[i].fd = -1; }
        }
        if (f[3].revents) {
            assert(read(done[0], &status, sizeof status) == sizeof status);
            f[3].fd = -1;
        }
        if (f[0].revents) {
            char command;
            if (read(0, &command, 1) != 1) return 2;
            switch (command) {
                case 'k': assert(VXLinuxSignal(pid, 9) == 0); break;
                case 'r': assert(VXLinuxDoors(heard, "second") == 0); puts("replayed"); break;
                case 'u': assert(VXLinuxDoors(NULL, NULL) == 0); puts("stopped"); break;
                case 's': assert(VXLinuxShare("guest-1", !atoi(argv[2])) == 0); puts("changed"); break;
                case 'c': assert(write(in, "\n", 1) == 1); break;
                default: abort();
            }
        }
    }
    VXLinuxDoors(NULL, NULL);
    printf("exit %d\n", status);
    return 0;
}
