/// C surface of the macOS body: accessibility, synthetic input, screen capture, kill switch,
/// overlay, and microphone. Every function is safe to call from any thread.
///
/// Strings are NUL-terminated UTF-8. Points use the top-left origin of the main display.
/// Unless a comment says otherwise, a result is WS_OK / WS_UNVERIFIED or a negative WS_ERR_*.
#ifndef WINGSUIT_MAC_H
#define WINGSUIT_MAC_H
#include <stdint.h>

/// "WING": stamped on every synthetic event so the watchdog can tell the agent from the person.
#define WS_EVENT_TAG 0x57494E47

enum {
    WS_OK = 0,
    WS_UNVERIFIED = 1,       /// Sent, but the app gave no way to confirm the effect.
    WS_ERR_ARG = -1,
    WS_ERR_PERMISSION = -2,
    WS_ERR_NOT_FOUND = -3,
    WS_ERR_OCCLUDED = -4,    /// Another app owns the window at that point; nothing was sent.
    WS_ERR_NOT_FRONT = -5,   /// Keys would have gone to another app, so they were withheld.
    WS_ERR_FOCUS = -6,
    WS_ERR_READBACK = -7,    /// Typed, but the field shows something else.
    WS_ERR_TIMEOUT = -8,
    WS_ERR_BUFFER = -9,
    WS_ERR_STOPPED = -10,    /// The person stopped the run.
    WS_ERR_FAILED = -11,
    WS_ERR_LOCKED = -12,
    WS_ERR_NOT_RUNNING = -13,
};

enum { WS_PERM_AX = 1, WS_PERM_SCREEN = 2, WS_PERM_INPUT = 4 };

// ---- Permissions & lifecycle ----
int32_t ws_mac_ping(void);                 /// Always 1.
int32_t ws_mac_permissions_check(void);    /// WS_PERM_* bits; never prompts.
int32_t ws_mac_permissions_request(void);  /// Shows the system prompts; returns the current bits.
int32_t ws_mac_screen_locked(void);        /// 1 or 0.
int32_t ws_mac_frontmost_pid(void);        /// 0 when unknown.
int32_t ws_mac_find_app_pid(const char *name); /// By name or bundle id; 0 when not running.
int32_t ws_mac_open_app(const char *name, int32_t background);
int32_t ws_mac_open_url(const char *url);  /// http and https only.
int64_t ws_mac_now_ms(void);               /// Monotonic.
/// Sleep. On the main thread this also runs the run loop, which is what draws the overlay.
void ws_mac_sleep_ms(int32_t ms);

// ---- Accessibility snapshot ----
/// Reads `target_pid` (<= 0: the frontmost app) and writes JSON. Returns bytes written, without
/// the NUL. Replaces the slot table that the *_slot calls and ws_mac_ax_press use.
int32_t ws_mac_ax_snapshot(int32_t target_pid, char *out_json, int32_t cap);

// ---- Hands ----
// `target_pid` <= 0 means the frontmost app. `background` != 0 delivers keys straight to the
// target and hands focus back after a pointer action.
int32_t ws_mac_ax_press(int32_t slot);
int32_t ws_mac_click(double x, double y, int32_t button, int32_t count, int32_t target_pid, int32_t background);
int32_t ws_mac_hover(double x, double y);
int32_t ws_mac_drag(double x0, double y0, double x1, double y1, int32_t target_pid, int32_t background);
/// Lines to scroll the view: `dy` > 0 is down, `dx` > 0 is right.
int32_t ws_mac_scroll(double x, double y, int32_t has_point, int32_t dx, int32_t dy, int32_t target_pid, int32_t background);
int32_t ws_mac_type_unicode(const char *utf8, int32_t target_pid, int32_t background);
int32_t ws_mac_key_combo(const char *combo, int32_t target_pid, int32_t background);
/// Focus, select all, type, read back. Never submits: a newline is a space in a one-line field
/// and Shift-Return elsewhere.
int32_t ws_mac_fill_slot(int32_t slot, const char *utf8, int32_t target_pid, int32_t background);
int32_t ws_mac_select_slot(int32_t slot, const char *option);
int32_t ws_mac_press_menu(const char *path, int32_t target_pid);
/// Both return the byte length of the "File > Save" path written to `out_path`.
int32_t ws_mac_press_shortcut(const char *combo, int32_t target_pid, char *out_path, int32_t cap);
int32_t ws_mac_menu_meaning(const char *combo, int32_t target_pid, char *out_path, int32_t cap);
/// Pure: parse a combo into a virtual key code and CGEventFlags.
int32_t ws_mac_combo_parse(const char *combo, int32_t *out_code, int64_t *out_flags);
/// Name of the app whose window is on top at a point. Returns its byte length; 0 when none.
int32_t ws_mac_owner_name(double x, double y, char *out, int32_t cap);

