#define _POSIX_C_SOURCE 200809L
#include "wingsuit_linux.h"

#ifndef WINGSUIT_HAS_X11
#ifdef __linux__
#define WINGSUIT_HAS_X11 1
#else
#define WINGSUIT_HAS_X11 0
#endif
#endif

#if WINGSUIT_HAS_X11
int32_t ws_linux_ping(void) { return 1; }
#include <X11/XKBlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>
#include <X11/extensions/XShm.h>
#include <X11/extensions/XTest.h>
#include <X11/keysym.h>
#include <ctype.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <sys/ipc.h>
#include <sys/shm.h>

// Single-threaded, like the non-shareable Blood service.
static Display *d;
static Window root;
static int xerr, have_sample, have_test, try_shm;
static XErrorHandler previous;
static volatile sig_atomic_t fired;

static void on_stop(int sig) {
    (void)sig;
    fired = 1;
}
int32_t ws_linux_install_sigusr1(void) {
    struct sigaction sa = {0};
    sa.sa_handler = on_stop;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESTART;
    return sigaction(SIGUSR1, &sa, NULL) == 0;
}
int32_t ws_linux_sigusr1_fired(void) { return fired != 0; }
void ws_linux_sigusr1_clear(void) { fired = 0; }

static int trap(Display *display, XErrorEvent *event) {
    if (display != d && previous)
        return previous(display, event);
    xerr = event->error_code;
    return 0;
}

int32_t ws_linux_pointer(int32_t *x, int32_t *y) {
    Window r, child;
    int wx, wy;
    unsigned state;
    return d && x && y && XQueryPointer(d, root, &r, &child, x, y, &wx, &wy, &state);
}

static int input_dirty = 0;
static int sample_input(void) {
    static int px, py;
    static unsigned mask;
    static char keys[32];
    int x, y, wx, wy;
    unsigned state;
    Window r, child;
    char sample[32];
    if (!d || !XQueryPointer(d, root, &r, &child, &x, &y, &wx, &wy, &state))
        return 0;
    XQueryKeymap(d, sample);
    int changed = have_sample && (px != x || py != y || state != mask || memcmp(keys, sample, 32));
    memcpy(keys, sample, 32);
    px = x;
    py = y;
    mask = state;
    have_sample = 1;
    return changed;
}

int32_t ws_linux_input_changed(void) {
    input_dirty |= sample_input();
    int changed = input_dirty;
    input_dirty = 0;
    return changed;
}

void ws_linux_display_close(void) {
    if (!d)
        return;
    XCloseDisplay(d);
    XSetErrorHandler(previous);
    d = NULL;
    have_sample = 0;
}

int32_t ws_linux_display_open(const char *name) {
    int ev, err, major, minor;
    ws_linux_display_close();
    d = XOpenDisplay(name && *name ? name : NULL);
    if (!d)
        return 0;
    previous = XSetErrorHandler(trap);
    root = DefaultRootWindow(d);
    try_shm = XShmQueryExtension(d);
    have_test = XTestQueryExtension(d, &ev, &err, &major, &minor);
    sample_input();
    return 1;
}

int32_t ws_linux_screen_size(int32_t *w, int32_t *h) {
    XWindowAttributes a;
    if (!d || !w || !h || !XGetWindowAttributes(d, root, &a))
        return 0;
    *w = a.width;
    *h = a.height;
    return 1;
}

typedef struct {
    char *s;
    int cap, n;
} Json;
static void append(Json *j, const char *fmt, ...) {
    if (j->n < 0)
        return;
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(j->s + j->n, j->cap - j->n, fmt, ap);
    va_end(ap);
    j->n = n < 0 || n >= j->cap - j->n ? -1 : j->n + n;
}
static void quote(Json *j, const char *s) {
    append(j, "\"");
    for (; *s; ++s) {
        unsigned c = (unsigned char)*s;
        if (c < 32 || c == '"' || c == '\\')
            append(j, "\\u%04x", c);
        else
            append(j, "%c", (int)c);
    }
    append(j, "\"");
}

