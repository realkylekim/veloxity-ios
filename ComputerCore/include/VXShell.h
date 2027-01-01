#ifndef VX_SHELL_H
#define VX_SHELL_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* SSH and SFTP, on top of russh (Apache-2.0). Every call here waits for its answer, so none belongs on the main thread.
   `why` is set to a text when something failed. Give every text back with VXShellDrop. */
typedef struct VXShell VXShell;
typedef struct {
    const char *host, *user, *password, *key, *passphrase;
    uint16_t port;
    uint32_t seconds;
} VXShellOptions;

/* `trusts` gets the kind of the server's key and its SHA-256 fingerprint and returns 1 to go on.
   `gone` comes once, when the connection is over. */
VXShell *VXShellOpen(const VXShellOptions *options, void *context, int (*trusts)(void *context, const char *kind, const char *fingerprint),
                     void (*gone)(void *context, const char *text), char **why);
void VXShellClose(VXShell *shell);
/* Milliseconds there and back, or -1. */
double VXShellPing(VXShell *shell);

/* Runs a command, or a login shell without one. With `rows` it gets a terminal. `came` gets stream 1 or 2; `ended` comes last,
   with the exit status, 128 and more for a signal, or -1 when the connection broke. Returns 0 when it did not start. */
uint64_t VXShellRun(VXShell *shell, const char *command, uint32_t rows, uint32_t columns, void *context,
                    void (*came)(void *context, int stream, const uint8_t *bytes, size_t count), void (*ended)(void *context, int status), char **why);
int VXShellWrite(VXShell *shell, uint64_t run, const uint8_t *bytes, size_t count);
int VXShellFinish(VXShell *shell, uint64_t run);
int VXShellResize(VXShell *shell, uint64_t run, uint32_t rows, uint32_t columns);
/* INT, TERM, KILL, HUP. Some servers ignore it. */
int VXShellSignal(VXShell *shell, uint64_t run, const char *signal);
void VXShellStop(VXShell *shell, uint64_t run);

/* A socket to a port that only the server can reach. */
int VXShellTunnel(VXShell *shell, const char *host, uint16_t port, char **why);

/* Lines of kind (d, f, l, o), size, time, mode and name, with tabs between and a zero byte after each. */
char *VXShellList(VXShell *shell, const char *path, size_t *count, char **why);
char *VXShellLook(VXShell *shell, const char *path, size_t *count, char **why);
char *VXShellPlace(VXShell *shell, const char *path, char **why);
int VXShellMakeFolder(VXShell *shell, const char *path, char **why);
int VXShellRename(VXShell *shell, const char *from, const char *to, char **why);
int VXShellRemove(VXShell *shell, const char *path, int folder, char **why);
/* Between a local file and the server. `moved` gets the bytes so far and returns 0 to stop. */
int VXShellFetch(VXShell *shell, const char *path, const char *local, uint64_t most, void *context, int (*moved)(void *context, uint64_t done, uint64_t all), char **why);
int VXShellSend(VXShell *shell, const char *local, const char *path, void *context, int (*moved)(void *context, uint64_t done, uint64_t all), char **why);

/* A new Ed25519 key: the private half as OpenSSH text, and the line for authorized_keys. */
char *VXShellMakeKey(const char *comment, char **open);
/* The line for authorized_keys of a key, or NULL when the passphrase is wrong or it is not a key. */
char *VXShellReadKey(const char *key, const char *passphrase);
void VXShellDrop(char *text);
#ifdef __cplusplus
}
#endif
#endif
