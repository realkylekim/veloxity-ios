// The door between the app and FreeRDP.
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <winpr/clipboard.h>
#include <winpr/string.h>
#include <winpr/synch.h>
#include <freerdp/freerdp.h>
#include <freerdp/error.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/channels/channels.h>
#include <freerdp/channels/cliprdr.h>
#include <freerdp/channels/disp.h>
#include <freerdp/client.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/client/disp.h>
#include <freerdp/client/rail.h>
#include <freerdp/client/rdpgfx.h>
#include <freerdp/gdi/gfx.h>
#include <freerdp/rail.h>
#include <freerdp/window.h>
#include <freerdp/codec/color.h>
#include "VXDesk.h"

enum { AT, KEY, LETTER, COPY, RESIZE, RUN, FRONT, COMMAND, PLACE, AGAIN, REST };
struct input { int kind; uint32_t a; int x, y, z, w; char *text; struct input *next; };

/* What is known about a window. An order only brings what changed. */
struct window {
    VXDeskWindow is;
    int left, top, right, bottom;  // the edge that can be grabbed but not seen
    bool surfaced;
    int icon;
    struct window *next;
};
struct icon { UINT32 cache, entry; int width, height; BYTE *pixels; struct icon *next; };

typedef struct { rdpClientContext common; VXDesk *desk; } deskContext;
typedef struct { rdpPointer pointer; BYTE *pixels; } deskPointer;

struct VXDesk {
    VXDeskCalls calls;
    rdpContext *context;
    pthread_t thread;
    pthread_mutex_t picture, queue;
    HANDLE wake;
    struct input *first, *last;
    CliprdrClientContext *clip;
    DispClientContext *disp;
    char *text;
    bool closing, connected, disp_ready;
    int want_w, want_h, want_s;
    bool apps, apps_ready;
    RailClientContext *rail;
    struct window *windows;
    struct icon *icons;
    char *waiting[8];
};
static VXDesk *desk_of(rdpContext *context) { return ((deskContext *) context)->desk; }

// MARK: Windows by themselves ([MS-RDPERP])