// Xlib expands format-32 values to native longs, even on LP64.
static unsigned char *property(Window win, const char *key, Atom type, int bits, unsigned long *n) {
    Atom actual;
    int format;
    unsigned long left;
    unsigned char *data = NULL;
    *n = 0;
    if (XGetWindowProperty(d, win, XInternAtom(d, key, False), 0, 65536, False, type, &actual,
                           &format, n, &left, &data) != Success ||
        left || (actual && (format != bits || (type && actual != type)))) {
        xerr = BadValue;
        XFree(data);
        *n = 0;
        return NULL;
    }
    return data;
}
static unsigned long number(Window win, const char *key, Atom type) {
    unsigned long n;
    unsigned char *p = property(win, key, type, 32, &n);
    unsigned long v = n ? *(unsigned long *)p : 0;
    XFree(p);
    return v;
}
static int vault(const char *s) {
    static const char *names[] = {"keepassxc",  "1password", "bitwarden",     "seahorse",
                                  "kde wallet", "kwallet",   "gnome-keyring",
                                  "keepass", "pinentry", "gcr-prompter", "lastpass", "enpass", "proton pass", "protonpass", NULL};
    if (!s)
        return 0;
    for (; *s; ++s)
        for (int i = 0; names[i]; ++i)
            if (!strncasecmp(s, names[i], strlen(names[i])))
                return 1;
    return 0;
}
static void rect(Json *j, int x, int y, int w, int h) {
    append(j, "{\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}", x, y, w, h);
}
static void describe(Window win, Json *j, int masks) {
    XWindowAttributes a;
    Window child;
    int x, y;
    if (!XGetWindowAttributes(d, win, &a) || a.map_state != IsViewable)
        return;
    if (!XTranslateCoordinates(d, win, root, 0, 0, &x, &y, &child)) {
        xerr = BadWindow;
        return;
    }
    XClassHint cls = {0};
    XGetClassHint(d, win, &cls);
    unsigned long n, pid = number(win, "_NET_WM_PID", XA_CARDINAL);
    char *title = (char *)property(win, "_NET_WM_NAME", AnyPropertyType, 8, &n);
    if (!n) {
        XFree(title);
        title = (char *)property(win, "WM_NAME", AnyPropertyType, 8, &n);
    }
    char path[64], proc[128] = "";
    if (pid) {
        snprintf(path, sizeof path, "/proc/%lu/comm", pid);
        FILE *fp = fopen(path, "r");
        if (fp) {
            if (fgets(proc, sizeof proc, fp))
                proc[strcspn(proc, "\n")] = 0;
            fclose(fp);
        }
    }
    const char *app = cls.res_class ? cls.res_class : (cls.res_name ? cls.res_name : "");
    int secret = vault(app) || vault(cls.res_name) || vault(title) || vault(proc);
    if (!masks) {
        if (j->n > 1)
            append(j, ",");
        if (j->n > 0)
            append(j, "{\"window_id\":%lu,", win);
        else
            append(j, "{");
        append(j, "\"pid\":%lu,\"wm_class\":", pid);
        quote(j, app);
        append(j, ",\"title\":");
        quote(j, secret ? "[redacted]" : (title ? title : ""));
        append(j, ",\"proc_name\":");
        quote(j, proc);
        append(j, ",\"frame\":");
        rect(j, x, y, a.width, a.height);
        append(j, "}");
    } else if (secret) {
        if (j->n > 1)
            append(j, ",");
        rect(j, x, y, a.width, a.height);
    }
    XFree(title);
    XFree(cls.res_name);
    XFree(cls.res_class);
}
int32_t ws_linux_active_window(char *out, int32_t cap) {
    if (!d || !out || cap <= 0)
        return 0;
    Json j = {out, cap, 0};
    xerr = 0;
    Window win = number(root, "_NET_ACTIVE_WINDOW", XA_WINDOW);
    if (!win) {
        int revert;
        XGetInputFocus(d, &win, &revert);
    }
    if (win && win != PointerRoot && win != root)
        describe(win, &j, 0);
    if (!j.n)
        append(&j, "{}");
    return !xerr && j.n > 0 ? j.n : 0;
}
int32_t ws_linux_list_windows(char *out, int32_t cap) {
    if (!d || !out || cap <= 0)
        return 0;
    Json j = {out, cap, 0};
    xerr = 0;
    unsigned long n;
    Window *wins = (Window *)property(root, "_NET_CLIENT_LIST", XA_WINDOW, 32, &n);
    append(&j, "[");
    for (unsigned long i = 0; i < n && j.n > 0; ++i)
        describe(wins[i], &j, 0);
    XFree(wins);
    append(&j, "]");
    return j.n > 0 ? j.n : 0;
}
int32_t ws_linux_list_vault_rects(char *out, int32_t cap) {
    if (!d || !out || cap <= 0)
        return 0;
    Json j = {out, cap, 0};
    xerr = 0;
    unsigned long n;
    Window *wins = (Window *)property(root, "_NET_CLIENT_LIST", XA_WINDOW, 32, &n);
    Window r, parent, *children = NULL;
    unsigned count;
    if (!XQueryTree(d, root, &r, &parent, &children, &count)) {
        XFree(wins);
        return 0;
    }
    append(&j, "[");
    for (unsigned long i = 0; i < n && !xerr && j.n > 0; ++i)
        describe(wins[i], &j, 1);
    // Override-redirect prompts may be absent from the managed client list.
    for (unsigned i = 0; i < count && !xerr && j.n > 0; ++i) {
        unsigned long k = 0;
        while (k < n && wins[k] != children[i])
            ++k;
        if (k == n)
            describe(children[i], &j, 1);
    }
    XFree(children);
    XFree(wins);
    append(&j, "]");
    return !xerr && j.n > 0 ? j.n : 0;
}

