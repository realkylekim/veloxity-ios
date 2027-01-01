#ifndef VX_DESK_H
#define VX_DESK_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* A Windows desktop over RDP, on top of FreeRDP (Apache-2.0). */
typedef struct VXDesk VXDesk;

/* One window of a RemoteApp session. Places are on the whole screen, without the invisible edge Windows adds. */
typedef struct {
    uint32_t id, owner;
    int x, y, width, height;
    const char *title;
    /* As CreateWindowEx takes them, and as ShowWindow does. */
    uint32_t style, extended, state;
} VXDeskWindow;

typedef struct {
    void *context;
    /* All of these arrive on the thread of the connection. */
    void (*ready)(void *context, int width, int height);
    void (*drew)(void *context, int x, int y, int width, int height);
    void (*sized)(void *context, int width, int height);
    /* `bgra` is NULL when the pointer is hidden. */
    void (*pointer)(void *context, const uint8_t *bgra, int width, int height, int x, int y);
    void (*copied)(void *context, const char *text);
    /* Returns 1 to go on. The fingerprint is SHA-256. */
    int (*trusts)(void *context, const char *host, int port, const char *name, const char *issuer, const char *fingerprint, int gateway);
    void (*reconnecting)(void *context, int attempt);
    /* These come only when `apps` was asked for. The pixels are BGRX, and gone when the call returns. */
    /* The server agreed. Without this it only has a desktop. */
    void (*apps)(void *context);
    void (*window)(void *context, const VXDeskWindow *window);
    void (*windowGone)(void *context, uint32_t id);
    void (*windowFront)(void *context, uint32_t id);
    void (*windowDrew)(void *context, uint32_t id, int x, int y, int width, int height, const uint8_t *pixels, int stride);
    /* The program behind it, like notepad.exe. */
    void (*windowProgram)(void *context, uint32_t id, const char *name);
    void (*windowIcon)(void *context, uint32_t id, const uint8_t *bgra, int width, int height);
    /* A program did not start. 3: the computer does not allow it. 5: there is none of that name. */
    void (*refused)(void *context, const char *program, int code);
    /* The last call. `code` is 0 when it was closed from here. */
    void (*ended)(void *context, unsigned code, const char *name, const char *text);
} VXDeskCalls;

typedef struct {
    const char *host, *user, *domain, *password;
    int port, width, height, scale;
    const char *gateway, *gatewayUser, *gatewayDomain, *gatewayPassword;
    int gatewayPort;
    int sound;
    const char *folder, *folderName;
    const char *settings;
    /* Windows by themselves (RemoteApp) instead of a desktop. */
    int apps;
} VXDeskOptions;

VXDesk *VXDeskOpen(const VXDeskOptions *options, VXDeskCalls calls);
/* The picture as BGRA. It must not be kept after `look` returned. */
void VXDeskLook(VXDesk *desk, void *context, void (*look)(void *context, const uint8_t *pixels, int width, int height, int stride));
/* `flags` as in [MS-RDPBCGR] 2.2.8.1.1.3.1.1.3. */
void VXDeskPoint(VXDesk *desk, uint16_t flags, uint16_t x, uint16_t y);
void VXDeskKey(VXDesk *desk, uint32_t scancode, int down);
void VXDeskLetter(VXDesk *desk, uint16_t utf16, int down);
void VXDeskCopy(VXDesk *desk, const char *text);
void VXDeskSize(VXDesk *desk, int width, int height, int scale);
/* With `apps`: starts a program, a path or "||" and the name it is published under. */
void VXDeskRun(VXDesk *desk, const char *program);
void VXDeskFront(VXDesk *desk, uint32_t id);
/* SC_CLOSE 0xF060, SC_MINIMIZE 0xF020, SC_MAXIMIZE 0xF030, SC_RESTORE 0xF120 */
void VXDeskCommand(VXDesk *desk, uint32_t id, uint16_t command);
void VXDeskPlace(VXDesk *desk, uint32_t id, int x, int y, int width, int height);
/* Sends the whole picture of a window again, from what is known here. */
void VXDeskAgain(VXDesk *desk, uint32_t id);
/* The server draws nothing for as long as nobody looks. */
void VXDeskRest(VXDesk *desk, int on);
/* Ends the connection; `ended` follows. */
void VXDeskClose(VXDesk *desk);
/* Waits for the thread and frees everything. Not from inside a call. */
void VXDeskFree(VXDesk *desk);
#ifdef __cplusplus
}
#endif
#endif