static struct window *window_of(VXDesk *desk, UINT64 id) {
    struct window *one = desk->windows;
    while (one != NULL && one->is.id != id) one = one->next;
    return one;
}
/* The part of a window that lies at x, y within a larger picture. */
static void window_part(VXDesk *desk, struct window *one, const BYTE *pixels, int stride, int x, int y, int w, int h) {
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > one->is.width) w = one->is.width - x;
    if (y + h > one->is.height) h = one->is.height - y;
    if (w > 0 && h > 0) desk->calls.windowDrew(desk->calls.context, one->is.id, x, y, w, h, pixels + (size_t) y * (size_t) stride + (size_t) x * 4, stride);
}
/* Windows 8 and later give every window a surface of its own, also where another one covers it. */
static UINT window_surface(RdpgfxClientContext *gfx, gdiGfxSurface *surface) {
    VXDesk *desk = desk_of(((rdpGdi *) gfx->custom)->context);
    struct window *one = window_of(desk, surface->windowId);
    if (one != NULL) {
        if (!one->surfaced) { one->surfaced = true; window_part(desk, one, surface->data, (int) surface->scanline, 0, 0, (int) surface->mappedWidth, (int) surface->mappedHeight); }
        else {
            UINT32 count = 0;
            const RECTANGLE_16 *parts = region16_rects(&surface->invalidRegion, &count);
            for (UINT32 i = 0; i < count; i++) {
                int right = parts[i].right < surface->mappedWidth ? parts[i].right : (int) surface->mappedWidth, bottom = parts[i].bottom < surface->mappedHeight ? parts[i].bottom : (int) surface->mappedHeight;
                window_part(desk, one, surface->data, (int) surface->scanline, parts[i].left, parts[i].top, right - parts[i].left, bottom - parts[i].top);
            }
        }
    }
    region16_clear(&surface->invalidRegion);
    return CHANNEL_RC_OK;
}
/* Older ones draw all windows onto one picture, and say which part belongs to which. */
static void windows_from_screen(VXDesk *desk, int x, int y, int w, int h) {
    rdpGdi *gdi = desk->context->gdi;
    for (struct window *one = desk->windows; one != NULL; one = one->next) {
        if (one->surfaced || one->is.state == 0 || one->is.state == 2) continue;
        int left = MAX(MAX(x, one->is.x), 0), top = MAX(MAX(y, one->is.y), 0), right = MIN(MIN(x + w, one->is.x + one->is.width), gdi->width), bottom = MIN(MIN(y + h, one->is.y + one->is.height), gdi->height);
        if (right > left && bottom > top) desk->calls.windowDrew(desk->calls.context, one->is.id, left - one->is.x, top - one->is.y, right - left, bottom - top, gdi->primary_buffer + (size_t) top * gdi->stride + (size_t) left * 4, (int) gdi->stride);
    }
}
static void window_again(VXDesk *desk, UINT32 id) {
    struct window *one = window_of(desk, id);
    rdpGdi *gdi = desk->context->gdi;
    if (one == NULL || gdi == NULL) return;
    RdpgfxClientContext *gfx = gdi->gfx;
    if (!one->surfaced || gfx == NULL) { windows_from_screen(desk, one->is.x, one->is.y, one->is.width, one->is.height); return; }
    UINT16 *ids = NULL, count = 0;
    EnterCriticalSection(&gfx->mux);
    if (gfx->GetSurfaceIds(gfx, &ids, &count) == CHANNEL_RC_OK) for (UINT16 i = 0; i < count; i++) {
        gdiGfxSurface *surface = gfx->GetSurfaceData(gfx, ids[i]);
        if (surface != NULL && surface->windowMapped && surface->windowId == id) window_part(desk, one, surface->data, (int) surface->scanline, 0, 0, (int) surface->mappedWidth, (int) surface->mappedHeight);
    }
    free(ids);
    LeaveCriticalSection(&gfx->mux);
}
static BOOL window_order(rdpContext *context, const WINDOW_ORDER_INFO *info, const WINDOW_STATE_ORDER *state) {
    VXDesk *desk = desk_of(context);
    const UINT32 has = info->fieldFlags;
    struct window *one = window_of(desk, info->windowId);
    if (one == NULL) {
        // A change to a window that was never made is of no use.
        if ((has & WINDOW_ORDER_STATE_NEW) == 0) return TRUE;
        one = calloc(1, sizeof(*one));
        if (one == NULL) return FALSE;
        one->is.id = info->windowId; one->is.state = 5;
        one->next = desk->windows; desk->windows = one;
    }
    if ((has & WINDOW_ORDER_STATE_NEW) && desk->rail != NULL) { RAIL_GET_APPID_REQ_ORDER ask = {.windowId = info->windowId}; (void) desk->rail->ClientGetAppIdRequest(desk->rail, &ask); }
    const int w = one->is.width, h = one->is.height;
    if (has & WINDOW_ORDER_FIELD_OWNER) one->is.owner = state->ownerWindowId;
    if (has & WINDOW_ORDER_FIELD_STYLE) { one->is.style = state->style; one->is.extended = state->extendedStyle; }
    if (has & WINDOW_ORDER_FIELD_SHOW) one->is.state = state->showState;
    if (has & WINDOW_ORDER_FIELD_WND_OFFSET) { one->is.x = state->windowOffsetX; one->is.y = state->windowOffsetY; }
    if (has & WINDOW_ORDER_FIELD_WND_SIZE) { one->is.width = (int) MIN(state->windowWidth, 16384u); one->is.height = (int) MIN(state->windowHeight, 16384u); }
    if (has & WINDOW_ORDER_FIELD_RESIZE_MARGIN_X) { one->left = (int) state->resizeMarginLeft; one->right = (int) state->resizeMarginRight; }
    if (has & WINDOW_ORDER_FIELD_RESIZE_MARGIN_Y) { one->top = (int) state->resizeMarginTop; one->bottom = (int) state->resizeMarginBottom; }
    if (has & WINDOW_ORDER_FIELD_TITLE) { free((char *) one->is.title); one->is.title = rail_string_to_utf8_string(&state->titleInfo); }
    desk->calls.window(desk->calls.context, &one->is);
    if (w != one->is.width || h != one->is.height) window_again(desk, one->is.id);
    return TRUE;
}
static BOOL window_gone(rdpContext *context, const WINDOW_ORDER_INFO *info) {
    VXDesk *desk = desk_of(context);
    for (struct window **at = &desk->windows; *at != NULL; at = &(*at)->next) if ((*at)->is.id == info->windowId) {
        struct window *one = *at;
        *at = one->next;
        free((char *) one->is.title);
        free(one);
        desk->calls.windowGone(desk->calls.context, info->windowId);
        break;
    }
    return TRUE;
}
static void icon_show(VXDesk *desk, UINT32 id, const struct icon *icon) {
    struct window *one = window_of(desk, id);
    // The small one comes too, and often last.
    if (one == NULL || icon->width < one->icon) return;
    one->icon = icon->width;
    desk->calls.windowIcon(desk->calls.context, id, icon->pixels, icon->width, icon->height);
}
static struct icon *icon_at(VXDesk *desk, UINT32 cache, UINT32 entry) {
    struct icon *one = desk->icons;
    while (one != NULL && (one->cache != cache || one->entry != entry)) one = one->next;
    return one;
}
static BOOL window_icon(rdpContext *context, const WINDOW_ORDER_INFO *info, const WINDOW_ICON_ORDER *order) {
    VXDesk *desk = desk_of(context);
    const ICON_INFO *from = order->iconInfo;
    if (from == NULL || from->width == 0 || from->height == 0 || from->width > 256 || from->height > 256) return TRUE;
    struct icon made = {.cache = from->cacheId, .entry = from->cacheEntry, .width = (int) from->width, .height = (int) from->height, .pixels = calloc((size_t) from->width * from->height, 4)};
    if (made.pixels == NULL) return FALSE;
    if (!freerdp_image_copy_from_icon_data(made.pixels, PIXEL_FORMAT_BGRA32, 0, 0, 0, (UINT16) from->width, (UINT16) from->height, from->bitsColor, (UINT16) from->cbBitsColor,
            from->bitsMask, (UINT16) from->cbBitsMask, from->colorTable, (UINT16) from->cbColorTable, from->bpp)) { free(made.pixels); return TRUE; }
    icon_show(desk, info->windowId, &made);
    // 0xFFFF: it is not going to be asked for again.
    if (made.entry == 0xFFFF) { free(made.pixels); return TRUE; }
    struct icon *kept = icon_at(desk, made.cache, made.entry);
    if (kept == NULL) {
        kept = calloc(1, sizeof(*kept));
        if (kept == NULL) { free(made.pixels); return FALSE; }
        kept->next = desk->icons; desk->icons = kept;
    } else free(kept->pixels);
    made.next = kept->next;
    *kept = made;
    return TRUE;
}
static BOOL window_icon_known(rdpContext *context, const WINDOW_ORDER_INFO *info, const WINDOW_CACHED_ICON_ORDER *order) {
    VXDesk *desk = desk_of(context);
    struct icon *icon = icon_at(desk, order->cachedIcon.cacheId, order->cachedIcon.cacheEntry);
    if (icon != NULL) icon_show(desk, info->windowId, icon);
    return TRUE;
}
static void run_program(VXDesk *desk, const char *program) {
    RAIL_EXEC_ORDER order = {.flags = RAIL_EXEC_FLAG_EXPAND_ARGUMENTS, .RemoteApplicationProgram = program};
    if (desk->rail->ClientExecute(desk->rail, &order) != CHANNEL_RC_OK) desk->calls.refused(desk->calls.context, program, 6);
}
static void send_room(VXDesk *desk) {
    if (desk->rail == NULL || !desk->apps_ready) return;
    RAIL_SYSPARAM_ORDER room = {.params = SPI_MASK_SET_WORK_AREA, .workArea = {.right = (UINT16) freerdp_settings_get_uint32(desk->context->settings, FreeRDP_DesktopWidth), .bottom = (UINT16) freerdp_settings_get_uint32(desk->context->settings, FreeRDP_DesktopHeight)}};
    (void) desk->rail->ClientSystemParam(desk->rail, &room);
}
static void windows_forget(VXDesk *desk, bool tell) {
    while (desk->windows != NULL) {
        struct window *one = desk->windows;
        desk->windows = one->next;
        if (tell) desk->calls.windowGone(desk->calls.context, one->is.id);
        free((char *) one->is.title);
        free(one);
    }
}
static BOOL windows_watched(rdpContext *context, const WINDOW_ORDER_INFO *info, const MONITORED_DESKTOP_ORDER *order) {
    VXDesk *desk = desk_of(context);
    const UINT32 has = info->fieldFlags;
    // From here on everything is told anew.
    if ((has & WINDOW_ORDER_FIELD_DESKTOP_ARC_BEGAN) && (has & WINDOW_ORDER_FIELD_DESKTOP_HOOKED)) windows_forget(desk, true);
    if ((has & WINDOW_ORDER_FIELD_DESKTOP_ARC_COMPLETED) && desk->rail != NULL) {
        desk->apps_ready = true;
        // Says who this is and sets what a phone has no use for. It starts nothing, since no program is set.
        if (client_rail_server_start_cmd(desk->rail) != CHANNEL_RC_OK) return FALSE;
        desk->calls.apps(desk->calls.context);
        for (size_t i = 0; i < ARRAYSIZE(desk->waiting); i++) if (desk->waiting[i] != NULL) { run_program(desk, desk->waiting[i]); free(desk->waiting[i]); desk->waiting[i] = NULL; }
    }
    if ((has & WINDOW_ORDER_FIELD_DESKTOP_ACTIVE_WND) && window_of(desk, order->activeWindowId) != NULL) desk->calls.windowFront(desk->calls.context, order->activeWindowId);
    return TRUE;
}
static BOOL windows_unwatched(rdpContext *context, const WINDOW_ORDER_INFO *info) { (void) info; desk_of(context)->apps_ready = false; windows_forget(desk_of(context), true); return TRUE; }
static void program_known(VXDesk *desk, UINT32 id, const WCHAR *wide, size_t most) {
    size_t length = 0;
    char *name = ConvertWCharNToUtf8Alloc(wide, most, &length);
    if (name == NULL) return;
    const char *slash = strrchr(name, '\\');
    if (name[0] != '\0' && window_of(desk, id) != NULL) desk->calls.windowProgram(desk->calls.context, id, slash != NULL ? slash + 1 : name);
    free(name);
}
static UINT program_name(RailClientContext *rail, const RAIL_GET_APPID_RESP_ORDER *answer) { program_known(rail->custom, answer->windowId, answer->applicationId, ARRAYSIZE(answer->applicationId)); return CHANNEL_RC_OK; }
static UINT program_name_more(RailClientContext *rail, const RAIL_GET_APPID_RESP_EX *answer) { program_known(rail->custom, answer->windowID, answer->processImageName, ARRAYSIZE(answer->processImageName)); return CHANNEL_RC_OK; }
static UINT program_answer(RailClientContext *rail, const RAIL_EXEC_RESULT_ORDER *answer) {
    VXDesk *desk = rail->custom;
    if (answer->execResult == RAIL_EXEC_S_OK) return CHANNEL_RC_OK;
    char *name = rail_string_to_utf8_string(&answer->exeOrFile);
    desk->calls.refused(desk->calls.context, name != NULL ? name : "", answer->execResult);
    free(name);
    return CHANNEL_RC_OK;
}