static XImage *shared_image(int w, int h, XShmSegmentInfo *shm) {
    if (!try_shm)
        return NULL;
    int screen = DefaultScreen(d);
    XImage *im = XShmCreateImage(d, DefaultVisual(d, screen), DefaultDepth(d, screen), ZPixmap,
                                 NULL, shm, w, h);
    if (!im)
        return NULL;
    shm->shmid = shmget(IPC_PRIVATE, (size_t)im->bytes_per_line * h, IPC_CREAT | 0600);
    if (shm->shmid >= 0) {
        shm->shmaddr = shmat(shm->shmid, NULL, 0);
        if (shm->shmaddr != (char *)-1) {
            im->data = shm->shmaddr;
            shm->readOnly = False;
            xerr = 0;
            int attached = XShmAttach(d, shm);
            // Attach can fail asynchronously when the server is in another IPC namespace.
            XSync(d, False);
            shmctl(shm->shmid, IPC_RMID, NULL);
            if (attached && !xerr) {
                int ok = XShmGetImage(d, root, im, 0, 0, AllPlanes);
                XShmDetach(d, shm);
                XSync(d, False);
                if (ok && !xerr)
                    return im;
            }
            shmdt(shm->shmaddr);
        } else
            shmctl(shm->shmid, IPC_RMID, NULL);
    }
    im->data = NULL;
    XDestroyImage(im);
    return NULL;
}
static uint8_t component(unsigned long pixel, unsigned long mask) {
    if (!mask)
        return 0;
    while (!(mask & 1)) {
        mask >>= 1;
        pixel >>= 1;
    }
    return (uint8_t)((pixel & mask) * 255 / mask);
}
int32_t ws_linux_capture_rgba(uint8_t *out, int32_t cap, int32_t *w, int32_t *h) {
    if (!out || !ws_linux_screen_size(w, h) || (int64_t)*w * *h * 4 > cap)
        return 0;
    XShmSegmentInfo shm = {0};
    XImage *im = shared_image(*w, *h, &shm);
    int shared = im != NULL;
    if (!im) {
        try_shm = 0;
        im = XGetImage(d, root, 0, 0, *w, *h, AllPlanes, ZPixmap);
    }
    if (!im)
        return 0;
    int bgr = im->bits_per_pixel == 32 && im->byte_order == LSBFirst && im->red_mask == 0xff0000 &&
              im->green_mask == 0xff00 && im->blue_mask == 255;
    for (int y = 0; y < *h; ++y) {
        const uint8_t *row = (uint8_t *)im->data + (size_t)y * im->bytes_per_line;
        for (int x = 0; x < *w; ++x, out += 4) {
            if (bgr) {
                out[0] = row[4 * x + 2];
                out[1] = row[4 * x + 1];
                out[2] = row[4 * x];
            } else {
                unsigned long p = XGetPixel(im, x, y);
                out[0] = component(p, im->red_mask);
                out[1] = component(p, im->green_mask);
                out[2] = component(p, im->blue_mask);
            }
            out[3] = 255;
        }
    }
    if (shared) {
        im->data = NULL;
        shmdt(shm.shmaddr);
    }
    XDestroyImage(im);
    return 1;
}

