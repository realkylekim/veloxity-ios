// The door between the app and iSH's kernel. Linked with iSH and therefore under the GPL, version 3.
#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <netdb.h>
#include <pthread.h>
#include <resolv.h>
#include <signal.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/un.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include "kernel/calls.h"
#include "kernel/fs.h"
#include "kernel/init.h"
#include "kernel/task.h"
#include "fs/devices.h"
#include "fs/path.h"
#include "fs/real.h"
#include "fs/tty.h"
#include "kernel/memstat.h"
#include "asbestos/asbestos.h"
#include "VXLinux.h"

int vx_blank(const char *folder);
extern void (*exit_hook)(struct task *task, int code);
extern void (*die_handler)(const char *msg);
extern const char *sock_tmp_prefix, *uname_hostname_override;
struct seat { int pid; VXLinuxEnd end; void *context; struct tty *tty; int screen; };
#define SEATS 128
static struct seat seats[SEATS];
static pthread_mutex_t seats_lock = PTHREAD_MUTEX_INITIALIZER, door = PTHREAD_MUTEX_INITIALIZER;
static struct task *helper;
static bool started;

// Takes the place of a guest process for as long as the app itself has something to do in there.
static void enter(void) { pthread_mutex_lock(&door); current = helper; }
static int leave(int result) { current = NULL; pthread_mutex_unlock(&door); return result; }

static struct seat *seat_of(int pid) {
    for (int i = 0; i < SEATS; i++) if (seats[i].pid == pid) return &seats[i];
    return NULL;
}
static void process_ended(struct task *task, int code) {
    int pid = task->group->leader->pid;
    pthread_mutex_lock(&seats_lock);
    struct seat *seat = pid > 0 ? seat_of(pid) : NULL;
    VXLinuxEnd end = NULL;
    void *context = NULL;
    if (seat != NULL) { end = seat->end; context = seat->context; seat->end = NULL; if (seat->tty == NULL) seat->pid = 0; }
    pthread_mutex_unlock(&seats_lock);
    if (end != NULL) end(context, pid, task->group->doing_group_exit ? (int) task->group->group_exit_code : code);
}
static void guest_died(const char *why) { fprintf(stderr, "linux: %s\n", why); }

// MARK: TCP servers

// Numbers and names never change. A guest can read its own entry without entering the hub.
static struct machine { char name[65]; atomic_bool shared; } machines[257];
static bool sharing(unsigned number) { return atomic_load(&machines[number].shared); }

// Close can run under the file table lock, even after the original process is gone.
// Only the queue calls the app. It owns the copy from the last close until delivery.
static dispatch_queue_t deliveries;
static pthread_once_t deliveries_once = PTHREAD_ONCE_INIT;
static struct sock_listener *servers;
static struct observer { VXLinuxDoor heard; void *context; } observer;
static unsigned generation;

