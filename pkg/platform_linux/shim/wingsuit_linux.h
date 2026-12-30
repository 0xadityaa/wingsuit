#ifndef WINGSUIT_LINUX_H
#define WINGSUIT_LINUX_H
#include <stdint.h>

// Status calls return 1 on success, 0 on failure. JSON calls return byte
// length excluding the terminating NUL, or 0 on error (including overflow).
int32_t ws_linux_pointer(int32_t *x, int32_t *y);
int32_t ws_linux_ping(void);
int32_t ws_linux_display_open(const char *name);
void ws_linux_display_close(void);
int32_t ws_linux_screen_size(int32_t *w, int32_t *h);
int32_t ws_linux_list_windows(char *out_json, int32_t cap);
int32_t ws_linux_active_window(char *out, int32_t cap);
int32_t ws_linux_list_vault_rects(char *out, int32_t cap);
int32_t ws_linux_capture_rgba(uint8_t *out, int32_t cap, int32_t *w, int32_t *h);
int32_t ws_linux_click(double x, double y, int32_t button, int32_t count);
int32_t ws_linux_hover(double x, double y);
int32_t ws_linux_drag(double x, double y, double x1, double y1);
int32_t ws_linux_scroll(double x, double y, int32_t has_point, int32_t dx, int32_t dy);
int32_t ws_linux_type_text(const char *utf8);
int32_t ws_linux_key_combo(const char *combo);
int32_t ws_linux_install_sigusr1(void);
int32_t ws_linux_sigusr1_fired(void);
void ws_linux_sigusr1_clear(void);
int32_t ws_linux_input_changed(void);
#endif
