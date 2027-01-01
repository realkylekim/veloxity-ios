#include "board.h"
#include "driver/gpio.h"
#include "esp_app_desc.h"
#include "esp_flash.h"
#include "esp_heap_caps.h"
#include "esp_mac.h"
#include "esp_ota_ops.h"
#include "esp_pm.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "esp_vfs_fat.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include "sdkconfig.h"
#include "soc/soc_caps.h"
#include <stdio.h>
#include <string.h>
#if SOC_TEMP_SENSOR_SUPPORTED
#include "driver/temperature_sensor.h"
static temperature_sensor_handle_t warmth;
#endif
#if __has_include("release_key.h")
#include "release_key.h"
#define RELEASE station_release_key
#else
#define RELEASE NULL
#endif

sm_station station; SemaphoreHandle_t station_lock;
static nvs_handle_t kept; static esp_ota_handle_t writing; static const esp_partition_t *target; static volatile int blinks;

static uint64_t b_now(void *c) { return esp_timer_get_time() / 1000; }
static size_t b_load(void *c, const char *n, void *o, size_t cap) { size_t m = 0; if (nvs_get_blob(kept, n, NULL, &m) || m > cap) return 0; return nvs_get_blob(kept, n, o, &m) ? 0 : m; }
static bool b_save(void *c, const char *n, const void *d, size_t m) { return !nvs_set_blob(kept, n, d, m) && !nvs_commit(kept); }
static void b_erase(void *c) { nvs_erase_all(kept); nvs_commit(kept); }
static void b_space(void *c, uint64_t *t, uint64_t *f) { if (esp_vfs_fat_info("/store", t, f)) *t = *f = 0; }
static void b_heap(void *c, uint32_t *f, uint32_t *l) { *f = esp_get_free_heap_size(); *l = esp_get_minimum_free_heap_size(); }
static int b_clients(void *c, sm_client *o, int cap) { int n = radio_clients(o, cap); return n + blue_clients(o + n, cap - n); }
static void b_power(void *c, sm_power *p) { p->known = false; }   // these boards have nothing that measures it
static bool b_warm(void *c, float *w) {
#if SOC_TEMP_SENSOR_SUPPORTED
    return warmth && !temperature_sensor_get_celsius(warmth, w);
#else
    return false;
#endif
}
static const char *b_woke(void *c) {
    switch (esp_reset_reason()) { case ESP_RST_POWERON: return "power"; case ESP_RST_SW: return "restart"; case ESP_RST_PANIC: return "crash"; case ESP_RST_INT_WDT: case ESP_RST_TASK_WDT: case ESP_RST_WDT: return "stuck"; case ESP_RST_BROWNOUT: return "weak power"; default: return "reset"; }
}
static void b_apply(void *c, const sm_config *g) { radio_apply(g); blue_rename(); page_apply(g->flags & SM_WEB); }
static bool b_radio(void *c, const uint8_t *d, size_t n) { return radio_send(d, n); }
static bool b_fb(void *c, uint32_t n) { target = esp_ota_get_next_update_partition(NULL); return target && n <= target->size && !esp_ota_begin(target, OTA_WITH_SEQUENTIAL_WRITES, &writing); }
static bool b_fw(void *c, uint32_t at, const uint8_t *d, size_t n) { return !esp_ota_write(writing, d, n); }
static bool b_fe(void *c, bool good) { if (!good) { esp_ota_abort(writing); return false; } return !esp_ota_end(writing) && !esp_ota_set_boot_partition(target); }
static void b_slots(void *c, sm_slots *s) {
    esp_ota_img_states_t state; const esp_partition_t *now = esp_ota_get_running_partition(), *other = esp_ota_get_next_update_partition(NULL); esp_app_desc_t d;
    strlcpy(s->running, esp_app_get_description()->version, sizeof s->running); s->build = STATION_NUMBER; s->trial = !esp_ota_get_state_partition(now, &state) && state == ESP_OTA_IMG_PENDING_VERIFY;
    if (other && !esp_ota_get_partition_description(other, &d)) { strlcpy(s->other, d.version, sizeof s->other); s->can_return = esp_ota_get_state_partition(other, &state) || (state != ESP_OTA_IMG_INVALID && state != ESP_OTA_IMG_ABORTED); }
}
static bool b_back(void *c) { sm_slots s = {0}; b_slots(c, &s); return s.can_return && !esp_ota_set_boot_partition(esp_ota_get_next_update_partition(NULL)); }
static void b_restart(void *c) { esp_restart(); }
#if CONFIG_STATION_LED >= 0
static void b_blink(void *c) { blinks = 20; }
#endif