static void make_queue(void) {
    deliveries = dispatch_queue_create("chat.veloxity.linux.doors", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_set_specific(deliveries, &deliveries, &deliveries, NULL);
}
static void tell(struct sock_listener *server, int open) {
    if (observer.heard) observer.heard(observer.context, machines[server->machine].name,
        server->pid, server->port, open, server->program);
}
static void opened(void *item) {
    struct sock_listener *server = item;
    server->next = servers;
    servers = server;
    tell(server, 1);
}
static void closed(void *item) {
    struct sock_listener *server = item, **link = &servers;
    while (*link != server) link = &(*link)->next;
    *link = server->next;
    tell(server, 0);
    free(server);
}
static void changed(struct sock_listener *server, bool open) {
    dispatch_async_f(deliveries, server, open ? opened : closed);
}
static void subscribe(void *item) {
    observer = *(struct observer *) item;
    unsigned now = ++generation;
    if (observer.heard) for (struct sock_listener *s = servers; s && now == generation; s = s->next) tell(s, 1);
}
int VXLinuxDoors(VXLinuxDoor heard, void *context) {
    pthread_once(&deliveries_once, make_queue);
    struct observer next = {heard, context};
    // A listener may unsubscribe from its own callback, including during replay.
    if (dispatch_get_specific(&deliveries)) subscribe(&next);
    else dispatch_sync_f(deliveries, &next, subscribe);
    return 0;
}

// MARK: Terminals

static int screen_init(struct tty *tty) { tty->data = NULL; return 0; }
static int screen_write(struct tty *tty, const void *bytes, size_t count, bool UNUSED(blocking)) {
    int screen = (int) (intptr_t) tty->data - 1;
    size_t done = 0;
    while (screen >= 0 && done < count) {
        ssize_t n = write(screen, (const char *) bytes + done, count - done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return _EIO;
        done += (size_t) n;
    }
    return (int) count;
}
static void screen_cleanup(struct tty *tty) {
    int screen = (int) (intptr_t) tty->data - 1;
    pthread_mutex_lock(&seats_lock);
    for (int i = 0; i < SEATS; i++) if (seats[i].tty == tty) { seats[i].tty = NULL; if (seats[i].end == NULL) seats[i].pid = 0; }
    pthread_mutex_unlock(&seats_lock);
    if (screen >= 0) close(screen);
}
static const struct tty_driver_ops screen_ops = {.init = screen_init, .write = screen_write, .cleanup = screen_cleanup};
static struct tty_driver screen_driver = {.ops = &screen_ops};

static struct tty *hold(int pid) {
    lock(&ttys_lock);
    pthread_mutex_lock(&seats_lock);
    struct seat *seat = seat_of(pid);
    struct tty *tty = seat != NULL ? seat->tty : NULL;
    pthread_mutex_unlock(&seats_lock);
    if (tty != NULL) { lock(&tty->lock); tty->refcount++; unlock(&tty->lock); }
    unlock(&ttys_lock);
    return tty;
}
static void drop(struct tty *tty) { lock(&ttys_lock); tty_release(tty); unlock(&ttys_lock); }

int VXLinuxType(int pid, const void *bytes, size_t count) {
    if (!started) return _ESRCH;
    struct tty *tty = hold(pid);
    if (tty == NULL) return _ESRCH;
    current = helper;
    int result = (int) tty_input(tty, bytes, count, false);
    drop(tty);
    current = NULL;
    return result;
}
int VXLinuxResize(int pid, int rows, int columns) {
    if (!started) return _ESRCH;
    struct tty *tty = hold(pid);
    if (tty == NULL) return _ESRCH;
    current = helper;
    lock(&tty->lock);
    tty_set_winsize(tty, (struct winsize_) {.row = (word_t) rows, .col = (word_t) columns});
    unlock(&tty->lock);
    drop(tty);
    current = NULL;
    return 0;
}
int VXLinuxSignal(int pid, int sig) {
    if (!started) return _ESRCH;
    current = helper;
    int result = send_group_signal((dword_t) pid, sig, SIGINFO_NIL);
    current = NULL;
    return result;
}

// MARK: The kernel and its disks

// Process 1. It only buries the dead, and sleeps in between.
struct boot { const char *hub; int result; pthread_mutex_t lock; pthread_cond_t ready; bool done; };
static void *first_process(void *argument) {
    struct boot *boot = argument;
    char data[PATH_MAX];
    snprintf(data, sizeof(data), "%s/data", boot->hub);
    int err = mount_root(&fakefs, data);
    if (err >= 0) err = become_first_process();
    struct task *init = current;
    if (err >= 0) {
        current->thread = pthread_self();
        exit_hook = process_ended;
        pthread_once(&deliveries_once, make_queue);
        sock_share = sharing;
        sock_listener_hook = changed;
        die_handler = guest_died;
        generic_mkdirat(AT_PWD, "/m", 0755);
        err = become_new_init_child();
        current->thread = pthread_self();
        helper = current;
        current = init;
    }
    pthread_mutex_lock(&boot->lock);
    boot->result = err; boot->done = true;
    pthread_cond_signal(&boot->ready);
    pthread_mutex_unlock(&boot->lock);
    if (err < 0) return NULL;
    for (;;) init_reap();
}
// A file that is made shorter while a guest still has it open in memory leaves pages without anything behind them.
// Linux ends that guest process. Here the page reads as empty instead, so the app around it lives on.
static struct sigaction before;
static void nothing_there(int number, siginfo_t *info, void *context) {
    if (current != NULL && info->si_addr != NULL) {
        uintptr_t size = (uintptr_t) getpagesize(), page = (uintptr_t) info->si_addr & ~(size - 1);
        if (mmap((void *) page, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) != MAP_FAILED) return;
    }
    if (before.sa_flags & SA_SIGINFO && before.sa_sigaction != NULL) before.sa_sigaction(number, info, context);
    else if (before.sa_handler != SIG_DFL && before.sa_handler != SIG_IGN) before.sa_handler(number);
    else { signal(number, SIG_DFL); raise(number); }
}

int VXLinuxStart(const char *hub, const char *sockets, const char *hostname) {
    // A process number and a socket number follow, and all of it has to fit into sun_path.
    if (strlen(sockets) > sizeof(((struct sockaddr_un *) 0)->sun_path) - 18) return -ENAMETOOLONG;
    static pthread_mutex_t once = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&once);
    if (started) { pthread_mutex_unlock(&once); return 0; }
    struct sigaction act = {.sa_sigaction = nothing_there, .sa_flags = SA_SIGINFO | SA_ONSTACK};
    sigemptyset(&act.sa_mask);
    sigaction(SIGBUS, &act, &before);
    int err = vx_blank(hub);
    if (err >= 0) {
        sock_tmp_prefix = strdup(sockets);
        uname_hostname_override = strdup(hostname);
        struct boot boot = {.hub = hub, .lock = PTHREAD_MUTEX_INITIALIZER, .ready = PTHREAD_COND_INITIALIZER};
        pthread_t thread;
        pthread_create(&thread, NULL, first_process, &boot);
        pthread_detach(thread);
        pthread_mutex_lock(&boot.lock);
        while (!boot.done) pthread_cond_wait(&boot.ready, &boot.lock);
        pthread_mutex_unlock(&boot.lock);
        err = boot.result;
        started = err >= 0;
    }
    pthread_mutex_unlock(&once);
    return err;
}

static bool plain(const char *name) {
    size_t n = strlen(name);
    if (n == 0 || n > 64) return false;
    for (size_t i = 0; i < n; i++) if (!((name[i] >= 'a' && name[i] <= 'z') || (name[i] >= 'A' && name[i] <= 'Z') || (name[i] >= '0' && name[i] <= '9') || name[i] == '-')) return false;
    return true;
}
static int move_root(const char *point) {
    struct fd *root = generic_open(point, O_RDONLY_, 0);
    if (IS_ERR(root)) return (int) PTR_ERR(root);
    struct fd *old = current->fs->root;
    current->fs->root = root;
    fd_close(old);
    fs_chdir(current->fs, fd_retain(root));
    return 0;
}
// Every disk gets a number the first time it is seen; processes only meet others with the same one.
static unsigned number_of(const char *name) {
    static unsigned count;
    for (unsigned i = 1; i <= count; i++) if (strcmp(machines[i].name, name) == 0) return i;
    if (count == 256) return 0;
    strcpy(machines[++count].name, name);
    return count;
}
int VXLinuxShare(const char *name, int on) {
    if (!name || !plain(name)) return _EINVAL;
    pthread_mutex_lock(&door);
    unsigned number = number_of(name);
    if (number) atomic_store(&machines[number].shared, on != 0);
    pthread_mutex_unlock(&door);
    return number ? 0 : _EAGAIN;
}
void VXLinuxMeasure(const char *name, VXLinuxFigures *out) {
    memset(out, 0, sizeof(*out));
    unsigned number = 0;
    if (name != NULL) {
        if (!plain(name)) return;
        pthread_mutex_lock(&door); number = number_of(name); pthread_mutex_unlock(&door);
        if (number == 0) return;
    }
    if (!started) return;
    struct guest_memory_stats memory = guest_memory_stats(number);
    struct engine_counters engine;
    engine_counters(&engine);
    out->virtualBytes = memory.virtual_bytes; out->residentBytes = memory.resident_bytes; out->sharedBytes = memory.shared_bytes;
    out->poolBytes = memory.pool_frames * 4096ull; out->tableBytes = memory.page_table_bytes; out->codeBytes = memory.translated_bytes; out->limitBytes = memory.limit_bytes;
    out->blocks = engine.blocks_compiled; out->lookups = engine.cache_lookups; out->hits_ = engine.cache_hits; out->dropped = engine.invalidations;
    out->readBytes = atomic_load_explicit(&guest_files_read, memory_order_relaxed); out->writtenBytes = atomic_load_explicit(&guest_files_written, memory_order_relaxed);
    out->usedBytes = memory.backed_bytes;
    out->programs = task_count(number);
}
size_t VXLinuxTrim(int level) { return started ? guest_memory_trim(level) : 0; }
void VXLinuxLimit(size_t bytes) { guest_memory_limit(bytes); }
void VXLinuxUrgency(int level) { atomic_store_explicit(&task_urgency, level < 0 ? 0 : level > 2 ? 2 : level, memory_order_relaxed); }
int VXLinuxHold(const char *name, int on) {
    if (!name || !plain(name)) return _EINVAL;
    pthread_mutex_lock(&door);
    unsigned number = number_of(name);
    pthread_mutex_unlock(&door);
    if (number == 0) return _EAGAIN;
    task_hold(number, on != 0);
    return 0;
}
// The helper goes in for one piece of work and comes back to the hub.
static int inside(const char *name, int (*work)(void)) {
    char point[128];
    snprintf(point, sizeof(point), "/m/%s", name);
    struct fd *home = fd_retain(current->fs->root);
    int err = move_root(point);
    if (err >= 0) err = work();
    struct fd *old = current->fs->root;
    current->fs->root = home;
    fd_close(old);
    fs_chdir(current->fs, fd_retain(home));
    return err;
}
static int write_names(void) {
    struct __res_state state = {0};
    if (res_ninit(&state) != 0) return _EIO;
    char text[2048] = "";
    union res_sockaddr_union servers[NI_MAXSERV];
    int found = res_getservers(&state, servers, NI_MAXSERV);
    for (int i = 0; i < found; i++) {
        if (servers[i].sin.sin_len == 0) continue;
        char address[NI_MAXHOST];
        if (getnameinfo((struct sockaddr *) &servers[i].sin, servers[i].sin.sin_len, address, sizeof(address), NULL, 0, NI_NUMERICHOST) != 0) continue;
        size_t used = strlen(text);
        snprintf(text + used, sizeof(text) - used, "nameserver %s\n", address);
    }
    res_ndestroy(&state);
    if (text[0] == '\0') return 0;
    struct fd *file = generic_open("/etc/resolv.conf", O_WRONLY_ | O_CREAT_ | O_TRUNC_, 0644);
    if (IS_ERR(file)) return (int) PTR_ERR(file);
    file->ops->write(file, text, strlen(text));
    fd_close(file);
    return 0;
}
static int furnish(void) {
    generic_mkdirat(AT_PWD, "/dev", 0755);
    generic_mkdirat(AT_PWD, "/dev/shm", 01777);
    generic_mkdirat(AT_PWD, "/proc", 0555);
    generic_mkdirat(AT_PWD, "/tmp", 01777);
    generic_setattrat(AT_PWD, "/", (struct attr) {.type = attr_mode, .mode = 0755}, false);
    create_some_device_nodes();
    write_names();
    return 0;
}
static int unmount(const char *point) { lock(&mounts_lock); int err = do_umount(point); unlock(&mounts_lock); return err; }
static int mount_at(const struct fs_ops *fs, const char *source, const char *point) { lock(&mounts_lock); int err = do_mount(fs, source, point, "", 0); unlock(&mounts_lock); return err; }

int VXLinuxAttach(const char *folder, const char *name) {
    if (!started) return _EINVAL;
    if (!plain(name)) return _EINVAL;
    char point[128], inner[160], data[PATH_MAX], real[PATH_MAX];
    snprintf(point, sizeof(point), "/m/%s", name);
    snprintf(data, sizeof(data), "%s/data", folder);
    if (realpath(data, real) == NULL) return _ENOENT;
    enter();
    int err = generic_mkdirat(AT_PWD, point, 0755);
    if (err < 0 && err != _EEXIST) return leave(err);
    err = mount_at(&fakefs, real, point);
    if (err < 0) return leave(err);
    err = inside(name, furnish);
    snprintf(inner, sizeof(inner), "%s/proc", point);
    if (err >= 0) err = mount_at(&procfs, "proc", inner);
    snprintf(inner, sizeof(inner), "%s/dev/pts", point);
    if (err >= 0) err = mount_at(&devptsfs, "devpts", inner);
    return leave(err);
}
int VXLinuxDetach(const char *name) {
    if (!started || !plain(name)) return _EINVAL;
    char point[128], inner[160];
    snprintf(point, sizeof(point), "/m/%s", name);
    enter();
    int err = 0;
    snprintf(inner, sizeof(inner), "%s/dev/pts", point);
    if ((err = unmount(inner)) == _EBUSY) return leave(err);
    snprintf(inner, sizeof(inner), "%s/proc", point);
    if ((err = unmount(inner)) == _EBUSY) return leave(err);
    return leave(unmount(point));
}
int VXLinuxNames(const char *name) {
    if (!started || !plain(name)) return _EINVAL;
    enter();
    return leave(inside(name, write_names));
}

// MARK: Processes

struct launch {
    const char *name, *argv, *envp, *folder;
    int argc, rows, columns, in, out, err;
    VXLinuxEnd end; void *context;
    int result; bool done; pthread_mutex_t lock; pthread_cond_t ready;
};
static struct fd *adopt(int number) {
    struct fd *fd = adhoc_fd_create(&realfs_fdops);
    if (fd == NULL) return NULL;
    // programs look at what kind of thing they write to: Node.js writes nothing at all to an unknown one
    fd->stat.mode = S_IFIFO | 0600;
    fd->real_fd = number;
    fd->dir = NULL;
    return fd;
}
static int prepare(struct launch *it) {
    char point[128];
    snprintf(point, sizeof(point), "/m/%s", it->name);
    int err = move_root(point);
    if (err < 0) return err;
    if ((current->machine = number_of(it->name)) == 0) return _EAGAIN;
    if (it->folder != NULL && it->folder[0] != '\0') {
        struct fd *folder = generic_open(it->folder, O_RDONLY_ | O_DIRECTORY_, 0);
        if (IS_ERR(folder)) return (int) PTR_ERR(folder);
        fs_chdir(current->fs, folder);
    }
    struct tty *tty = NULL;
    if (it->rows > 0) {
        tty = pty_open_fake(&screen_driver);
        if (IS_ERR(tty)) return (int) PTR_ERR(tty);
        tty->data = (void *) (intptr_t) (it->out + 1);
        it->out = -1;
        lock(&tty->lock);
        tty_set_winsize(tty, (struct winsize_) {.row = (word_t) it->rows, .col = (word_t) it->columns});
        unlock(&tty->lock);
        char file[32];
        snprintf(file, sizeof(file), "/dev/pts/%d", tty->num);
        err = create_stdio(file, TTY_PSEUDO_SLAVE_MAJOR, tty->num);
        if (err < 0) { drop(tty); return err; }
    } else {
        int *ends[3] = {&it->in, &it->out, &it->err};
        for (int i = 0; i < 3; i++) {
            struct fd *fd = adopt(*ends[i]);
            if (fd == NULL) return _ENOMEM;
            current->files->files[i] = fd;
            *ends[i] = -1;
        }
    }
    err = do_execve(it->argv, (size_t) it->argc, it->argv, it->envp);
    if (err >= 0) {
        // Known before it runs, so that even the shortest life is noticed.
        pthread_mutex_lock(&seats_lock);
        struct seat *seat = seat_of(0);
        if (seat == NULL) err = _EAGAIN;
        else *seat = (struct seat) {.pid = current->pid, .end = it->end, .context = it->context, .tty = tty};
        pthread_mutex_unlock(&seats_lock);
    }
    if (tty != NULL) drop(tty);
    return err;
}
static void *launch(void *argument) {
    struct launch *it = argument;
    int err = become_new_init_child();
    bool made = err >= 0;
    if (made) err = prepare(it);
    int pid = made ? current->pid : 0;
    if (err >= 0) task_start(current);
    int left[3] = {it->in, it->out, it->err};
    for (int i = 0; i < 3; i++) if (left[i] >= 0) close(left[i]);
    pthread_mutex_lock(&it->lock);
    it->result = err < 0 ? err : pid; it->done = true;
    pthread_cond_signal(&it->ready);
    pthread_mutex_unlock(&it->lock);
    // A process that never ran still has to leave properly.
    if (err < 0 && made) { current->thread = pthread_self(); do_exit(127 << 8); }
    current = NULL;
    return NULL;
}
int VXLinuxRun(const char *name, const char *argv, int argc, const char *envp, const char *folder, int rows, int columns,
               int *in, int *out, int *err, VXLinuxEnd end, void *context) {
    *in = *out = *err = -1;
    if (!started || !plain(name) || argc < 1) return _EINVAL;
    int pipes[3][2] = {{-1, -1}, {-1, -1}, {-1, -1}};
    for (int i = rows > 0 ? 1 : 0; i < (rows > 0 ? 2 : 3); i++) if (pipe(pipes[i]) != 0) {
        for (int k = 0; k < 3; k++) for (int j = 0; j < 2; j++) if (pipes[k][j] >= 0) close(pipes[k][j]);
        return _EMFILE;
    }
    struct launch it = {.name = name, .argv = argv, .argc = argc, .envp = envp, .folder = folder, .rows = rows, .columns = columns,
        .in = pipes[0][0], .out = pipes[1][1], .err = pipes[2][1], .end = end, .context = context,
        .lock = PTHREAD_MUTEX_INITIALIZER, .ready = PTHREAD_COND_INITIALIZER};
    pthread_mutex_lock(&door);
    pthread_t thread;
    pthread_create(&thread, NULL, launch, &it);
    pthread_detach(thread);
    pthread_mutex_lock(&it.lock);
    while (!it.done) pthread_cond_wait(&it.ready, &it.lock);
    pthread_mutex_unlock(&it.lock);
    pthread_mutex_unlock(&door);
    if (it.result < 0) {
        if (pipes[0][1] >= 0) close(pipes[0][1]);
        if (pipes[1][0] >= 0) close(pipes[1][0]);
        if (pipes[2][0] >= 0) close(pipes[2][0]);
        return it.result;
    }
    *in = pipes[0][1]; *out = pipes[1][0]; *err = pipes[2][0];
    return it.result;
}
