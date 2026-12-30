#include "wingsuit_mac.h"

#include <stddef.h>

int32_t ws_mac_ping(void) { return 0; }
int32_t ws_mac_permissions_check(void) { return 0; }
int32_t ws_mac_permissions_request(void) { return 0; }
int32_t ws_mac_screen_locked(void) { return 0; }
int32_t ws_mac_frontmost_pid(void) { return 0; }
int32_t ws_mac_find_app_pid(const char *name) {
    (void)name;
    return 0;
}
int32_t ws_mac_open_app(const char *name, int32_t background) {
    (void)name;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_open_url(const char *url) {
    (void)url;
    return WS_ERR_FAILED;
}
int64_t ws_mac_now_ms(void) { return 0; }
void ws_mac_sleep_ms(int32_t ms) { (void)ms; }

int32_t ws_mac_ax_snapshot(int32_t target_pid, char *out_json, int32_t cap) {
    (void)target_pid;
    (void)out_json;
    (void)cap;
    return WS_ERR_FAILED;
}

int32_t ws_mac_ax_press(int32_t slot) {
    (void)slot;
    return WS_ERR_FAILED;
}
int32_t ws_mac_click(double x, double y, int32_t button, int32_t count, int32_t target_pid, int32_t background) {
    (void)x;
    (void)y;
    (void)button;
    (void)count;
    (void)target_pid;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_hover(double x, double y) {
    (void)x;
    (void)y;
    return WS_ERR_FAILED;
}
int32_t ws_mac_drag(double x0, double y0, double x1, double y1, int32_t target_pid, int32_t background) {
    (void)x0;
    (void)y0;
    (void)x1;
    (void)y1;
    (void)target_pid;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_scroll(double x, double y, int32_t has_point, int32_t dx, int32_t dy, int32_t target_pid, int32_t background) {
    (void)x;
    (void)y;
    (void)has_point;
    (void)dx;
    (void)dy;
    (void)target_pid;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_type_unicode(const char *utf8, int32_t target_pid, int32_t background) {
    (void)utf8;
    (void)target_pid;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_key_combo(const char *combo, int32_t target_pid, int32_t background) {
    (void)combo;
    (void)target_pid;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_fill_slot(int32_t slot, const char *utf8, int32_t target_pid, int32_t background) {
    (void)slot;
    (void)utf8;
    (void)target_pid;
    (void)background;
    return WS_ERR_FAILED;
}
int32_t ws_mac_select_slot(int32_t slot, const char *option) {
    (void)slot;
    (void)option;
    return WS_ERR_FAILED;
}
int32_t ws_mac_press_menu(const char *path, int32_t target_pid) {
    (void)path;
    (void)target_pid;
    return WS_ERR_FAILED;
}
int32_t ws_mac_press_shortcut(const char *combo, int32_t target_pid, char *out_path, int32_t cap) {
    (void)combo;
    (void)target_pid;
    (void)out_path;
    (void)cap;
    return WS_ERR_FAILED;
}
int32_t ws_mac_menu_meaning(const char *combo, int32_t target_pid, char *out_path, int32_t cap) {
    (void)combo;
    (void)target_pid;
    (void)out_path;
    (void)cap;
    return WS_ERR_FAILED;
}
int32_t ws_mac_combo_parse(const char *combo, int32_t *out_code, int64_t *out_flags) {
    (void)combo;
    if (out_code)
        *out_code = 0;
    if (out_flags)
        *out_flags = 0;
    return WS_ERR_FAILED;
}
int32_t ws_mac_owner_name(double x, double y, char *out, int32_t cap) {
    (void)x;
    (void)y;
    (void)out;
    (void)cap;
    return WS_ERR_FAILED;
}

int32_t ws_mac_screen_start(int32_t max_long_edge) {
    (void)max_long_edge;
    return WS_ERR_FAILED;
}
int32_t ws_mac_screen_capture_rgba(uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    (void)out;
    (void)cap;
    if (out_w)
        *out_w = 0;
    if (out_h)
        *out_h = 0;
    return WS_ERR_FAILED;
}
int32_t ws_mac_screen_change_count(void) { return 0; }
int32_t ws_mac_screen_mark(void) { return 0; }
void ws_mac_screen_stop(void) {}
double ws_mac_screen_scale(void) { return 0.0; }
void ws_mac_screen_focus(double x, double y, double w, double h) {
    (void)x;
    (void)y;
    (void)w;
    (void)h;
}
int32_t ws_mac_window_capture_rgba(int32_t pid, double *x, double *y, double *w, double *h, int32_t max_long_edge,
                                   uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    (void)pid;
    (void)x;
    (void)y;
    (void)w;
    (void)h;
    (void)max_long_edge;
    (void)out;
    (void)cap;
    if (out_w)
        *out_w = 0;
    if (out_h)
        *out_h = 0;
    return WS_ERR_FAILED;
}

int32_t ws_mac_watchdog_start(void) { return WS_ERR_FAILED; }
int32_t ws_mac_watchdog_is_listening(void) { return 0; }
int32_t ws_mac_watchdog_is_stopped(void) { return 0; }
int32_t ws_mac_watchdog_human_active(int32_t within_ms) {
    (void)within_ms;
    return 0;
}
void ws_mac_watchdog_stop(void) {}
void ws_mac_watchdog_reset(void) {}
void ws_mac_watchdog_shutdown(void) {}
int32_t ws_mac_watchdog_await_approval(int32_t timeout_ms) {
    (void)timeout_ms;
    return 0;
}
int32_t ws_mac_watchdog_ptt_down(void) { return 0; }

void ws_mac_overlay_show(void) {}
void ws_mac_overlay_ping(double x, double y, const char *label) {
    (void)x;
    (void)y;
    (void)label;
}
void ws_mac_overlay_caption(const char *text) { (void)text; }
void ws_mac_overlay_hide(void) {}

int32_t ws_mac_mic_permission(void) { return 0; }
int32_t ws_mac_mic_start(void) { return WS_ERR_FAILED; }
int32_t ws_mac_mic_read(float *out, int32_t max_samples) {
    (void)out;
    (void)max_samples;
    return WS_ERR_FAILED;
}
int32_t ws_mac_mic_available(void) { return 0; }
void ws_mac_mic_stop(void) {}

int32_t ws_mac_selftest(void) { return 0; }
int32_t ws_mac_ax_fixture(char *out_json, int32_t cap) {
    (void)out_json;
    (void)cap;
    return WS_ERR_FAILED;
}

int32_t ws_mac_list_windows(char *out, int32_t cap) {
    if (!out || cap < 3) return 0;
    out[0] = '['; out[1] = ']'; out[2] = 0;
    return 2;
}
int32_t ws_mac_clipboard_read(char *out, int32_t cap) {
    if (out && cap > 0) *out = 0;
    return 0;
}
void ws_mac_tts_speak(const char *text) { (void)text; }
int32_t ws_mac_tts_is_speaking(void) { return 0; }
void ws_mac_tts_stop(void) {}
void ws_mac_overlay_spotlight(double x, double y, double w, double h, const char *label, int32_t ms) {
    (void)w; (void)h; (void)ms;
    ws_mac_overlay_ping(x, y, label);
}
void ws_mac_screen_origin(double *x, double *y) {
    if (x) *x = 0;
    if (y) *y = 0;
}
int32_t ws_mac_screen_start_display(int32_t edge, int32_t index) {
    (void)index;
    return ws_mac_screen_start(edge);
}
int32_t ws_mac_ax_snapshot_window(int32_t pid, int32_t window_id, char *out, int32_t cap) {
    (void)window_id;
    return ws_mac_ax_snapshot(pid, out, cap);
}
int32_t ws_mac_window_capture_id_rgba(int32_t id, double *x, double *y, double *w, double *h, int32_t edge,
                                      uint8_t *out, int32_t cap, int32_t *pw, int32_t *ph) {
    return ws_mac_window_capture_rgba(id, x, y, w, h, edge, out, cap, pw, ph);
}