/// Told over USB, to whoever holds the board in their hands. The code is only there while nobody owns the station.
static void introduce(void) {
    char id[17]; LOCK; sm_hex(station.id, 8, id); bool claimed = sm_claimed(&station);
    printf("\nSTATION {\"id\":\"%s\",\"name\":\"%s\",\"chip\":\"%s\",\"version\":\"%s\",\"build\":%d,\"claimed\":%s,\"code\":\"%s\"}\n", id, claimed ? "" : station.c.name, station.b.chip, station.b.version, (int)station.b.build, claimed ? "true" : "false", claimed ? "" : station.code); UNLOCK; fflush(stdout);
}
static void tend(void *unused) {
    uint32_t turn = 0; bool trial = true;
#if CONFIG_STATION_BUTTON >= 0
    uint32_t held = 0; bool opened = false;
#endif
    for (;;) {
        vTaskDelay(pdMS_TO_TICKS(50)); turn++; radio_drain(); LOCK; sm_tick(&station); UNLOCK;
        if (turn == 40 || (turn % 200 == 0 && turn < 6000)) introduce();
        // It has run for twenty seconds with everything on. A build that cannot do that is left again by itself.
        if (trial && turn == 400) { trial = false; esp_ota_mark_app_valid_cancel_rollback(); }
#if CONFIG_STATION_BUTTON >= 0
        if (gpio_get_level(CONFIG_STATION_BUTTON) == 0) held++; else { held = 0; opened = false; }
        if (held == 60 && !opened) { opened = true; LOCK; sm_open_claim(&station); UNLOCK; blinks = 6; }
        if (held == 300) { LOCK; while (station.letters) mail_drop(&station, 0); while (station.files) shelf_drop(&station, station.shelf[0].id); b_erase(NULL); UNLOCK; esp_restart(); }   // fifteen seconds: everything is erased
#endif
#if CONFIG_STATION_LED >= 0
        if (blinks && turn % 4 == 0) { blinks--; gpio_set_level(CONFIG_STATION_LED, blinks & 1); }
#endif
    }
}
static bool fail(const char *what) { printf("\nSTATION-FAILED {\"part\":\"%s\"}\n", what); fflush(stdout); return false; }
static bool begin(void) {
    esp_err_t e = nvs_flash_init(); if (e == ESP_ERR_NVS_NO_FREE_PAGES || e == ESP_ERR_NVS_NEW_VERSION_FOUND) { nvs_flash_erase(); e = nvs_flash_init(); } if (e || nvs_open("station", NVS_READWRITE, &kept)) return fail("settings");
    static wl_handle_t wear; const esp_vfs_fat_mount_config_t how = {.format_if_mount_failed = true, .max_files = 6, .allocation_unit_size = 4096}; if (esp_vfs_fat_spiflash_mount_rw_wl("/store", "store", &how, &wear)) return fail("storage");
    if (!sm_crypto_start()) return fail("keys");
#if SOC_TEMP_SENSOR_SUPPORTED
    temperature_sensor_config_t range = TEMPERATURE_SENSOR_CONFIG_DEFAULT(-10, 80); if (temperature_sensor_install(&range, &warmth) || temperature_sensor_enable(warmth)) warmth = NULL;
#endif
    bool roomy = heap_caps_get_total_size(MALLOC_CAP_SPIRAM) > 0;
    sm_board b = {.chip = CONFIG_IDF_TARGET, .model = CONFIG_STATION_MODEL, .version = esp_app_get_description()->version, .build = STATION_NUMBER, .radios = SM_WIFI | SM_BLUE | SM_AIR, .folder = "/store", .release = RELEASE, .letters = roomy ? 512 : 120, .files = roomy ? 256 : 64,
        .now = b_now, .load = b_load, .save = b_save, .erase = b_erase, .space = b_space, .heap = b_heap, .clients = b_clients, .power = b_power, .warmth = b_warm, .woke = b_woke, .apply = b_apply, .radio = b_radio, .fw_begin = b_fb, .fw_write = b_fw, .fw_end = b_fe, .slots = b_slots, .go_back = b_back, .restart = b_restart,
#if CONFIG_STATION_LED >= 0
        .blink = b_blink,
#endif
    };
    if (!sm_start(&station, &b)) return fail("station");
    if (!radio_start()) return fail("wifi"); if (!blue_start()) return fail("bluetooth"); if (!wire_start()) return fail("lines"); page_apply(station.c.flags & SM_WEB); return true;
}
void app_main(void) {
    station_lock = xSemaphoreCreateMutex();
#if CONFIG_STATION_BUTTON >= 0
    gpio_config(&(gpio_config_t){.pin_bit_mask = 1ULL << CONFIG_STATION_BUTTON, .mode = GPIO_MODE_INPUT, .pull_up_en = GPIO_PULLUP_ENABLE});
#endif
#if CONFIG_STATION_LED >= 0
    gpio_config(&(gpio_config_t){.pin_bit_mask = 1ULL << CONFIG_STATION_LED, .mode = GPIO_MODE_OUTPUT});
#endif
    if (!begin()) {   // a new build that does not start is left for the one before it
        esp_ota_mark_app_invalid_rollback_and_reboot(); vTaskDelay(pdMS_TO_TICKS(10000)); esp_restart();
    }
    xTaskCreate(tend, "tend", 8192, NULL, 5, NULL);
}
