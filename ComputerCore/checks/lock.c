// The lock of an address space, under many threads that take signals the whole time. With pthread_rwlock this stands still
// on Darwin after a few thousand turns. ./lock.sh [seconds]
#include "util/sync.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
int current_pid(void) { return 1; }
struct task; __thread struct task *current;
static wrlock_t L;
static _Atomic long turns[8], wrong;
static atomic_int inside;
static void heard(int s) { (void)s; }
static void spin(unsigned k) { for (volatile unsigned i = 0; i < k; i++) {} }
static void alone(unsigned k) { if (atomic_fetch_add(&inside, 1000)) wrong++; spin(k); atomic_fetch_sub(&inside, 1000); write_wrunlock(&L); }
static void *work(void *a) {
    long me = (long) a; unsigned r = (unsigned) me * 7919 + 1;
    for (;;) {
        r = r * 1103515245 + 12345; unsigned k = r >> 16;
        if (me == 7 && k % 8 == 0) { if (try_write_wrlock(&L)) alone(0); }
        else if (me < 2 && k % 4 == 0) { write_wrlock(&L); alone(k % 60); }
        else if (me != 6 || k % 8 || try_read_wrlock(&L)) {
            if (me != 6 || k % 8) read_wrlock(&L);
            if (atomic_fetch_add(&inside, 1) >= 1000) wrong++;
            spin(k % 90); atomic_fetch_sub(&inside, 1); read_wrunlock(&L);
        }
        turns[me]++; if (k % 64 == 0) usleep(1);
    }
    return NULL;
}
int main(int c, char **v) {
    int seconds = c > 1 ? atoi(v[1]) : 10, still = 0; long last = -1, least = 0;
    struct sigaction s = {.sa_handler = heard}; sigaction(SIGUSR1, &s, NULL); wrlock_init(&L);
    pthread_t t[8]; for (long i = 0; i < 8; i++) pthread_create(&t[i], NULL, work, (void *) i);
    for (time_t end = time(NULL) + seconds; time(NULL) < end;) {
        for (int i = 0; i < 200; i++) { for (int k = 0; k < 8; k++) pthread_kill(t[k], SIGUSR1); usleep(500); }
        long all = 0; least = turns[0]; for (int i = 0; i < 8; i++) { all += turns[i]; if (turns[i] < least) least = turns[i]; }
        if (all != last) still = 0; else if (++still > 15) { printf("lock: stands still after %ld turns\n", all); fflush(stdout); _exit(2); }
        last = all;
    }
    printf("lock: %ld turns, the slowest thread %ld, %ld wrong\n", last, least, wrong); fflush(stdout); _exit(wrong != 0 || !least);
}