static int begin(void) {
    xerr = 0;
    if (!d || !have_test || fired)
        return 0;
    // Preserve activity since the last poll before resampling after XTest.
    input_dirty |= sample_input();
    return 1;
}
static int finish(int ok) {
    XSync(d, False);
    sample_input();
    return ok && !xerr;
}
static int motion(double x, double y, int delay) {
    return !fired && x >= 0 && y >= 0 && x <= 32767 && y <= 32767 &&
           XTestFakeMotionEvent(d, DefaultScreen(d), (int)x, (int)y, delay);
}
static int taps(int button, int count) {
    for (int i = 0; i < count; ++i) {
        if (fired || !XTestFakeButtonEvent(d, button, True, 0))
            return 0;
        if (!XTestFakeButtonEvent(d, button, False, 0))
            return 0;
    }
    return 1;
}
int32_t ws_linux_hover(double x, double y) { return begin() && finish(motion(x, y, 0)); }
int32_t ws_linux_click(double x, double y, int32_t button, int32_t count) {
    return begin() && button >= 1 && button <= 3 && count >= 1 && count <= 3 &&
           finish(motion(x, y, 0) && taps(button, count));
}
int32_t ws_linux_drag(double x, double y, double x1, double y1) {
    if (!begin() || !motion(x, y, 0) || !XTestFakeButtonEvent(d, 1, True, 0))
        return 0;
    int ok = 1;
    for (int i = 1; i <= 12 && ok; ++i)
        ok = motion(x + (x1 - x) * i / 12, y + (y1 - y) * i / 12, 8);
    return finish(XTestFakeButtonEvent(d, 1, False, 0) && ok);
}
int32_t ws_linux_scroll(double x, double y, int32_t has_point, int32_t dx, int32_t dy) {
    if (!begin() || dx < -50 || dx > 50 || dy < -50 || dy > 50)
        return 0;
    return finish((!has_point || motion(x, y, 0)) && taps(dx < 0 ? 6 : 7, dx < 0 ? -dx : dx) &&
                  taps(dy < 0 ? 4 : 5, dy < 0 ? -dy : dy));
}