// MARK: Picture and pointer

static BOOL begin_paint(rdpContext *context) {
    HGDI_WND window = context->gdi->primary->hdc->hwnd;
    window->invalid->null = TRUE;
    window->ninvalid = 0;
    return TRUE;
}
static BOOL end_paint(rdpContext *context) {
    HGDI_WND window = context->gdi->primary->hdc->hwnd;
    if (window->invalid->null || window->ninvalid < 1) return TRUE;
    VXDesk *desk = desk_of(context);
    if (desk->apps) windows_from_screen(desk, window->invalid->x, window->invalid->y, window->invalid->w, window->invalid->h);
    else desk->calls.drew(desk->calls.context, window->invalid->x, window->invalid->y, window->invalid->w, window->invalid->h);
    window->invalid->null = TRUE;
    window->ninvalid = 0;
    return TRUE;
}
static BOOL resized(rdpContext *context) {
    UINT32 w = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopWidth), h = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopHeight);
    if (!gdi_resize(context->gdi, w, h)) return FALSE;
    VXDesk *desk = desk_of(context);
    desk->calls.sized(desk->calls.context, (int) w, (int) h);
    send_room(desk);
    return TRUE;
}
static BOOL pointer_new(rdpContext *context, rdpPointer *pointer) {
    deskPointer *mine = (deskPointer *) pointer;
    mine->pixels = calloc(pointer->width * (size_t) pointer->height, 4);
    if (mine->pixels == NULL) return FALSE;
    return freerdp_image_copy_from_pointer_data(mine->pixels, PIXEL_FORMAT_BGRA32, 0, 0, 0, pointer->width, pointer->height,
        pointer->xorMaskData, pointer->lengthXorMask, pointer->andMaskData, pointer->lengthAndMask, pointer->xorBpp, &context->gdi->palette);
}
static void pointer_free(rdpContext *context, rdpPointer *pointer) {
    (void) context;
    free(((deskPointer *) pointer)->pixels);
    ((deskPointer *) pointer)->pixels = NULL;
}
static BOOL pointer_set(rdpContext *context, rdpPointer *pointer) {
    VXDesk *desk = desk_of(context);
    desk->calls.pointer(desk->calls.context, ((deskPointer *) pointer)->pixels, (int) pointer->width, (int) pointer->height, (int) pointer->xPos, (int) pointer->yPos);
    return TRUE;
}
static BOOL pointer_none(rdpContext *context) { VXDesk *desk = desk_of(context); desk->calls.pointer(desk->calls.context, NULL, 0, 0, 0, 0); return TRUE; }
static BOOL pointer_default(rdpContext *context) { VXDesk *desk = desk_of(context); desk->calls.pointer(desk->calls.context, NULL, -1, -1, 0, 0); return TRUE; }
static BOOL pointer_position(rdpContext *context, UINT32 x, UINT32 y) { (void) context; (void) x; (void) y; return TRUE; }