// ---- Screen ----
int32_t ws_mac_list_windows(char *out_json, int32_t cap);
int32_t ws_mac_clipboard_read(char *out, int32_t cap);
void ws_mac_tts_speak(const char *utf8);
int32_t ws_mac_tts_is_speaking(void);
void ws_mac_tts_stop(void);
void ws_mac_overlay_spotlight(double x, double y, double w, double h, const char *label, int32_t duration_ms);
int32_t ws_mac_ax_snapshot_window(int32_t target_pid, int32_t window_id, char *out_json, int32_t cap);
void ws_mac_screen_origin(double *x, double *y);
int32_t ws_mac_screen_start_display(int32_t max_long_edge, int32_t display_index);
int32_t ws_mac_window_capture_id_rgba(int32_t window_id, double *x, double *y, double *w, double *h, int32_t max_long_edge,
                                      uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h);
int32_t ws_mac_screen_start(int32_t max_long_edge);
/// Newest frame of the main display. Returns bytes written; WS_ERR_BUFFER still sets the size.
int32_t ws_mac_screen_capture_rgba(uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h);
/// Frames so far that differ visibly from the one before.
int32_t ws_mac_screen_change_count(void);
int32_t ws_mac_screen_mark(void);
void ws_mac_screen_stop(void);
/// Screen points per captured pixel; 0 when the stream is not running.
double ws_mac_screen_scale(void);
/// Count changes only inside this rect; an empty rect means the whole display.
void ws_mac_screen_focus(double x, double y, double w, double h);
/// One frame of a single window, even when it is covered. The rect goes in as the window to look
/// for and comes back as the rect captured.
int32_t ws_mac_window_capture_rgba(int32_t pid, double *x, double *y, double *w, double *h, int32_t max_long_edge,
                                   uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h);

// ---- Watchdog ----
int32_t ws_mac_watchdog_start(void);
int32_t ws_mac_watchdog_is_listening(void);
int32_t ws_mac_watchdog_is_stopped(void);
int32_t ws_mac_watchdog_human_active(int32_t within_ms);
/// Raise the stop flag, as Esc-Esc does. Listening continues.
void ws_mac_watchdog_stop(void);
/// Clear the stop flag.
void ws_mac_watchdog_reset(void);
/// Remove the event tap.
void ws_mac_watchdog_shutdown(void);
/// 1 only for Option+Y on a real keyboard, not posted by a program. Escape, a stop, a timeout, or no event tap is 0.
int32_t ws_mac_watchdog_await_approval(int32_t timeout_ms);
int32_t ws_mac_watchdog_ptt_down(void);

// ---- Overlay ----
void ws_mac_overlay_show(void);
void ws_mac_overlay_ping(double x, double y, const char *label);
void ws_mac_overlay_caption(const char *text); /// Empty clears it.
void ws_mac_overlay_hide(void);

// ---- Microphone ----
/// 0 not asked, 1 restricted, 2 denied, 3 allowed. Never prompts.
int32_t ws_mac_mic_permission(void);
int32_t ws_mac_mic_start(void);
/// Takes up to `max_samples` of 16 kHz mono; returns the count. WS_ERR_NOT_RUNNING once stopped and drained.
int32_t ws_mac_mic_read(float *out, int32_t max_samples);
int32_t ws_mac_mic_available(void);
void ws_mac_mic_stop(void);

// ---- Self checks ----
/// Runs the pure logic on made-up data: nothing is posted, captured, or shown.
/// 0 when all pass, otherwise the number of the first failed check.
int32_t ws_mac_selftest(void);
/// JSON for a made-up login sheet, through the same code as a real snapshot.
int32_t ws_mac_ax_fixture(char *out_json, int32_t cap);
#endif