static int stroke(KeySym sym, KeySym *mods, int n, int group) {
    KeyCode key = XKeysymToKeycode(d, sym), held[5];
    if (!key || fired)
        return 0;
    int shift = XkbKeycodeToKeysym(d, key, group, 0) != sym && XkbKeycodeToKeysym(d, key, group, 1) == sym;
    if (shift) {
        for (int i = 0; i < n; ++i)
            if (mods[i] == XK_Shift_L)
                shift = 0;
        if (shift)
            mods[n++] = XK_Shift_L;
    }
    int i = 0;
    for (; i < n; ++i) {
        held[i] = XKeysymToKeycode(d, mods[i]);
        if (!held[i] || !XTestFakeKeyEvent(d, held[i], True, 0))
            break;
    }
    int ok = i == n && !fired && XTestFakeKeyEvent(d, key, True, 0) &&
             XTestFakeKeyEvent(d, key, False, 0);
    while (i)
        if (!XTestFakeKeyEvent(d, held[--i], False, 0))
            ok = 0;
    return ok;
}
static KeySym named(const char *s) {
    static const struct {
        const char *name;
        KeySym sym;
    } names[] = {{"enter", XK_Return},
                 {"return", XK_Return},
                 {"esc", XK_Escape},
                 {"escape", XK_Escape},
                 {"space", XK_space},
                 {"tab", XK_Tab},
                 {"backspace", XK_BackSpace},
                 {"delete", XK_Delete},
                 {"up", XK_Up},
                 {"down", XK_Down},
                 {"left", XK_Left},
                 {"right", XK_Right},
                 {"home", XK_Home},
                 {"end", XK_End},
                 {"pageup", XK_Page_Up},
                 {"pagedown", XK_Page_Down},
                 {"insert", XK_Insert},
                 {"plus", XK_plus},
                 {"minus", XK_minus},
                 {NULL, 0}};
    if (*s && !s[1])
        return (unsigned char)*s;
    for (int i = 0; names[i].name; ++i)
        if (!strcasecmp(s, names[i].name))
            return names[i].sym;
    int f;
    char extra;
    if (tolower((unsigned char)*s) == 'f' && sscanf(s + 1, "%2d%c", &f, &extra) == 1 && f >= 1 &&
        f <= 35)
        return XK_F1 + f - 1;
    return XStringToKeysym(s);
}
int32_t ws_linux_key_combo(const char *combo) {
    char buf[256];
    if (!begin() || !combo || !*combo || strlen(combo) >= sizeof buf)
        return 0;
    strcpy(buf, combo);
    KeySym mods[5];
    int n = 0;
    char *s = buf, *sep;
    while ((sep = strchr(s, '+'))) {
        *sep = 0;
        if (n >= 4)
            return 0;
        if (!strcasecmp(s, "ctrl") || !strcasecmp(s, "control"))
            mods[n++] = XK_Control_L;
        else if (!strcasecmp(s, "shift"))
            mods[n++] = XK_Shift_L;
        else if (!strcasecmp(s, "alt"))
            mods[n++] = XK_Alt_L;
        else if (!strcasecmp(s, "super") || !strcasecmp(s, "meta"))
            mods[n++] = XK_Super_L;
        else
            return 0;
        s = sep + 1;
    }
    KeySym sym = named(s);
    return sym && finish(stroke(sym, mods, n, 0));
}
// GTK/IBus Unicode entry for characters absent from the keyboard layout.
int32_t ws_linux_type_text(const char *utf8) {
    if (!begin() || !utf8)
        return 0;
    const unsigned char *s = (const unsigned char *)utf8;
    KeySym mods[5];
    while (*s) {
        unsigned cp = *s++;
        if (cp >= 128) {
            if (cp < 194 || cp > 244)
                return finish(0);
            int n = cp < 224 ? 1 : cp < 240 ? 2 : 3;
            unsigned min = n == 1 ? 128 : n == 2 ? 2048 : 65536;
            cp &= 63u >> n;
            while (n--) {
                if ((*s & 192) != 128)
                    return finish(0);
                cp = (cp << 6) | (*s++ & 63);
            }
            if (cp < min || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff))
                return finish(0);
        }
        KeySym sym = cp == '\n' || cp == '\r' ? XK_Return : cp == '\t' ? XK_Tab : cp;
        if (cp > 255)
            sym = 0x01000000UL | cp;
        KeyCode code = XKeysymToKeycode(d, sym);
        XkbStateRec state;
        if (!code || XkbGetState(d, XkbUseCoreKbd, &state) != Success ||
            (XkbKeycodeToKeysym(d, code, state.group, 0) != sym &&
             XkbKeycodeToKeysym(d, code, state.group, 1) != sym) ||
            !stroke(sym, mods, 0, state.group))
            return finish(0);
    }
    return finish(1);
}
#else
int32_t ws_linux_pointer(int32_t *x, int32_t *y) { (void)x; (void)y; return 0; }
int32_t ws_linux_ping(void) { return 0; }
int32_t ws_linux_display_open(const char *name) {
    (void)name;
    return 0;
}
void ws_linux_display_close(void) {}
int32_t ws_linux_screen_size(int32_t *w, int32_t *h) {
    if (w)
        *w = 0;
    if (h)
        *h = 0;
    return 0;
}
int32_t ws_linux_active_window(char *out, int32_t cap) {
    (void)out;
    (void)cap;
    return 0;
}
int32_t ws_linux_list_windows(char *out, int32_t cap) {
    if (!out || cap < 3)
        return 0;
    out[0] = '[';
    out[1] = ']';
    out[2] = 0;
    return 2;
}
int32_t ws_linux_list_vault_rects(char *out, int32_t cap) {
    (void)out;
    (void)cap;
    return 0;
}
int32_t ws_linux_capture_rgba(uint8_t *out, int32_t cap, int32_t *w, int32_t *h) {
    (void)out;
    (void)cap;
    if (w)
        *w = 0;
    if (h)
        *h = 0;
    return 0;
}
int32_t ws_linux_click(double x, double y, int32_t button, int32_t count) {
    (void)x;
    (void)y;
    (void)button;
    (void)count;
    return 0;
}
int32_t ws_linux_hover(double x, double y) {
    (void)x;
    (void)y;
    return 0;
}
int32_t ws_linux_drag(double x, double y, double x1, double y1) {
    (void)x;
    (void)y;
    (void)x1;
    (void)y1;
    return 0;
}
int32_t ws_linux_scroll(double x, double y, int32_t has_point, int32_t dx, int32_t dy) {
    (void)x;
    (void)y;
    (void)has_point;
    (void)dx;
    (void)dy;
    return 0;
}
int32_t ws_linux_type_text(const char *utf8) {
    (void)utf8;
    return 0;
}
int32_t ws_linux_key_combo(const char *combo) {
    (void)combo;
    return 0;
}
int32_t ws_linux_install_sigusr1(void) { return 0; }
int32_t ws_linux_sigusr1_fired(void) { return 0; }
void ws_linux_sigusr1_clear(void) {}
int32_t ws_linux_input_changed(void) { return 0; }
#endif
