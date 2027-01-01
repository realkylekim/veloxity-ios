#include "board.h"
#include "esp_timer.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "lwip/sockets.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"
#include <stdlib.h>
#include <string.h>

// Every line is a stream of bytes. A frame has its length in front, four bytes with the largest first.
static size_t frame(const uint8_t *b) { return (size_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]; }
static void length(uint8_t *b, size_t n) { b[0] = n >> 24; b[1] = n >> 16; b[2] = n >> 8; b[3] = n; }

// MARK: Over Wi-Fi
#define WIRES 4
static SemaphoreHandle_t places;
static bool all(int s, uint8_t *b, size_t n) { while (n) { int m = recv(s, b, n, 0); if (m <= 0) return false; b += m; n -= m; } return true; }
static bool put(int s, const uint8_t *b, size_t n) { while (n) { int m = send(s, b, n, 0); if (m <= 0) return false; b += m; n -= m; } return true; }
static void wire(void *arg) {
    int s = (int)(intptr_t)arg; uint8_t *in = malloc(SM_FRAME), *out = malloc(SM_FRAME + 4); sm_session *c = calloc(1, sizeof *c); uint8_t size[4];
    if (in && out && c) while (all(s, size, 4)) {
        size_t n = frame(size); if (n == 0 || n > SM_FRAME || !all(s, in, n)) break;
        LOCK; n = sm_take(&station, c, in, n, out + 4, SM_FRAME); UNLOCK; if (!n) break; length(out, n); if (!put(s, out, n + 4)) break;
    }
    if (c) { LOCK; sm_session_end(&station, c); UNLOCK; } free(in); free(out); free(c); close(s); xSemaphoreGive(places); vTaskDelete(NULL);
}
static void door(void *unused) {
    int s = socket(AF_INET, SOCK_STREAM, 0), yes = 1; struct sockaddr_in at = {.sin_family = AF_INET, .sin_port = htons(STATION_PORT)}; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes); bind(s, (void *)&at, sizeof at); listen(s, 4);
    for (;;) {
        int c = accept(s, NULL, NULL); if (c < 0) { vTaskDelay(20); continue; }
        struct timeval quiet = {.tv_sec = 45}; setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &quiet, sizeof quiet); setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &quiet, sizeof quiet); setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
        if (!xSemaphoreTake(places, 0)) { close(c); continue; } if (xTaskCreate(wire, "wire", 8192, (void *)(intptr_t)c, 5, NULL) != pdPASS) { close(c); xSemaphoreGive(places); }
    }
}
bool wire_start(void) { places = xSemaphoreCreateCounting(WIRES, WIRES); return places && xTaskCreate(door, "door", 4096, NULL, 5, NULL) == pdPASS; }

// MARK: Over Bluetooth
// 5A7E3E5B-7D6B-4E0A-9C1B-57A2ED1F5E10, and 11 to write to, 12 that tells
#define UUID(x) BLE_UUID128_INIT(x, 0x5e, 0x1f, 0xed, 0xa2, 0x57, 0x1b, 0x9c, 0x0a, 0x4e, 0x6b, 0x7d, 0x5b, 0x3e, 0x7e, 0x5a)
static const ble_uuid128_t service = UUID(0x10), inbox = UUID(0x11), outbox = UUID(0x12);
#define PHONES 3
typedef struct { bool used; volatile bool gone; uint16_t handle; int64_t since; uint8_t *in; volatile size_t n; sm_session s; } Phone;
static Phone phones[PHONES]; static QueueHandle_t work; static uint16_t tells; static uint8_t kind; static bool ready; static uint8_t *said;
static Phone *phone(uint16_t handle) { for (int i = 0; i < PHONES; i++) if (phones[i].used && !phones[i].gone && phones[i].handle == handle) return &phones[i]; return NULL; }

static int written(uint16_t handle, uint16_t attr, struct ble_gatt_access_ctxt *x, void *arg) {
    Phone *p = phone(handle); if (!p || x->op != BLE_GATT_ACCESS_OP_WRITE_CHR) return BLE_ATT_ERR_UNLIKELY;
    uint16_t n = OS_MBUF_PKTLEN(x->om); if (p->n + n > SM_FRAME + 4) { ble_gap_terminate(handle, BLE_ERR_REM_USER_CONN_TERM); return BLE_ATT_ERR_INSUFFICIENT_RES; }
    // One question at a time: nothing is written here again before the answer has gone out.
    ble_hs_mbuf_to_flat(x->om, p->in + p->n, n, NULL); p->n += n;
    if (p->n >= 4) { size_t want = frame(p->in); if (want == 0 || want > SM_FRAME || p->n > want + 4) ble_gap_terminate(handle, BLE_ERR_REM_USER_CONN_TERM); else if (p->n == want + 4) xQueueSend(work, &p, 0); }
    return 0;
}
static const struct ble_gatt_svc_def table[] = {
    {.type = BLE_GATT_SVC_TYPE_PRIMARY, .uuid = &service.u, .characteristics = (struct ble_gatt_chr_def[]){
        {.uuid = &inbox.u, .access_cb = written, .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP},
        {.uuid = &outbox.u, .access_cb = written, .flags = BLE_GATT_CHR_F_NOTIFY, .val_handle = &tells}, {0}}}, {0}};