// MARK: Clipboard. Text only.

static UINT offer(CliprdrClientContext *clip) {
    CLIPRDR_FORMAT format = {.formatId = CF_UNICODETEXT};
    CLIPRDR_FORMAT_LIST list = {.common.msgType = CB_FORMAT_LIST, .numFormats = ((VXDesk *) clip->custom)->text != NULL ? 1 : 0, .formats = &format};
    return clip->ClientFormatList(clip, &list);
}
static UINT clip_ready(CliprdrClientContext *clip, const CLIPRDR_MONITOR_READY *ready) {
    (void) ready;
    CLIPRDR_GENERAL_CAPABILITY_SET general = {.capabilitySetType = CB_CAPSTYPE_GENERAL, .capabilitySetLength = 12, .version = CB_CAPS_VERSION_2, .generalFlags = CB_USE_LONG_FORMAT_NAMES};
    CLIPRDR_CAPABILITIES all = {.cCapabilitiesSets = 1, .capabilitySets = (CLIPRDR_CAPABILITY_SET *) &general};
    UINT result = clip->ClientCapabilities(clip, &all);
    return result != CHANNEL_RC_OK ? result : offer(clip);
}
static UINT clip_offered(CliprdrClientContext *clip, const CLIPRDR_FORMAT_LIST *list) {
    CLIPRDR_FORMAT_LIST_RESPONSE answer = {.common.msgType = CB_FORMAT_LIST_RESPONSE, .common.msgFlags = CB_RESPONSE_OK};
    UINT result = clip->ClientFormatListResponse(clip, &answer);
    for (UINT32 i = 0; i < list->numFormats && result == CHANNEL_RC_OK; i++) if (list->formats[i].formatId == CF_UNICODETEXT) {
        CLIPRDR_FORMAT_DATA_REQUEST request = {.common.msgType = CB_FORMAT_DATA_REQUEST, .requestedFormatId = CF_UNICODETEXT};
        clip->lastRequestedFormatId = CF_UNICODETEXT;
        return clip->ClientFormatDataRequest(clip, &request);
    }
    return result;
}
static UINT clip_asked(CliprdrClientContext *clip, const CLIPRDR_FORMAT_DATA_REQUEST *request) {
    VXDesk *desk = clip->custom;
    size_t count = 0;
    WCHAR *wide = request->requestedFormatId == CF_UNICODETEXT && desk->text != NULL ? ConvertUtf8ToWCharAlloc(desk->text, &count) : NULL;
    CLIPRDR_FORMAT_DATA_RESPONSE answer = {.common.msgType = CB_FORMAT_DATA_RESPONSE, .common.msgFlags = wide != NULL ? CB_RESPONSE_OK : CB_RESPONSE_FAIL,
        .common.dataLen = wide != NULL ? (UINT32) ((count + 1) * sizeof(WCHAR)) : 0, .requestedFormatData = (const BYTE *) wide};
    UINT result = clip->ClientFormatDataResponse(clip, &answer);
    free(wide);
    return result;
}
static UINT clip_came(CliprdrClientContext *clip, const CLIPRDR_FORMAT_DATA_RESPONSE *answer) {
    VXDesk *desk = clip->custom;
    if ((answer->common.msgFlags & CB_RESPONSE_OK) == 0 || answer->requestedFormatData == NULL) return CHANNEL_RC_OK;
    size_t length = 0;
    char *text = ConvertWCharNToUtf8Alloc((const WCHAR *) answer->requestedFormatData, answer->common.dataLen / sizeof(WCHAR), &length);
    if (text != NULL) desk->calls.copied(desk->calls.context, text);
    free(text);
    return CHANNEL_RC_OK;
}
static UINT clip_format_answer(CliprdrClientContext *clip, const CLIPRDR_FORMAT_LIST_RESPONSE *answer) { (void) clip; (void) answer; return CHANNEL_RC_OK; }
static UINT clip_capable(CliprdrClientContext *clip, const CLIPRDR_CAPABILITIES *all) { (void) clip; (void) all; return CHANNEL_RC_OK; }

// MARK: Display size

