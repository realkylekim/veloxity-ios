#ifndef VX_LINUX_H
#define VX_LINUX_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Alpine Linux on the device, on top of iSH (GPL-3.0). One kernel serves every machine; each machine has its own disk.
   Everything returns 0 or more when it worked and a negative Linux errno when it did not. */

/* Called on a thread of the guest when a process ended. `status` is a wait status. Must return at once. */
typedef void (*VXLinuxEnd)(void *context, int pid, int status);

/* Called when a program of a machine starts or stops to wait for TCP connections. `program` is its command line,
   cut at 400 bytes, arguments parted by spaces. Must return at once and may be called on any thread. */
typedef void (*VXLinuxDoor)(void *context, const char *name, int pid, int port, int open, const char *program);
/* From now on `heard` is told, and at once about every one that is open already. NULL ends it;
   after that returns it is never called again. */
int VXLinuxDoors(VXLinuxDoor heard, void *context);
/* Whether servers of a machine may be reached from other devices. Off until told otherwise, holds for servers started afterwards. */
int VXLinuxShare(const char *name, int on);

/* Unpacks a root file system (.tar.gz) into a new folder. `progress` gets 0...1 and stops the work when it returns 0. */
int VXLinuxImport(const char *archive, const char *folder, int (*progress)(void *, double), void *context, char *why, size_t room);
/* Packs a disk that is not in use into one file. */
int VXLinuxExport(const char *folder, const char *archive, int (*progress)(void *, double), void *context, char *why, size_t room);
/* Starts the kernel. `hub` is a folder of its own that is made when it is missing. Later calls do nothing. */
int VXLinuxStart(const char *hub, const char *sockets, const char *hostname);
int VXLinuxAttach(const char *folder, const char *name);
/* Fails with -16 while a process still uses the disk. */
int VXLinuxDetach(const char *name);
/* `argv` and `envp` are strings that each end with a zero byte, with one more zero at the end. With `rows` the process
   gets a terminal: `out` carries everything it draws, and `in` and `err` stay -1. Returns the process id. */
int VXLinuxRun(const char *name, const char *argv, int argc, const char *envp, const char *folder, int rows, int columns,
               int *in, int *out, int *err, VXLinuxEnd end, void *context);
int VXLinuxType(int pid, const void *bytes, size_t count);
int VXLinuxResize(int pid, int rows, int columns);
/* Reaches the process and everything it started in its group. */
int VXLinuxSignal(int pid, int signal);
/* What the machines cost. Numbers of bytes are of this moment; the others count from the start of the kernel. */
typedef struct {
    unsigned long long virtualBytes;   /* what programs asked for */
    unsigned long long residentBytes;  /* what is really in memory, a page that two share counted for both */
    unsigned long long usedBytes;      /* really used by programs, each page once; files that can be read again do not count */
    unsigned long long sharedBytes;    /* the part of it that several share */
    unsigned long long poolBytes;      /* small pages held together by the kernel */
    unsigned long long tableBytes;     /* page tables */
    unsigned long long codeBytes;      /* instructions taken apart so far */
    unsigned long long limitBytes;     /* 0 for none */
    unsigned long long blocks;         /* pieces of code taken apart */
    unsigned long long lookups, hits_; /* searches for a piece that left the fast path, and those that found it at once */
    unsigned long long dropped;        /* pieces thrown away because the program changed them */
    unsigned long long readBytes, writtenBytes; /* files */
    int programs;                      /* threads of guest programs that are there */
} VXLinuxFigures;
/* `name` may be NULL for all machines. The counters for code and files are always those of all of them. */
void VXLinuxMeasure(const char *name, VXLinuxFigures *out);
/* Gives memory back to the device while programs run. 1: what is free or can be made again. 2: also searches for pages that
   hold nothing but zeros, a part of them at each call. Returns the bytes. */
size_t VXLinuxTrim(int level);
/* The most memory guest programs may hold. Beyond it they are told that there is none left. 0 for no limit. */
void VXLinuxLimit(size_t bytes);
/* How much the work of guest programs matters: 2 somebody waits for it, 1 it may take its time, 0 only when nothing else is to do. */
void VXLinuxUrgency(int level);
/* Every program of a machine stands still where it is, or goes on. They get no signal and cannot tell. */
int VXLinuxHold(const char *name, int on);
/* Writes the addresses of the current network's name servers into a machine. */
int VXLinuxNames(const char *name);
#ifdef __cplusplus
}
#endif
#endif