static void answer(void *unused) {
    Phone *p;
    while (xQueueReceive(work, &p, portMAX_DELAY)) {
        if (p->gone) { LOCK; sm_session_end(&station, &p->s); UNLOCK; free(p->in); memset(p, 0, sizeof *p); continue; }
        LOCK; size_t n = sm_take(&station, &p->s, p->in + 4, p->n - 4, said + 4, SM_FRAME); UNLOCK; p->n = 0;
        if (!n) { ble_gap_terminate(p->handle, BLE_ERR_REM_USER_CONN_TERM); continue; }
        length(said, n); n += 4; size_t at = 0; int tries = 0;
        while (at < n && !p->gone && tries < 400) {
            size_t part = ble_att_mtu(p->handle); part = part > 23 ? part - 3 : 20; if (part > n - at) part = n - at;
            struct os_mbuf *m = ble_hs_mbuf_from_flat(said + at, part); if (m && !ble_gatts_notify_custom(p->handle, tells, m)) { at += part; tries = 0; } else { tries++; vTaskDelay(pdMS_TO_TICKS(10)); }
        }
        if (at < n && !p->gone) ble_gap_terminate(p->handle, BLE_ERR_REM_USER_CONN_TERM);
    }
}
static void call_out(void);
static int gap(struct ble_gap_event *e, void *arg) {
    switch (e->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (!e->connect.status) {
            Phone *p = NULL; for (int i = 0; i < PHONES && !p; i++) if (!phones[i].used) p = &phones[i];
            if (p && (p->in = malloc(SM_FRAME + 4))) { p->handle = e->connect.conn_handle; p->since = esp_timer_get_time(); sm_session_start(&p->s); p->used = true; } else ble_gap_terminate(e->connect.conn_handle, BLE_ERR_CONN_LIMIT);
        }
        call_out(); break;
    case BLE_GAP_EVENT_DISCONNECT: { Phone *p = phone(e->disconnect.conn.conn_handle); if (p) { p->gone = true; xQueueSend(work, &p, portMAX_DELAY); } call_out(); break; }
    case BLE_GAP_EVENT_ADV_COMPLETE: call_out(); break;
    default: break;
    }
    return 0;
}
static void call_out(void) {
    if (!ready || ble_gap_adv_active() || !(station.c.flags & SM_BLUE)) return;
    struct ble_hs_adv_fields f = {0}, more = {0}; f.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP; f.uuids128 = &service; f.num_uuids128 = 1; f.uuids128_is_complete = 1; ble_gap_adv_set_fields(&f);
    const char *name = ble_svc_gap_device_name(); more.name = (const uint8_t *)name; more.name_len = strlen(name) > 29 ? 29 : strlen(name); more.name_is_complete = strlen(name) <= 29; ble_gap_adv_rsp_set_fields(&more);
    // A quarter of a second between calls: found at once by someone who looks, and light on power.
    struct ble_gap_adv_params how = {.conn_mode = BLE_GAP_CONN_MODE_UND, .disc_mode = BLE_GAP_DISC_MODE_GEN, .itvl_min = BLE_GAP_ADV_ITVL_MS(240), .itvl_max = BLE_GAP_ADV_ITVL_MS(260)};
    ble_gap_adv_start(kind, NULL, BLE_HS_FOREVER, &how, gap, NULL);
}
void blue_rename(void) { ble_svc_gap_device_name_set(station.c.name); if (!ready) return; ble_gap_adv_stop(); if (station.c.flags & SM_BLUE) call_out(); else for (int i = 0; i < PHONES; i++) if (phones[i].used && !phones[i].gone) ble_gap_terminate(phones[i].handle, BLE_ERR_REM_USER_CONN_TERM); }
int blue_clients(sm_client *out, int cap) {
    int n = 0; for (int i = 0; i < PHONES && n < cap; i++) if (phones[i].used && !phones[i].gone) { struct ble_gap_conn_desc d; if (ble_gap_conn_find(phones[i].handle, &d)) continue; memcpy(out[n].id, d.peer_ota_addr.val, 6); out[n].rssi = 0; ble_gap_conn_rssi(phones[i].handle, &out[n].rssi); out[n].over = 2; out[n].seconds = (esp_timer_get_time() - phones[i].since) / 1000000; n++; } return n;
}
static void synced(void) { ble_hs_util_ensure_addr(0); ble_hs_id_infer_auto(0, &kind); ready = true; call_out(); }
static void host(void *unused) { nimble_port_run(); nimble_port_freertos_deinit(); }
bool blue_start(void) {
    said = malloc(SM_FRAME + 4); work = xQueueCreate(12, sizeof(Phone *)); if (!said || !work || nimble_port_init()) return false;
    ble_hs_cfg.sync_cb = synced; ble_svc_gap_init(); ble_svc_gatt_init(); if (ble_gatts_count_cfg(table) || ble_gatts_add_svcs(table)) return false;
    ble_svc_gap_device_name_set(station.c.name); nimble_port_freertos_init(host); return xTaskCreate(answer, "answer", 8192, NULL, 5, NULL) == pdPASS;
}
