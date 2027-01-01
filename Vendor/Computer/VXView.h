#ifndef VX_VIEW_H
#define VX_VIEW_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/* A screen over VNC (RFB 3.3 to 3.8). Written for this app; no VNC library is inside. */
typedef struct VXView VXView;

typedef struct {
    void *context;
    /* All of these arrive on the thread of the connection. `guard` is 0 when anyone on the way could read along,
       1 when only the password was protected, 2 when everything is encrypted. */
    void (*ready)(void *context, int width, int height, const char *name, int guard);
    void (*drew)(void *context, int x, int y, int width, int height);
    void (*sized)(void *context, int width, int height);
    void (*pointer)(void *context, const uint8_t *bgra, int width, int height, int x, int y);
    void (*copied)(void *context, const char *text);
    /* For servers with a certificate. SHA-256. Returns 1 to go on. */
    int (*trusts)(void *context, const char *name, const char *issuer, const char *fingerprint);
    /* The last call. `why` is empty when it was closed from here, or: reach, auth, refused, trust, kind, lost, and a detail after a colon. */
    void (*ended)(void *context, const char *why);
} VXViewCalls;

/* With `socket` 0 or more, that connection is used (a tunnel) and is closed at the end. */
VXView *VXViewOpen(const char *host, int port, int socket, const char *user, const char *password, VXViewCalls calls);
void VXViewLook(VXView *view, void *context, void (*look)(void *context, const uint8_t *pixels, int width, int height, int stride));
/* `buttons`: 1 left, 2 middle, 4 right, 8 wheel up, 16 wheel down, 32 left, 64 right. */
void VXViewPoint(VXView *view, uint8_t buttons, uint16_t x, uint16_t y);
/* An X11 keysym. */
void VXViewKey(VXView *view, uint32_t keysym, int down);
void VXViewCopy(VXView *view, const char *text);
/* Only some servers can. Returns 0 when this one cannot. */
int VXViewSize(VXView *view, int width, int height);
/* The least time between two pictures. 0 asks for none until it is raised again. */
void VXViewPace(VXView *view, int milliseconds);
/* Bytes that arrived since the start. */
uint64_t VXViewArrived(VXView *view);
void VXViewClose(VXView *view);
void VXViewFree(VXView *view);
#ifdef __cplusplus
}
#endif
#endif
