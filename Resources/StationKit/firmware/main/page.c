#include "board.h"
#include "esp_http_server.h"
#include <stdlib.h>
#include <string.h>

// For someone on this Wi-Fi who does not have the app: the files that the owner has opened to everyone, and nothing else.
static httpd_handle_t server;
static void quoted(char *out, size_t cap, const char *s) { size_t n = 0; for (; *s && n + 7 < cap; s++) { const char *e = *s == '<' ? "&lt;" : *s == '&' ? "&amp;" : *s == '"' ? "&quot;" : *s == '>' ? "&gt;" : NULL; if (e) { strcpy(out + n, e); n += strlen(e); } else out[n++] = *s; } out[n] = 0; }
static esp_err_t front(httpd_req_t *r) {
    char *b = malloc(900); if (!b) return ESP_FAIL; char name[200]; LOCK; quoted(name, sizeof name, station.c.name); UNLOCK;
    httpd_resp_set_type(r, "text/html; charset=utf-8"); httpd_resp_set_hdr(r, "Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'");
    snprintf(b, 900, "<!doctype html><meta name=viewport content='width=device-width'><title>%s</title><style>:root{color-scheme:light dark}body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:34em;margin:12vh auto;padding:0 22px}h1{font-size:34px;letter-spacing:-.02em;margin:0 0 28px}a{display:flex;justify-content:space-between;gap:20px;padding:15px 0;color:inherit;text-decoration:none;border-top:1px solid #8883}small{opacity:.6;white-space:nowrap}</style><h1>%s</h1>", name, name); httpd_resp_sendstr_chunk(r, b);
    static sm_file f; char title[300], id[17]; int shown = 0;
    for (int i = 0;; i++) { LOCK; bool more = i < station.files, open = more && station.shelf[i].flags & SM_PUBLIC && shelf_meta(&station, station.shelf[i].id, &f); UNLOCK; if (!more) break; if (!open) continue; shown++; quoted(title, sizeof title, f.title[0] ? f.title : f.name); sm_hex(f.id, 8, id); snprintf(b, 900, "<a href='/f/%s'>%s<small>%lu KB</small></a>", id, title, (unsigned long)(f.size + 1023) / 1024); httpd_resp_sendstr_chunk(r, b); }
    if (!shown) httpd_resp_sendstr_chunk(r, "<p>There is nothing on this shelf yet.</p>"); free(b); return httpd_resp_sendstr_chunk(r, NULL);
}
static esp_err_t file(httpd_req_t *r) {
    uint8_t id[8]; const char *s = r->uri + 3; if (strlen(s) != 16) return httpd_resp_send_404(r); for (int i = 0; i < 8; i++) { unsigned v; if (sscanf(s + 2 * i, "%2x", &v) != 1) return httpd_resp_send_404(r); id[i] = v; }
    static sm_file f; LOCK; int at = shelf_find(&station, id); bool open = at >= 0 && station.shelf[at].flags & SM_PUBLIC && shelf_meta(&station, id, &f); UNLOCK; if (!open) return httpd_resp_send_404(r);
    // Always as a download: a page that someone put on the shelf does not run here.
    char how[180], name[49]; size_t k = 0; for (const char *c = f.name; *c && k < 48; c++) name[k++] = (*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') || *c == '.' || *c == '-' ? *c : '_'; name[k] = 0;
    snprintf(how, sizeof how, "attachment; filename=\"%s\"", name); httpd_resp_set_type(r, "application/octet-stream"); httpd_resp_set_hdr(r, "Content-Disposition", how); httpd_resp_set_hdr(r, "X-Content-Type-Options", "nosniff");
    uint8_t *b = malloc(2048); if (!b) return ESP_FAIL; esp_err_t e = ESP_OK; uint32_t size = f.size;
    for (uint32_t p = 0; p < size && !e;) { size_t n = 2048; LOCK; int bad = shelf_read(&station, id, p, b, &n); if (!bad) station.bytes_out += n; UNLOCK; if (bad || !n) { e = ESP_FAIL; break; } e = httpd_resp_send_chunk(r, (char *)b, n); p += n; }
    free(b); return e ? e : httpd_resp_send_chunk(r, NULL, 0);
}
void page_apply(bool on) {
    if (on == (server != NULL)) return; if (!on) { httpd_stop(server); server = NULL; return; }
    httpd_config_t c = HTTPD_DEFAULT_CONFIG(); c.uri_match_fn = httpd_uri_match_wildcard; c.max_open_sockets = 3; c.lru_purge_enable = true; c.stack_size = 6144; if (httpd_start(&server, &c)) { server = NULL; return; }
    httpd_register_uri_handler(server, &(httpd_uri_t){.uri = "/", .method = HTTP_GET, .handler = front}); httpd_register_uri_handler(server, &(httpd_uri_t){.uri = "/f/*", .method = HTTP_GET, .handler = file});
}