static void send_size(VXDesk *desk) {
    if (desk->disp == NULL || !desk->disp_ready || desk->want_w == 0) return;
    DISPLAY_CONTROL_MONITOR_LAYOUT one = {.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY, .Width = (UINT32) desk->want_w & ~1u, .Height = (UINT32) desk->want_h,
        .Orientation = ORIENTATION_LANDSCAPE, .DesktopScaleFactor = (UINT32) desk->want_s, .DeviceScaleFactor = 100};
    if (one.Width == freerdp_settings_get_uint32(desk->context->settings, FreeRDP_DesktopWidth) && one.Height == freerdp_settings_get_uint32(desk->context->settings, FreeRDP_DesktopHeight)) return;
    (void) desk->disp->SendMonitorLayout(desk->disp, 1, &one);
}
static UINT disp_capable(DispClientContext *disp, UINT32 count, UINT32 a, UINT32 b) {
    (void) count; (void) a; (void) b;
    VXDesk *desk = disp->custom;
    desk->disp_ready = true;
    send_size(desk);
    return CHANNEL_RC_OK;
}
static void channel_connected(void *context, const ChannelConnectedEventArgs *e) {
    VXDesk *desk = desk_of(context);
    if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
        CliprdrClientContext *clip = e->pInterface;
        clip->custom = desk;
        clip->MonitorReady = clip_ready;
        clip->ServerCapabilities = clip_capable;
        clip->ServerFormatList = clip_offered;
        clip->ServerFormatListResponse = clip_format_answer;
        clip->ServerFormatDataRequest = clip_asked;
        clip->ServerFormatDataResponse = clip_came;
        desk->clip = clip;
    } else if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        DispClientContext *disp = e->pInterface;
        disp->custom = desk;
        disp->DisplayControlCaps = disp_capable;
        desk->disp = disp;
    } else {
        freerdp_client_OnChannelConnectedEventHandler(context, e);
        if (!desk->apps) return;
        if (strcmp(e->name, RAIL_SVC_CHANNEL_NAME) == 0) {
            desk->rail = e->pInterface;
            desk->rail->custom = desk;
            desk->rail->ServerExecuteResult = program_answer;
            desk->rail->ServerGetAppIdResponse = program_name;
            desk->rail->ServerGetAppidResponseExtended = program_name_more;
        } else if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) ((RdpgfxClientContext *) e->pInterface)->UpdateWindowFromSurface = window_surface;
    }
}
static void channel_gone(void *context, const ChannelDisconnectedEventArgs *e) {
    VXDesk *desk = desk_of(context);
    if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) desk->clip = NULL;
    else if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) { desk->disp = NULL; desk->disp_ready = false; }
    else {
        if (strcmp(e->name, RAIL_SVC_CHANNEL_NAME) == 0) { desk->rail = NULL; desk->apps_ready = false; }
        freerdp_client_OnChannelDisconnectedEventHandler(context, e);
    }
}

// MARK: Connection

static BOOL before(freerdp *instance) {
    rdpSettings *settings = instance->context->settings;
    if (!freerdp_settings_set_uint32(settings, FreeRDP_OsMajorType, OSMAJORTYPE_IOS)) return FALSE;
    if (PubSub_SubscribeChannelConnected(instance->context->pubSub, channel_connected) < 0) return FALSE;
    return PubSub_SubscribeChannelDisconnected(instance->context->pubSub, channel_gone) >= 0;
}
static BOOL after(freerdp *instance) {
    rdpContext *context = instance->context;
    VXDesk *desk = desk_of(context);
    if (!gdi_init(instance, PIXEL_FORMAT_BGRX32)) return FALSE;
    rdpPointer pointer = {.size = sizeof(deskPointer), .New = pointer_new, .Free = pointer_free, .Set = pointer_set, .SetNull = pointer_none, .SetDefault = pointer_default, .SetPosition = pointer_position};
    graphics_register_pointer(context->graphics, &pointer);
    context->update->BeginPaint = begin_paint;
    context->update->EndPaint = end_paint;
    context->update->DesktopResize = resized;
    if (desk->apps) {
        rdpWindowUpdate *window = context->update->window;
        window->WindowCreate = window->WindowUpdate = window_order;
        window->WindowDelete = window_gone;
        window->WindowIcon = window_icon;
        window->WindowCachedIcon = window_icon_known;
        window->MonitoredDesktop = windows_watched;
        window->NonMonitoredDesktop = windows_unwatched;
    }
    desk->connected = true;
    desk->calls.ready(desk->calls.context, context->gdi->width, context->gdi->height);
    return TRUE;
}
static void gone(freerdp *instance) {
    VXDesk *desk = desk_of(instance->context);
    PubSub_UnsubscribeChannelConnected(instance->context->pubSub, channel_connected);
    PubSub_UnsubscribeChannelDisconnected(instance->context->pubSub, channel_gone);
    desk->connected = false;
    gdi_free(instance);
}
static DWORD trust(freerdp *instance, const char *host, UINT16 port, const char *name, const char *subject, const char *issuer, const char *fingerprint, DWORD flags) {
    (void) name;
    VXDesk *desk = desk_of(instance->context);
    // 2: for this connection only. The app keeps its own list of the ones a person trusts.
    return desk->calls.trusts(desk->calls.context, host, port, subject, issuer, fingerprint, (flags & VERIFY_CERT_FLAG_GATEWAY) != 0) ? 2 : 0;
}
static DWORD trust_changed(freerdp *instance, const char *host, UINT16 port, const char *name, const char *subject, const char *issuer, const char *fingerprint,
                           const char *old_subject, const char *old_issuer, const char *old_fingerprint, DWORD flags) {
    (void) old_subject; (void) old_issuer; (void) old_fingerprint;
    return trust(instance, host, port, name, subject, issuer, fingerprint, flags);
}
static BOOL no_more_names(freerdp *instance, char **user, char **password, char **domain, rdp_auth_reason reason) {
    (void) instance; (void) user; (void) password; (void) domain;
    // Signing in without NLA happens on the server's own screen; everything else needs what was given at the start.
    return reason == AUTH_RDP;
}
static BOOL client_new(freerdp *instance, rdpContext *context) {
    (void) context;
    instance->PreConnect = before;
    instance->PostConnect = after;
    instance->PostDisconnect = gone;
    instance->VerifyCertificateEx = trust;
    instance->VerifyChangedCertificateEx = trust_changed;
    instance->AuthenticateEx = no_more_names;
    return TRUE;
}
static void client_free(freerdp *instance, rdpContext *context) { (void) instance; (void) context; }

