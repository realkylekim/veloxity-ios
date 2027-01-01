#pragma once
#include "sm.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
extern sm_station station;
extern SemaphoreHandle_t station_lock;
#define LOCK xSemaphoreTake(station_lock, portMAX_DELAY)
#define UNLOCK xSemaphoreGive(station_lock)
#define STATION_PORT 7474
// lines.c: how phones reach the station
bool blue_start(void); void blue_rename(void); void blue_stop(void); int blue_clients(sm_client *out, int cap);
bool wire_start(void);
// radio.c: Wi-Fi and the air between stations
bool radio_start(void); void radio_apply(const sm_config *c); int radio_clients(sm_client *out, int cap); bool radio_send(const uint8_t *d, size_t n); void radio_drain(void);
// page.c: what a browser on this Wi-Fi sees
void page_apply(bool on);
