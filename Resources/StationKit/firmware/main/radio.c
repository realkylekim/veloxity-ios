#include "board.h"
#include "esp_event.h"
#include "esp_mac.h"
#include "esp_netif.h"
#include "esp_now.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/queue.h"
#include <string.h>

typedef struct { uint8_t d[SM_RADIO]; uint8_t n; int8_t rssi; } Packet;
static QueueHandle_t came; static bool on, air; static sm_config last;
static struct { uint8_t mac[6]; int64_t since; } guests[10];
static const uint8_t all[6] = {255, 255, 255, 255, 255, 255};

static void heard(const esp_now_recv_info_t *from, const uint8_t *d, int n) {
    if (n < 1 || n > SM_RADIO) return; static Packet p; memcpy(p.d, d, n); p.n = n; p.rssi = from->rx_ctrl ? from->rx_ctrl->rssi : 0; xQueueSend(came, &p, 0);   // one that does not fit is asked for again
}
void radio_drain(void) { static Packet p; while (xQueueReceive(came, &p, 0)) { LOCK; sm_air(&station, p.d, p.n, p.rssi); UNLOCK; } }
bool radio_send(const uint8_t *d, size_t n) { if (!air) return false; for (int i = 0; i < 20; i++) { esp_err_t e = esp_now_send(all, d, n); if (!e) return true; if (e != ESP_ERR_ESPNOW_NO_MEM) return false; vTaskDelay(1); } return false; }

static void event(void *a, esp_event_base_t b, int32_t id, void *data) {
    if (id == WIFI_EVENT_AP_STACONNECTED) { wifi_event_ap_staconnected_t *e = data; for (int i = 0; i < 10; i++) if (!guests[i].since) { memcpy(guests[i].mac, e->mac, 6); guests[i].since = esp_timer_get_time(); break; } }
    else if (id == WIFI_EVENT_AP_STADISCONNECTED) { wifi_event_ap_stadisconnected_t *e = data; for (int i = 0; i < 10; i++) if (!memcmp(guests[i].mac, e->mac, 6)) guests[i].since = 0; }
}
int radio_clients(sm_client *out, int cap) {
    static wifi_sta_list_t l; int n = 0; if (!on || esp_wifi_ap_get_sta_list(&l)) return 0;
    for (int i = 0; i < l.num && n < cap; i++, n++) { memcpy(out[n].id, l.sta[i].mac, 6); out[n].rssi = l.sta[i].rssi; out[n].over = 1; out[n].seconds = 0; for (int j = 0; j < 10; j++) if (guests[j].since && !memcmp(guests[j].mac, l.sta[i].mac, 6)) out[n].seconds = (esp_timer_get_time() - guests[j].since) / 1000000; } return n;
}
static bool put(const sm_config *c) {
    wifi_config_t w = {0}; bool open_door = c->flags & SM_WIFI;
    memcpy(w.ap.ssid, c->ssid, strlen(c->ssid)); w.ap.ssid_len = strlen(c->ssid); strcpy((char *)w.ap.password, c->pass);
    w.ap.channel = c->channel > 11 && !strcmp(c->land, "01") ? 6 : c->channel; w.ap.max_connection = open_door ? c->places : 1; w.ap.authmode = WIFI_AUTH_WPA2_WPA3_PSK; w.ap.pmf_cfg.capable = true; w.ap.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;
    w.ap.ssid_hidden = !open_door; w.ap.beacon_interval = open_door ? 100 : 1000;
    return !esp_wifi_set_country_code(c->land, true) && !esp_wifi_set_config(WIFI_IF_AP, &w);
}
/// Nothing is sent that nobody asked for: with Wi-Fi and the air between stations off, the radio of Wi-Fi is off.
void radio_apply(const sm_config *c) {
    bool want = c->flags & (SM_WIFI | SM_AIR), speak = c->flags & SM_AIR;
    if (on && last.turn && !want) { if (air) { esp_now_deinit(); air = false; } esp_wifi_stop(); on = false; }
    if (want) {
        bool changed = !on || strcmp(last.ssid, c->ssid) || strcmp(last.pass, c->pass) || strcmp(last.land, c->land) || last.channel != c->channel || last.places != c->places || (last.flags ^ c->flags) & SM_WIFI;
        if (changed) put(c); if (!on) on = !esp_wifi_start();
        if (speak && !air && on) { esp_now_peer_info_t p = {.ifidx = WIFI_IF_AP}; memcpy(p.peer_addr, all, 6); air = !esp_now_init() && !esp_now_register_recv_cb(heard) && !esp_now_add_peer(&p); }
        if (!speak && air) { esp_now_deinit(); air = false; }
    }
    last = *c;
}
bool radio_start(void) {
    came = xQueueCreate(24, sizeof(Packet)); if (!came || esp_netif_init() || esp_event_loop_create_default() || !esp_netif_create_default_wifi_ap()) return false;
    wifi_init_config_t w = WIFI_INIT_CONFIG_DEFAULT(); if (esp_wifi_init(&w) || esp_wifi_set_storage(WIFI_STORAGE_RAM) || esp_wifi_set_mode(WIFI_MODE_AP)) return false;
    esp_event_handler_instance_register(WIFI_EVENT, ESP_EVENT_ANY_ID, event, NULL, NULL); radio_apply(&station.c);
    return (station.c.flags & (SM_WIFI | SM_AIR)) ? on : true;
}