static void push(VXDesk *desk, struct input value) {
    struct input *one = malloc(sizeof(*one));
    if (one == NULL) return;
    *one = value;
    one->next = NULL;
    pthread_mutex_lock(&desk->queue);
    // Only the last place of a pointer that is just moving matters.
    if (value.kind == AT && value.a == PTR_FLAGS_MOVE && desk->last != NULL && desk->last->kind == AT && desk->last->a == PTR_FLAGS_MOVE) {
        desk->last->x = value.x; desk->last->y = value.y; free(one);
    } else { if (desk->last != NULL) desk->last->next = one; else desk->first = one; desk->last = one; }
    pthread_mutex_unlock(&desk->queue);
    SetEvent(desk->wake);
}
static void send_inputs(VXDesk *desk) {
    pthread_mutex_lock(&desk->queue);
    struct input *one = desk->first;
    desk->first = desk->last = NULL;
    ResetEvent(desk->wake);
    pthread_mutex_unlock(&desk->queue);
    rdpInput *input = desk->context->input;
    while (one != NULL) {
        switch (one->kind) {
            case AT: (void) freerdp_input_send_mouse_event(input, (UINT16) one->a, (UINT16) one->x, (UINT16) one->y); break;
            case KEY: (void) freerdp_input_send_keyboard_event_ex(input, one->x != 0, FALSE, one->a); break;
            case LETTER: (void) freerdp_input_send_unicode_keyboard_event(input, one->x ? 0 : KBD_FLAGS_RELEASE, (UINT16) one->a); break;
            case COPY: if (desk->clip != NULL) (void) offer(desk->clip); break;
            case RESIZE: desk->want_w = one->x; desk->want_h = one->y; desk->want_s = one->z; send_size(desk); break;
            case REST: {
                RECTANGLE_16 all = {.right = (UINT16) freerdp_settings_get_uint32(desk->context->settings, FreeRDP_DesktopWidth), .bottom = (UINT16) freerdp_settings_get_uint32(desk->context->settings, FreeRDP_DesktopHeight)};
                if (desk->context->update->SuppressOutput != NULL) (void) desk->context->update->SuppressOutput(desk->context, one->x ? FALSE : TRUE, &all);
                break;
            }
            case AGAIN: pthread_mutex_lock(&desk->picture); window_again(desk, one->a); pthread_mutex_unlock(&desk->picture); break;
            case RUN:
                if (desk->rail != NULL && desk->apps_ready) run_program(desk, one->text);
                else for (size_t i = 0; i < ARRAYSIZE(desk->waiting); i++) if (desk->waiting[i] == NULL) { desk->waiting[i] = one->text; one->text = NULL; break; }
                break;
            case FRONT: if (desk->rail != NULL) { RAIL_ACTIVATE_ORDER order = {.windowId = one->a, .enabled = TRUE}; (void) desk->rail->ClientActivate(desk->rail, &order); } break;
            case COMMAND: if (desk->rail != NULL) { RAIL_SYSCOMMAND_ORDER order = {.windowId = one->a, .command = (UINT16) one->x}; (void) desk->rail->ClientSystemCommand(desk->rail, &order); } break;
            case PLACE: {
                struct window *window = window_of(desk, one->a);
                if (desk->rail == NULL || window == NULL) break;
                RAIL_WINDOW_MOVE_ORDER order = {.windowId = one->a, .left = (INT16) (one->x - window->left), .top = (INT16) (one->y - window->top),
                    .right = (INT16) (one->x + one->z + window->right), .bottom = (INT16) (one->y + one->w + window->bottom)};
                (void) desk->rail->ClientWindowMove(desk->rail, &order);
                break;
            }
        }
        struct input *next = one->next;
        free(one->text);
        free(one);
        one = next;
    }
}
static BOOL again(VXDesk *desk) {
    for (int attempt = 1; attempt <= 12 && !desk->closing; attempt++) {
        desk->calls.reconnecting(desk->calls.context, attempt);
        if (freerdp_reconnect(desk->context->instance)) return TRUE;
        UINT32 why = freerdp_get_last_error(desk->context);
        if (why == FREERDP_ERROR_CONNECT_CANCELLED || why == FREERDP_ERROR_CONNECT_LOGON_FAILURE || why == FREERDP_ERROR_AUTHENTICATION_FAILED) return FALSE;
        for (int i = 0; i < 20 && !desk->closing; i++) usleep(100000 * (unsigned) (attempt < 5 ? attempt : 5) / 2);
    }
    return FALSE;
}
static void *run(void *argument) {
    VXDesk *desk = argument;
    rdpContext *context = desk->context;
    freerdp *instance = context->instance;
    pthread_setname_np("computer.rdp");
    bool made = freerdp_connect(instance);
    while (made && !desk->closing && !freerdp_shall_disconnect_context(context)) {
        HANDLE handles[MAXIMUM_WAIT_OBJECTS];
        handles[0] = desk->wake;
        DWORD count = freerdp_get_event_handles(context, handles + 1, MAXIMUM_WAIT_OBJECTS - 1);
        if (count == 0 || WaitForMultipleObjects(count + 1, handles, FALSE, 1000) == WAIT_FAILED) break;
        send_inputs(desk);
        pthread_mutex_lock(&desk->picture);
        BOOL fine = freerdp_check_event_handles(context);
        pthread_mutex_unlock(&desk->picture);
        if (!fine) {
            if (desk->closing || freerdp_error_info(instance) != 0 || !again(desk)) break;
            desk->calls.ready(desk->calls.context, context->gdi->width, context->gdi->height);
        }
    }
    UINT32 code = freerdp_get_last_error(context);
    if (code == 0 && made && !desk->closing) code = MAKE_FREERDP_ERROR(ERRINFO, freerdp_error_info(instance));
    if (desk->closing) code = 0;
    else if (code == 0) code = FREERDP_ERROR_CONNECT_TRANSPORT_FAILED;
    char name[128], text[512];
    strlcpy(name, code != 0 ? freerdp_get_last_error_name(code) : "", sizeof(name));
    strlcpy(text, code != 0 ? freerdp_get_last_error_string(code) : "", sizeof(text));
    pthread_mutex_lock(&desk->picture);
    if (made) freerdp_disconnect(instance);
    pthread_mutex_unlock(&desk->picture);
    desk->calls.ended(desk->calls.context, code, name, text);
    return NULL;
}

VXDesk *VXDeskOpen(const VXDeskOptions *o, VXDeskCalls calls) {
    signal(SIGPIPE, SIG_IGN);
    setenv("WLOG_LEVEL", "FATAL", 1);  // its log would name computers and people
    RDP_CLIENT_ENTRY_POINTS entry = {.Size = sizeof(RDP_CLIENT_ENTRY_POINTS_V1), .Version = RDP_CLIENT_INTERFACE_VERSION, .ContextSize = sizeof(deskContext), .ClientNew = client_new, .ClientFree = client_free};
    VXDesk *desk = calloc(1, sizeof(*desk));
    if (desk == NULL) return NULL;
    desk->calls = calls;
    desk->want_s = o->scale;
    desk->apps = o->apps != 0;
    pthread_mutex_init(&desk->picture, NULL);
    pthread_mutex_init(&desk->queue, NULL);
    desk->wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    desk->context = freerdp_client_context_new(&entry);
    if (desk->context == NULL) { CloseHandle(desk->wake); free(desk); return NULL; }
    ((deskContext *) desk->context)->desk = desk;
    rdpSettings *s = desk->context->settings;
    BOOL ok = TRUE;
#define TEXT_(key, value) ok = ok && ((value) == NULL || (value)[0] == '\0' || freerdp_settings_set_string(s, key, value))
#define FLAG_(key, value) ok = ok && freerdp_settings_set_bool(s, key, value)
#define NUMBER_(key, value) ok = ok && freerdp_settings_set_uint32(s, key, (UINT32) (value))
    TEXT_(FreeRDP_ConfigPath, o->settings);
    TEXT_(FreeRDP_ServerHostname, o->host);
    NUMBER_(FreeRDP_ServerPort, o->port);
    TEXT_(FreeRDP_Username, o->user);
    TEXT_(FreeRDP_Domain, o->domain);
    TEXT_(FreeRDP_Password, o->password);
    TEXT_(FreeRDP_ClientHostname, "Veloxity");
    FLAG_(FreeRDP_AutoLogonEnabled, o->password != NULL && o->password[0] != '\0');
    NUMBER_(FreeRDP_DesktopWidth, o->width & ~1);
    NUMBER_(FreeRDP_DesktopHeight, o->height);
    NUMBER_(FreeRDP_ColorDepth, 32);
    NUMBER_(FreeRDP_DesktopScaleFactor, o->scale);
    NUMBER_(FreeRDP_DeviceScaleFactor, 100);
    NUMBER_(FreeRDP_TcpConnectTimeout, 15000);
    FLAG_(FreeRDP_SoftwareGdi, TRUE);
    FLAG_(FreeRDP_SupportGraphicsPipeline, TRUE);
    FLAG_(FreeRDP_GfxH264, TRUE);  // decoded by VideoToolbox
    FLAG_(FreeRDP_GfxAVC444, TRUE);
    FLAG_(FreeRDP_GfxAVC444v2, TRUE);
    FLAG_(FreeRDP_GfxProgressive, TRUE);
    FLAG_(FreeRDP_RemoteFxCodec, TRUE);
    FLAG_(FreeRDP_NetworkAutoDetect, TRUE);
    NUMBER_(FreeRDP_ConnectionType, CONNECTION_TYPE_AUTODETECT);
    FLAG_(FreeRDP_SupportDisplayControl, TRUE);
    FLAG_(FreeRDP_DynamicResolutionUpdate, TRUE);
    FLAG_(FreeRDP_RedirectClipboard, TRUE);
    FLAG_(FreeRDP_AutoReconnectionEnabled, TRUE);
    FLAG_(FreeRDP_NlaSecurity, TRUE);
    FLAG_(FreeRDP_TlsSecurity, TRUE);
    // The old encryption of RDP itself can be read along the way.
    FLAG_(FreeRDP_RdpSecurity, FALSE);
    FLAG_(FreeRDP_AudioPlayback, o->sound != 0);
    FLAG_(FreeRDP_UnicodeInput, TRUE);
    if (o->apps) {
        FLAG_(FreeRDP_RemoteApplicationMode, TRUE);
        FLAG_(FreeRDP_Workarea, TRUE);
        // Everything about the windows arrives on the one thread of the connection, in order.
        FLAG_(FreeRDP_SynchronousDynamicChannels, TRUE);
        NUMBER_(FreeRDP_ThreadingFlags, THREADING_FLAGS_DISABLE_THREADS);
        FLAG_(FreeRDP_DisableWallpaper, TRUE);
        FLAG_(FreeRDP_DisableFullWindowDrag, TRUE);
        // Moving a window by its own title stays with Windows, so the first flag, moving it here, is left out.
        NUMBER_(FreeRDP_RemoteAppFeatureFlags, TS_RAIL_CLIENTSTATUS_ZORDER_SYNC | TS_RAIL_CLIENTSTATUS_WINDOW_RESIZE_MARGIN_SUPPORTED | TS_RAIL_CLIENTSTATUS_HIGH_DPI_ICONS_SUPPORTED | TS_RAIL_CLIENTSTATUS_GET_APPID_RESPONSE_EX_SUPPORTED);
    }
    if (o->gateway != NULL && o->gateway[0] != '\0') {
        bool own = o->gatewayUser != NULL && o->gatewayUser[0] != '\0';
        TEXT_(FreeRDP_GatewayHostname, o->gateway);
        NUMBER_(FreeRDP_GatewayPort, o->gatewayPort);
        FLAG_(FreeRDP_GatewayEnabled, TRUE);
        FLAG_(FreeRDP_GatewayUseSameCredentials, !own);
        TEXT_(FreeRDP_GatewayUsername, own ? o->gatewayUser : o->user);
        TEXT_(FreeRDP_GatewayDomain, own ? o->gatewayDomain : o->domain);
        TEXT_(FreeRDP_GatewayPassword, own ? o->gatewayPassword : o->password);
        ok = ok && freerdp_set_gateway_usage_method(s, TSC_PROXY_MODE_DIRECT);
    }
    if (o->folder != NULL && o->folder[0] != '\0') {
        const char *parts[] = {"drive", o->folderName, o->folder};
        ok = ok && freerdp_client_add_device_channel(s, 3, parts);
    }
    if (!ok || pthread_create(&desk->thread, NULL, run, desk) != 0) {
        freerdp_client_context_free(desk->context);
        CloseHandle(desk->wake);
        free(desk);
        return NULL;
    }
    return desk;
}
void VXDeskLook(VXDesk *desk, void *context, void (*look)(void *, const uint8_t *, int, int, int)) {
    pthread_mutex_lock(&desk->picture);
    rdpGdi *gdi = desk->context->gdi;
    if (desk->connected && gdi != NULL && gdi->primary_buffer != NULL) look(context, gdi->primary_buffer, gdi->width, gdi->height, (int) gdi->stride);
    pthread_mutex_unlock(&desk->picture);
}
void VXDeskPoint(VXDesk *desk, uint16_t flags, uint16_t x, uint16_t y) { push(desk, (struct input) {.kind = AT, .a = flags, .x = x, .y = y}); }
void VXDeskKey(VXDesk *desk, uint32_t code, int down) { push(desk, (struct input) {.kind = KEY, .a = code, .x = down}); }
void VXDeskLetter(VXDesk *desk, uint16_t letter, int down) { push(desk, (struct input) {.kind = LETTER, .a = letter, .x = down}); }
void VXDeskCopy(VXDesk *desk, const char *text) {
    char *copy = strdup(text);
    pthread_mutex_lock(&desk->picture);
    free(desk->text);
    desk->text = copy;
    pthread_mutex_unlock(&desk->picture);
    push(desk, (struct input) {.kind = COPY});
}
void VXDeskSize(VXDesk *desk, int width, int height, int scale) { push(desk, (struct input) {.kind = RESIZE, .x = width, .y = height, .z = scale}); }
void VXDeskRun(VXDesk *desk, const char *program) { push(desk, (struct input) {.kind = RUN, .text = strdup(program)}); }
void VXDeskFront(VXDesk *desk, uint32_t id) { push(desk, (struct input) {.kind = FRONT, .a = id}); }
void VXDeskCommand(VXDesk *desk, uint32_t id, uint16_t command) { push(desk, (struct input) {.kind = COMMAND, .a = id, .x = command}); }
void VXDeskPlace(VXDesk *desk, uint32_t id, int x, int y, int width, int height) { push(desk, (struct input) {.kind = PLACE, .a = id, .x = x, .y = y, .z = width, .w = height}); }
void VXDeskAgain(VXDesk *desk, uint32_t id) { push(desk, (struct input) {.kind = AGAIN, .a = id}); }
void VXDeskRest(VXDesk *desk, int on) { push(desk, (struct input) {.kind = REST, .x = on}); }
void VXDeskClose(VXDesk *desk) {
    desk->closing = true;
    (void) freerdp_abort_connect_context(desk->context);
    SetEvent(desk->wake);
}
void VXDeskFree(VXDesk *desk) {
    VXDeskClose(desk);
    pthread_join(desk->thread, NULL);
    freerdp_client_context_free(desk->context);
    while (desk->first != NULL) { struct input *next = desk->first->next; free(desk->first->text); free(desk->first); desk->first = next; }
    windows_forget(desk, false);
    while (desk->icons != NULL) { struct icon *next = desk->icons->next; free(desk->icons->pixels); free(desk->icons); desk->icons = next; }
    for (size_t i = 0; i < ARRAYSIZE(desk->waiting); i++) free(desk->waiting[i]);
    CloseHandle(desk->wake);
    free(desk->text);
    pthread_mutex_destroy(&desk->picture);
    pthread_mutex_destroy(&desk->queue);
    free(desk);
}
