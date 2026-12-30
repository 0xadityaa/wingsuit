#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <math.h>
#include <stdatomic.h>
#include <time.h>
#include <unistd.h>
#include "wingsuit_mac.h"

// MARK: - Small helpers

static const int32_t WS_AX_TIMEOUT_MS = 1000;

static atomic_int g_stopped;
static NSPanel *g_panel; // main thread only
static atomic_int g_overlay_window;

int64_t ws_mac_now_ms(void) { return (int64_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ull); }

/// Sleep without freezing the overlay when the caller is the main thread.
static void ws_pause(int32_t ms) {
    if (ms <= 0) return;
    if (![NSThread isMainThread]) { usleep((useconds_t)ms * 1000); return; }
    int64_t end = ws_mac_now_ms() + ms;
    for (;;) {
        @autoreleasepool {
            if (g_panel) {
                NSEvent *event;
                while ((event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantPast
                                                      inMode:NSDefaultRunLoopMode dequeue:YES])) [NSApp sendEvent:event];
            }
            int64_t left = end - ws_mac_now_ms();
            if (left <= 0) return;
            // With no sources the run loop returns at once, so sleep the slice instead.
            if (CFRunLoopRunInMode(kCFRunLoopDefaultMode, left / 1000.0, false) == kCFRunLoopRunFinished)
                usleep((useconds_t)MIN(left, 10) * 1000);
        }
    }
}

void ws_mac_sleep_ms(int32_t ms) { ws_pause(ms); }

static void ws_on_main(dispatch_block_t block) {
    if ([NSThread isMainThread]) block(); else dispatch_async(dispatch_get_main_queue(), block);
}

static NSString *ws_string(const char *utf8) { return utf8 ? [NSString stringWithUTF8String:utf8] : nil; }

/// Copy as much of `s` as fits, cutting between characters. Returns the byte length.
static int32_t ws_write(NSString *s, char *out, int32_t cap) {
    if (!out || cap <= 0) return WS_ERR_ARG;
    NSUInteger used = 0;
    [s getBytes:out maxLength:(NSUInteger)cap - 1 usedLength:&used encoding:NSUTF8StringEncoding
        options:0 range:NSMakeRange(0, s.length) remainingRange:NULL];
    out[used] = 0;
    return (int32_t)used;
}

static NSString *ws_clip(NSString *s, NSUInteger max) {
    if (s.length <= max) return s;
    NSUInteger cut = [s rangeOfComposedCharacterSequenceAtIndex:max].location;
    return [[s substringToIndex:cut] stringByAppendingString:@"…"];
}

// MARK: - Permissions & lifecycle

int32_t ws_mac_ping(void) { return 1; }

int32_t ws_mac_permissions_check(void) {
    return (AXIsProcessTrusted() ? WS_PERM_AX : 0) | (CGPreflightScreenCaptureAccess() ? WS_PERM_SCREEN : 0)
        | (CGPreflightListenEventAccess() ? WS_PERM_INPUT : 0);
}

int32_t ws_mac_permissions_request(void) {
    @autoreleasepool {
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES});
        CGRequestScreenCaptureAccess();
        CGRequestListenEventAccess();
        return ws_mac_permissions_check();
    }
}

int32_t ws_mac_screen_locked(void) {
    @autoreleasepool {
        NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
        return [session[@"CGSSessionScreenIsLocked"] boolValue] ? 1 : 0;
    }
}

/// Checked before anything is sent to another app.
static int32_t ws_may_act(void) {
    if (atomic_load(&g_stopped)) return WS_ERR_STOPPED;
    if (!AXIsProcessTrusted()) return WS_ERR_PERMISSION;
    if (ws_mac_screen_locked()) return WS_ERR_LOCKED;
    return WS_OK;
}

static id ws_ax_copy(AXUIElementRef element, CFStringRef attribute) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attribute, &value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

static BOOL ws_is_element(id value) { return value && CFGetTypeID((__bridge CFTypeRef)value) == AXUIElementGetTypeID(); }

static NSString *ws_ax_string(AXUIElementRef element, CFStringRef attribute) {
    id value = ws_ax_copy(element, attribute);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSArray *ws_ax_children(AXUIElementRef element) {
    id value = ws_ax_copy(element, kAXChildrenAttribute);
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

/// A hung app must not hang the agent. Set on the system-wide element, this covers every element.
static void ws_ax_setup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        AXUIElementRef system = AXUIElementCreateSystemWide();
        AXUIElementSetMessagingTimeout(system, WS_AX_TIMEOUT_MS / 1000.0f);
        CFRelease(system);
    });
}

static id ws_ax_app(pid_t pid) {
    ws_ax_setup();
    return CFBridgingRelease(AXUIElementCreateApplication(pid));
}

int32_t ws_mac_frontmost_pid(void) {
    @autoreleasepool {
        // NSWorkspace only follows along while the main run loop runs, which a command-line tool
        // may never do. Accessibility has no such cache, so it is asked first.
        ws_ax_setup();
        id system = CFBridgingRelease(AXUIElementCreateSystemWide());
        id app = ws_ax_copy((__bridge AXUIElementRef)system, kAXFocusedApplicationAttribute);
        pid_t pid = 0;
        if (ws_is_element(app) && AXUIElementGetPid((__bridge AXUIElementRef)app, &pid) == kAXErrorSuccess && pid > 0) return pid;
        return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    }
}

int32_t ws_mac_find_app_pid(const char *name) {
    @autoreleasepool {
        NSString *wanted = [ws_string(name) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!wanted.length) return 0;
        if ([wanted.lowercaseString hasSuffix:@".app"]) wanted = [wanted substringToIndex:wanted.length - 4];
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
            if (app.terminated || kill(app.processIdentifier, 0) != 0) continue;
            NSString *file = app.bundleURL.lastPathComponent.stringByDeletingPathExtension;
            for (NSString *candidate in @[ app.localizedName ?: @"", app.bundleIdentifier ?: @"", file ?: @"" ])
                if ([candidate caseInsensitiveCompare:wanted] == NSOrderedSame) return app.processIdentifier;
        }
        // The list above can miss an app launched a moment ago; the window server does not.
        NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID));
        for (NSDictionary *window in windows) {
            NSString *owner = window[(__bridge NSString *)kCGWindowOwnerName];
            if (owner && [owner caseInsensitiveCompare:wanted] == NSOrderedSame)
                return [window[(__bridge NSString *)kCGWindowOwnerPID] intValue];
        }
        return 0;
    }
}

int32_t ws_mac_open_app(const char *name, int32_t background) {
    @autoreleasepool {
        NSString *app = ws_string(name);
        if (!app.length) return WS_ERR_ARG;
        if (atomic_load(&g_stopped)) return WS_ERR_STOPPED;
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
        task.arguments = background ? @[ @"-g", @"-a", app ] : @[ @"-a", app ];
        task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
        task.standardError = NSFileHandle.fileHandleWithNullDevice;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        task.terminationHandler = ^(__unused NSTask *finished) { dispatch_semaphore_signal(done); };
        if (![task launchAndReturnError:NULL]) return WS_ERR_FAILED;
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC))) return WS_ERR_TIMEOUT;
        return task.terminationStatus == 0 ? WS_OK : WS_ERR_NOT_FOUND;
    }
}

int32_t ws_mac_open_url(const char *url) {
    @autoreleasepool {
        NSString *text = ws_string(url);
        NSURL *target = text ? [NSURL URLWithString:text] : nil;
        NSString *scheme = target.scheme.lowercaseString;
        // Other schemes can launch apps or run files.
        if (!target || !([scheme isEqual:@"https"] || [scheme isEqual:@"http"])) return WS_ERR_ARG;
        if (atomic_load(&g_stopped)) return WS_ERR_STOPPED;
        return [NSWorkspace.sharedWorkspace openURL:target] ? WS_OK : WS_ERR_FAILED;
    }
}

// MARK: - Accessibility snapshot

enum {
    F_ROLE, F_SUBROLE, F_TITLE, F_DESCRIPTION, F_VALUE, F_ENABLED, F_FOCUSED, F_POSITION, F_SIZE,
    F_CHILDREN, F_PLACEHOLDER, F_SELECTED, F_EXPANDED, F_URL, F_COUNT
};

static const NSUInteger WS_MAX_ELEMENTS = 220;
static const NSUInteger WS_MAX_DEPTH = 45;
static const NSUInteger WS_MAX_VISITS = 4000;
/// Once the list is full, keep walking this much longer to find password fields to black out.
static const NSUInteger WS_MAX_SECURE_VISITS = 600;
static const int64_t WS_SNAPSHOT_BUDGET_MS = 3000;

static NSArray *ws_attributes(void) {
    static NSArray *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[ @"AXRole", @"AXSubrole", @"AXTitle", @"AXDescription", @"AXValue", @"AXEnabled", @"AXFocused",
                   @"AXPosition", @"AXSize", @"AXChildren", @"AXPlaceholderValue", @"AXSelected", @"AXExpanded", @"AXURL" ];
    });
    return names;
}

/// Roles worth showing to the model. Containers are walked but never listed.
static NSString *ws_role_name(NSString *role, NSString *subrole) {
    static NSDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{
            @"AXButton" : @"button", @"AXLink" : @"link", @"AXTextField" : @"textfield", @"AXSecureTextField" : @"textfield",
            @"AXTextArea" : @"textarea", @"AXCheckBox" : @"checkbox", @"AXRadioButton" : @"radio", @"AXPopUpButton" : @"popup",
            @"AXComboBox" : @"combobox", @"AXMenuItem" : @"menuitem", @"AXMenuButton" : @"menubutton", @"AXSlider" : @"slider",
            @"AXDisclosureTriangle" : @"disclosure", @"AXIncrementor" : @"stepper", @"AXStaticText" : @"text",
            @"AXHeading" : @"heading", @"AXImage" : @"image", @"AXTab" : @"tab", @"AXSwitch" : @"switch",
            @"AXToggle" : @"switch", @"AXCell" : @"cell", @"AXSearchField" : @"textfield",
        };
    });
    if ([subrole isEqual:@"AXTabButton"]) return @"tab";
    if ([subrole isEqual:@"AXSwitch"] || [subrole isEqual:@"AXToggle"]) return @"switch";
    return names[role];
}

static BOOL ws_is_modal(NSString *role, NSString *subrole) {
    return [@[ @"AXDialog", @"AXSystemDialog", @"AXSheet" ] containsObject:subrole] || [role isEqual:@"AXSheet"];
}

/// Names for controls whose subrole is the only thing that says what they do.
static NSString *ws_subrole_label(NSString *subrole) {
    static NSDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{
            @"AXCloseButton" : @"close window", @"AXMinimizeButton" : @"minimize window", @"AXZoomButton" : @"zoom window",
            @"AXFullScreenButton" : @"full screen", @"AXIncrementArrow" : @"increase", @"AXDecrementArrow" : @"decrease",
        };
    });
    return names[subrole];
}

@interface WSRecord : NSObject
@property NSString *role, *label, *value, *placeholder, *href, *path;
@property NSNumber *checked, *selected, *expanded; // nil when the control has no such state
@property CGRect frame;
@property NSUInteger depth;
@property BOOL enabled, focused, pressable, secure, oneLine;
@end
@implementation WSRecord
@end

static NSString *ws_field_string(NSArray *fields, NSUInteger i) {
    id value = fields[i];
    if ([value isKindOfClass:NSAttributedString.class]) value = [value string];
    return [value isKindOfClass:NSString.class] && [value length] ? value : nil;
}

static NSNumber *ws_field_number(NSArray *fields, NSUInteger i) {
    return [fields[i] isKindOfClass:NSNumber.class] ? fields[i] : nil;
}

static BOOL ws_ax_value(id value, AXValueType type, void *out) {
    if (!value || CFGetTypeID((__bridge CFTypeRef)value) != AXValueGetTypeID()) return NO;
    return AXValueGetValue((__bridge AXValueRef)value, type, out);
}

static CGRect ws_field_frame(NSArray *fields) {
    CGRect frame = CGRectZero;
    ws_ax_value(fields[F_POSITION], kAXValueTypeCGPoint, &frame.origin);
    ws_ax_value(fields[F_SIZE], kAXValueTypeCGSize, &frame.size);
    return frame;
}

static BOOL ws_field_secure(NSArray *fields) {
    return [ws_field_string(fields, F_SUBROLE) isEqual:@"AXSecureTextField"] || [ws_field_string(fields, F_ROLE) isEqual:@"AXSecureTextField"];
}

/// Turn one element's attributes into a record, or nil when it is not worth listing.
/// This is the only place element values enter a record, so passwords are masked here.
static WSRecord *ws_make_record(NSArray *fields, NSUInteger depth, NSString *path, const CGRect *window, WSRecord *before) {
    NSString *subrole = ws_field_string(fields, F_SUBROLE);
    NSString *role = ws_role_name(ws_field_string(fields, F_ROLE), subrole);
    if (!role) return nil;
    CGRect frame = ws_field_frame(fields);
    if (frame.size.width <= 1 || frame.size.height <= 1) return nil;
    if (window && !CGRectIntersectsRect(CGRectInset(*window, -2, -2), frame)) return nil;

    WSRecord *r = [WSRecord new];
    r.role = role;
    r.frame = frame;
    r.path = path;
    r.depth = MIN(depth / 3, 6);
    r.secure = ws_field_secure(fields);
    r.oneLine = ![role isEqual:@"textarea"];
    r.enabled = ws_field_number(fields, F_ENABLED) ? ws_field_number(fields, F_ENABLED).boolValue : YES;
    r.focused = ws_field_number(fields, F_FOCUSED).boolValue;
    r.pressable = [@[ @"button", @"link", @"checkbox", @"radio", @"popup", @"menuitem", @"menubutton", @"disclosure", @"tab", @"switch" ]
        containsObject:role];
    r.expanded = ws_field_number(fields, F_EXPANDED);
    r.placeholder = ws_field_string(fields, F_PLACEHOLDER);

    NSNumber *number = ws_field_number(fields, F_VALUE);
    NSString *value = ws_field_string(fields, F_VALUE) ?: number.stringValue;
    if ([@[ @"checkbox", @"radio", @"switch" ] containsObject:role]) {
        r.checked = number ? @(number.intValue != 0) : nil;
        value = nil;
    } else if ([role isEqual:@"tab"]) {
        r.selected = number ? @(number.intValue != 0) : ws_field_number(fields, F_SELECTED);
        value = nil;
    } else {
        r.selected = ws_field_number(fields, F_SELECTED);
    }

    NSString *label = ws_field_string(fields, F_TITLE) ?: ws_field_string(fields, F_DESCRIPTION)
        ?: r.placeholder ?: ws_subrole_label(subrole) ?: @"";
    // "Language  [English v]": the name is the text to the left on the same row.
    if (!label.length && [before.role isEqual:@"text"]
        && [@[ @"textfield", @"textarea", @"popup", @"combobox", @"slider", @"stepper", @"menubutton" ] containsObject:role]
        && fabs(CGRectGetMidY(before.frame) - CGRectGetMidY(frame)) < MAX(frame.size.height, 12)
        && before.frame.origin.x < frame.origin.x) label = before.label;
    BOOL isText = [role isEqual:@"text"] || [role isEqual:@"heading"];
    if (isText) {
        if (!label.length) label = value ?: @"";
        value = nil;
    }
    // Unlabelled text, pictures, and cells are noise. Unlabelled controls still matter.
    if (!label.length && (isText || [role isEqual:@"image"] || [role isEqual:@"cell"])) return nil;
    r.label = ws_clip(label, 300);
    r.value = r.secure ? (value.length ? @"•••" : nil) : (value ? ws_clip(value, 2000) : nil);
    if ([role isEqual:@"link"]) {
        id url = fields[F_URL];
        r.href = ws_clip([url isKindOfClass:NSURL.class] ? [url absoluteString] : ws_field_string(fields, F_URL) ?: @"", 1000);
        if (!r.href.length) r.href = nil;
    }
    return r;
}

@interface WSSnapshot : NSObject
@property NSString *app, *bundle, *window, *url;
@property pid_t pid;
@property BOOL modal, canvas, truncated, hasWindow, hasScroll;
@property CGRect windowFrame, scrollArea, scrollContent;
@property NSMutableArray<WSRecord *> *records;
@property NSMutableArray *handles;
@property NSMutableArray<NSValue *> *secureFrames;
@end
@implementation WSSnapshot
- (instancetype)init {
    if ((self = [super init])) { _records = [NSMutableArray new]; _handles = [NSMutableArray new]; _secureFrames = [NSMutableArray new]; }
    return self;
}
@end

static void ws_json_string(NSMutableString *out, NSString *s) {
    if (!s) { [out appendString:@"null"]; return; }
    [out appendString:@"\""];
    NSUInteger n = s.length, run = 0;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [s characterAtIndex:i];
        NSString *replacement = nil;
        if (c == '"') replacement = @"\\\"";
        else if (c == '\\') replacement = @"\\\\";
        else if (c < 0x20 || c == 0x7f) replacement = [NSString stringWithFormat:@"\\u%04x", c];
        else if (CFStringIsSurrogateHighCharacter(c) && i + 1 < n && CFStringIsSurrogateLowCharacter([s characterAtIndex:i + 1])) { i++; continue; }
        else if (c >= 0xD800 && c <= 0xDFFF) replacement = @"\\ufffd"; // half a character has no UTF-8 form
        if (!replacement) continue;
        [out appendString:[s substringWithRange:NSMakeRange(run, i - run)]];
        [out appendString:replacement];
        run = i + 1;
    }
    [out appendString:[s substringFromIndex:run]];
    [out appendString:@"\""];
}

static double ws_finite(double v) { return isfinite(v) ? v : 0; }

static void ws_json_rect(NSMutableString *out, CGRect r) {
    [out appendFormat:@"{\"x\":%.2f,\"y\":%.2f,\"w\":%.2f,\"h\":%.2f}", ws_finite(r.origin.x), ws_finite(r.origin.y),
         ws_finite(r.size.width), ws_finite(r.size.height)];
}

static NSString *ws_json_bool(NSNumber *b) { return b ? (b.boolValue ? @"true" : @"false") : @"null"; }

static NSString *ws_record_json(WSRecord *r, NSUInteger slot) {
    NSMutableString *out = [NSMutableString stringWithFormat:@"{\"slot\":%lu,\"depth\":%lu,\"role\":", (unsigned long)slot, (unsigned long)r.depth];
    ws_json_string(out, r.role);
    for (NSArray *pair in @[ @[ @"label", r.label ?: NSNull.null ], @[ @"value", r.value ?: NSNull.null ],
                             @[ @"placeholder", r.placeholder ?: NSNull.null ], @[ @"href", r.href ?: NSNull.null ],
                             @[ @"path", r.path ?: @"" ] ]) {
        [out appendFormat:@",\"%@\":", pair[0]];
        ws_json_string(out, pair[1] == NSNull.null ? nil : pair[1]);
    }
    [out appendString:@",\"frame\":"];
    ws_json_rect(out, r.frame);
    [out appendFormat:@",\"enabled\":%@,\"focused\":%@,\"pressable\":%@,\"secure\":%@,\"checked\":%@,\"selected\":%@,\"expanded\":%@}",
         ws_json_bool(@(r.enabled)), ws_json_bool(@(r.focused)), ws_json_bool(@(r.pressable)), ws_json_bool(@(r.secure)),
         ws_json_bool(r.checked), ws_json_bool(r.selected), ws_json_bool(r.expanded)];
    return out;
}

/// Write the snapshot, dropping trailing elements that do not fit so the JSON is always complete.
static int32_t ws_snapshot_write(WSSnapshot *snap, char *out, int32_t cap) {
    if (!out || cap <= 0) return WS_ERR_ARG;
    NSMutableString *head = [NSMutableString stringWithFormat:@"{\"pid\":%d,\"app\":", snap.pid];
    ws_json_string(head, ws_clip(snap.app ?: @"App", 200));
    [head appendString:@",\"bundle\":"];
    ws_json_string(head, snap.bundle);
    [head appendString:@",\"window\":"];
    ws_json_string(head, ws_clip(snap.window ?: @"", 300));
    [head appendString:@",\"url\":"];
    ws_json_string(head, snap.url ? ws_clip(snap.url, 1000) : nil);
    [head appendFormat:@",\"modal\":%@,\"canvas\":%@,\"window_frame\":", ws_json_bool(@(snap.modal)), ws_json_bool(@(snap.canvas))];
    if (snap.hasWindow) ws_json_rect(head, snap.windowFrame); else [head appendString:@"null"];
    [head appendString:@",\"viewport\":"];
    if (snap.hasScroll) {
        CGRect a = snap.scrollArea, c = snap.scrollContent;
        [head appendFormat:@"{\"scroll_x\":%.1f,\"scroll_y\":%.1f,\"content_w\":%.1f,\"content_h\":%.1f,\"viewport_w\":%.1f,\"viewport_h\":%.1f}",
              MAX(0, ws_finite(a.origin.x - c.origin.x)), MAX(0, ws_finite(a.origin.y - c.origin.y)), ws_finite(c.size.width),
              ws_finite(c.size.height), ws_finite(a.size.width), ws_finite(a.size.height)];
    } else [head appendString:@"null"];
    [head appendString:@",\"secure_frames\":["];
    [snap.secureFrames enumerateObjectsUsingBlock:^(NSValue *v, NSUInteger i, __unused BOOL *stop) {
        if (i) [head appendString:@","];
        ws_json_rect(head, v.rectValue);
    }];
    [head appendString:@"],\"elements\":["];

    NSMutableData *data = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    const NSUInteger tail = 32; // room for the closing `],"truncated":false}` and the NUL
    if (!data || data.length + tail > (NSUInteger)cap) return WS_ERR_BUFFER;
    NSUInteger kept = 0;
    for (WSRecord *r in snap.records) {
        NSData *item = [[(kept ? @"," : @"") stringByAppendingString:ws_record_json(r, kept)] dataUsingEncoding:NSUTF8StringEncoding];
        if (!item || data.length + item.length + tail > (NSUInteger)cap) { snap.truncated = YES; break; }
        [data appendData:item];
        kept++;
    }
    [snap.records removeObjectsInRange:NSMakeRange(kept, snap.records.count - kept)];
    if (snap.handles.count > kept) [snap.handles removeObjectsInRange:NSMakeRange(kept, snap.handles.count - kept)];
    [data appendData:[(snap.truncated ? @"],\"truncated\":true}" : @"],\"truncated\":false}") dataUsingEncoding:NSUTF8StringEncoding]];
    memcpy(out, data.bytes, data.length);
    out[data.length] = 0;
    return (int32_t)data.length;
}

@interface WSNode : NSObject
@property id element;
@property NSUInteger depth;
@property NSString *path;
@property CGRect scrollArea; // set on the direct children of a scroll area
@end
@implementation WSNode
@end

static CGRect ws_ax_frame(AXUIElementRef element) {
    CGRect frame = CGRectZero;
    ws_ax_value(ws_ax_copy(element, kAXPositionAttribute), kAXValueTypeCGPoint, &frame.origin);
    ws_ax_value(ws_ax_copy(element, kAXSizeAttribute), kAXValueTypeCGSize, &frame.size);
    return frame;
}

static WSSnapshot *ws_read_app(pid_t pid, NSDictionary *target) {
    NSRunningApplication *running = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    WSSnapshot *snap = [WSSnapshot new];
    snap.pid = pid;
    snap.app = running.localizedName;
    snap.bundle = running.bundleIdentifier;
    id app = ws_ax_app(pid);
    AXUIElementRef appRef = (__bridge AXUIElementRef)app;
    id window = ws_ax_copy(appRef, kAXFocusedWindowAttribute) ?: ws_ax_copy(appRef, kAXMainWindowAttribute);
    if (!window) {
        id windows = ws_ax_copy(appRef, kAXWindowsAttribute);
        if ([windows isKindOfClass:NSArray.class]) window = [windows firstObject];
    }
    if (target) {
        CGRect bounds;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)target[(id)kCGWindowBounds], &bounds)) return nil;
        window = nil;
        id windows = ws_ax_copy(appRef, kAXWindowsAttribute);
        if (![windows isKindOfClass:NSArray.class]) return nil;
        for (id item in windows) {
            if (!ws_is_element(item)) continue;
            CGRect f = ws_ax_frame((__bridge AXUIElementRef)item);
            if (!CGRectEqualToRect(CGRectIntegral(f), CGRectIntegral(bounds))) continue;
            if (window) return nil; // ambiguous AX match
            window = item;
        }
        if (!window) return nil;
    }
    if (ws_is_element(window)) {
        AXUIElementRef ref = (__bridge AXUIElementRef)window;
        snap.window = ws_ax_string(ref, kAXTitleAttribute);
        snap.windowFrame = ws_ax_frame(ref);
        snap.hasWindow = snap.windowFrame.size.width > 1 && snap.windowFrame.size.height > 1;
    } else window = nil;

    WSNode *root = [WSNode new];
    root.element = window ?: app;
    root.path = @"";
    NSMutableArray<WSNode *> *stack = [NSMutableArray arrayWithObject:root];
    CGRect windowFrame = snap.windowFrame;
    double windowArea = windowFrame.size.width * windowFrame.size.height;
    NSUInteger visited = 0, limit = WS_MAX_VISITS;
    int64_t deadline = ws_mac_now_ms() + WS_SNAPSHOT_BUDGET_MS;
    // Depth first, which is reading order.
    while (stack.count) {
        if (visited >= limit || ws_mac_now_ms() > deadline) { snap.truncated = YES; break; }
        WSNode *node = stack.lastObject;
        [stack removeLastObject];
        visited++;
        @autoreleasepool {
            AXUIElementRef ref = (__bridge AXUIElementRef)node.element;
            CFArrayRef raw = NULL;
            if (AXUIElementCopyMultipleAttributeValues(ref, (__bridge CFArrayRef)ws_attributes(), 0, &raw) != kAXErrorSuccess) continue;
            NSArray *fields = CFBridgingRelease(raw);
            if (fields.count != F_COUNT) continue;
            NSString *role = ws_field_string(fields, F_ROLE) ?: @"", *subrole = ws_field_string(fields, F_SUBROLE) ?: @"";
            CGRect frame = ws_field_frame(fields);
            if (ws_is_modal(role, subrole)) snap.modal = YES;
            if (!snap.url && [role isEqual:@"AXWebArea"]) {
                id url = fields[F_URL];
                snap.url = [url isKindOfClass:NSURL.class] ? [url absoluteString] : ws_field_string(fields, F_URL);
            }
            // A big picture with no name is how a canvas shows up.
            if ([role isEqual:@"AXImage"] && !ws_field_string(fields, F_TITLE) && !ws_field_string(fields, F_DESCRIPTION)
                && windowArea > 0 && frame.size.width * frame.size.height > windowArea * 0.4) snap.canvas = YES;
            // The model is told about the largest scroll area that has more to show.
            CGRect area = node.scrollArea;
            if (area.size.height > 0 && frame.size.height > area.size.height + 4
                && area.size.width * area.size.height > snap.scrollArea.size.width * snap.scrollArea.size.height) {
                snap.hasScroll = YES;
                snap.scrollArea = area;
                snap.scrollContent = frame;
            }
            BOOL secure = ws_field_secure(fields);
            if (secure && frame.size.width > 0) [snap.secureFrames addObject:[NSValue valueWithRect:frame]];
            if (snap.records.count < WS_MAX_ELEMENTS) {
                WSRecord *r = ws_make_record(fields, node.depth, node.path, snap.hasWindow ? &windowFrame : NULL, snap.records.lastObject);
                if (r) {
                    [snap.records addObject:r];
                    [snap.handles addObject:node.element];
                    if (snap.records.count == WS_MAX_ELEMENTS) { snap.truncated = YES; limit = MIN(limit, visited + WS_MAX_SECURE_VISITS); }
                }
            }
            // What is inside a password field can only repeat the password.
            if (secure || node.depth >= WS_MAX_DEPTH) continue;
            NSArray *children = [fields[F_CHILDREN] isKindOfClass:NSArray.class] ? fields[F_CHILDREN] : @[];
            if (children.count > 60 && [@[ @"AXTable", @"AXOutline", @"AXList" ] containsObject:role]) {
                // Thousands of rows can be out of sight. Read the header and the rows on screen.
                id rows = ws_ax_copy(ref, kAXVisibleRowsAttribute), header = ws_ax_copy(ref, kAXHeaderAttribute);
                if ([rows isKindOfClass:NSArray.class] && [rows count])
                    children = ws_is_element(header) ? [@[ header ] arrayByAddingObjectsFromArray:rows] : rows;
            }
            NSString *path = [NSString stringWithFormat:@"%@/%@", node.path, [role hasPrefix:@"AX"] ? [role substringFromIndex:2] : role];
            if (path.length > 60) path = [path substringFromIndex:path.length - 60];
            for (id child in children.reverseObjectEnumerator) {
                if (!ws_is_element(child)) continue;
                WSNode *next = [WSNode new];
                next.element = child;
                next.depth = node.depth + 1;
                next.path = path;
                if ([role isEqual:@"AXScrollArea"]) next.scrollArea = frame;
                [stack addObject:next];
            }
        }
    }
    return snap;
}

/// The latest snapshot. Handles are retained, so a slot never dangles: at worst its element is
/// gone and macOS says so.
static NSObject *ws_slots_lock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}
static WSSnapshot *g_snapshot;

/// `pid` is the app that was read. Web content reports a helper process as its own, which is no
/// use for sending keys.
static id ws_slot(int32_t slot, WSRecord **record, pid_t *pid) {
    @synchronized(ws_slots_lock()) {
        if (slot < 0 || (NSUInteger)slot >= g_snapshot.handles.count) return nil;
        if (record) *record = g_snapshot.records[slot];
        if (pid) *pid = g_snapshot.pid;
        return g_snapshot.handles[slot];
    }
}

int32_t ws_mac_ax_snapshot(int32_t target_pid, char *out_json, int32_t cap) {
    return ws_mac_ax_snapshot_window(target_pid, 0, out_json, cap);
}

int32_t ws_mac_ax_snapshot_window(int32_t target_pid, int32_t window_id, char *out_json, int32_t cap) {
    @autoreleasepool {
        if (!out_json || cap <= 0) return WS_ERR_ARG;
        if (!AXIsProcessTrusted()) return WS_ERR_PERMISSION;
        if (ws_mac_screen_locked()) return WS_ERR_LOCKED;
        NSDictionary *target = nil;
        if (window_id) {
            NSArray *rows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, (CGWindowID)window_id));
            target = rows.firstObject;
            pid_t owner = [target[(id)kCGWindowOwnerPID] intValue];
            if (!owner || (target_pid && owner != target_pid)) return WS_ERR_NOT_FOUND;
            target_pid = owner;
        }
        pid_t pid = target_pid > 0 ? target_pid : ws_mac_frontmost_pid();
        if (pid <= 0 || kill(pid, 0) != 0) return WS_ERR_NOT_FOUND;
        static NSMutableSet *prepared;
        BOOL first;
        @synchronized(ws_slots_lock()) {
            if (!prepared) prepared = [NSMutableSet new];
            first = ![prepared containsObject:@(pid)];
            [prepared addObject:@(pid)];
        }
        if (first) {
            // Chromium and Electron build their tree only when something asks for it. This is the ask.
            id app = ws_ax_app(pid);
            AXUIElementSetAttributeValue((__bridge AXUIElementRef)app, CFSTR("AXManualAccessibility"), kCFBooleanTrue);
            AXUIElementSetAttributeValue((__bridge AXUIElementRef)app, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
        }
        WSSnapshot *snap = ws_read_app(pid, target);
        for (int tries = 0; first && !snap.records.count && tries < 6; tries++) {
            ws_pause(150);
            snap = ws_read_app(pid, target);
        }
        if (!snap) return WS_ERR_NOT_FOUND;
        int32_t written = ws_snapshot_write(snap, out_json, cap);
        if (written > 0) @synchronized(ws_slots_lock()) { g_snapshot = snap; }
        return written;
    }
}

// MARK: - Who is on top

/// Decide from the window server's front-to-back list. Every layer counts: a banner or a menu
/// over the point takes the click just as a window would.
static pid_t ws_owner_in(NSArray<NSDictionary *> *windows, CGPoint point, pid_t dock, BOOL clearOfDock, int overlay) {
    for (NSDictionary *window in windows) {
        // Our own overlay ignores clicks. Any other window of this process does not.
        if (overlay && [window[(__bridge NSString *)kCGWindowNumber] intValue] == overlay) continue;
        NSNumber *alpha = window[(__bridge NSString *)kCGWindowAlpha];
        if (alpha && alpha.doubleValue <= 0) continue;
        CGRect bounds;
        NSDictionary *box = window[(__bridge NSString *)kCGWindowBounds];
        if (!box || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)box, &bounds) || !CGRectContainsPoint(bounds, point)) continue;
        pid_t owner = [window[(__bridge NSString *)kCGWindowOwnerPID] intValue];
        // The Dock owns a transparent window as large as the screen, above every app. It takes
        // clicks only where the Dock is drawn, outside the area macOS leaves for windows.
        if (owner == dock && clearOfDock) continue;
        return owner;
    }
    return 0;
}

static BOOL ws_clear_of_dock(CGPoint point) {
    NSArray<NSScreen *> *screens = NSScreen.screens;
    if (!screens.count) return NO;
    CGPoint flipped = CGPointMake(point.x, screens[0].frame.size.height - point.y);
    for (NSScreen *screen in screens) if (CGRectContainsPoint(screen.visibleFrame, flipped)) return YES;
    return NO;
}

static pid_t ws_owner_at(CGPoint point) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    pid_t dock = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject.processIdentifier;
    return ws_owner_in(windows, point, dock ?: -1, ws_clear_of_dock(point), atomic_load(&g_overlay_window));
}

int32_t ws_mac_owner_name(double x, double y, char *out, int32_t cap) {
    @autoreleasepool {
        pid_t pid = ws_owner_at(CGPointMake(x, y));
        NSString *name = pid ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid].localizedName ?: @"another app" : @"";
        return ws_write(name, out, cap);
    }
}

/// Bring the target forward and confirm it. Returns the app to hand focus back to, or 0.
static pid_t ws_bring_forward(pid_t target, const CGPoint *point) {
    pid_t front = ws_mac_frontmost_pid();
    BOOL (^onTop)(void) = ^BOOL { return point ? ws_owner_at(*point) == target : ws_mac_frontmost_pid() == target; };
    if (!onTop()) {
        // macOS refuses a plain activate while another app is active; accessibility may ask.
        id app = ws_ax_app(target);
        AXUIElementRef ref = (__bridge AXUIElementRef)app;
        AXUIElementSetAttributeValue(ref, kAXFrontmostAttribute, kCFBooleanTrue);
        id window = ws_ax_copy(ref, kAXMainWindowAttribute);
        if (ws_is_element(window)) AXUIElementPerformAction((__bridge AXUIElementRef)window, kAXRaiseAction);
        [[NSRunningApplication runningApplicationWithProcessIdentifier:target] activateWithOptions:NSApplicationActivateAllWindows];
        for (int i = 0; i < 40 && !onTop(); i++) ws_pause(25);
        ws_pause(80);
    }
    return front == target ? 0 : front;
}

static void ws_hand_back(pid_t previous, int32_t background) {
    if (!background || previous <= 0) return;
    ws_pause(60);
    id app = ws_ax_app(previous);
    AXUIElementSetAttributeValue((__bridge AXUIElementRef)app, kAXFrontmostAttribute, kCFBooleanTrue);
}

/// Posted keys go to whichever app is in front, so make sure it is the right one.
static int32_t ws_keyboard_ready(pid_t target, int32_t background) {
    if (background) return target > 0 ? WS_OK : WS_ERR_ARG;
    if (target <= 0 || ws_mac_frontmost_pid() == target) return WS_OK;
    ws_bring_forward(target, NULL);
    return ws_mac_frontmost_pid() == target ? WS_OK : WS_ERR_NOT_FRONT;
}

// MARK: - Synthetic input

static CGEventSourceRef ws_source(void) {
    static CGEventSourceRef source;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        source = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
        // By default a posted event mutes the real mouse for a moment. The person always wins.
        if (source) CGEventSourceSetLocalEventsSuppressionInterval(source, 0);
    });
    return source;
}

/// The one way events leave this file. Consumes `event`; `pid` > 0 delivers to that process only.
static void ws_post(CGEventRef event, pid_t pid) {
    if (!event) return;
    CGEventSetIntegerValueField(event, kCGEventSourceUserData, WS_EVENT_TAG);
    if (pid > 0) CGEventPostToPid(pid, event); else CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
}

static void ws_mouse(CGEventType type, CGPoint point, CGMouseButton button, int64_t clicks) {
    CGEventRef event = CGEventCreateMouseEvent(ws_source(), type, point, button);
    if (!event) return;
    CGEventSetFlags(event, 0); // whatever the person holds down is not part of this click
    if (clicks) CGEventSetIntegerValueField(event, kCGMouseEventClickState, clicks);
    ws_post(event, 0);
}

static void ws_click_at(CGPoint point, int32_t button, int32_t count) {
    CGMouseButton which = button == 1 ? kCGMouseButtonRight : button == 2 ? kCGMouseButtonCenter : kCGMouseButtonLeft;
    CGEventType down = button == 1 ? kCGEventRightMouseDown : button == 2 ? kCGEventOtherMouseDown : kCGEventLeftMouseDown;
    CGEventType up = button == 1 ? kCGEventRightMouseUp : button == 2 ? kCGEventOtherMouseUp : kCGEventLeftMouseUp;
    ws_mouse(kCGEventMouseMoved, point, kCGMouseButtonLeft, 0);
    for (int32_t n = 1; n <= count; n++) {
        ws_mouse(down, point, which, n);
        usleep(15000); // some toolkits drop a press and release in the same instant
        ws_mouse(up, point, which, n);
        usleep(15000);
    }
}

static BOOL ws_point_ok(double x, double y) { return isfinite(x) && isfinite(y) && fabs(x) < 1e6 && fabs(y) < 1e6; }

/// Shared by every pointer action: bring the target forward, and refuse when any point belongs to
/// another app. A click cannot be aimed at a covered window.
static int32_t ws_pointer_ready(const CGPoint *points, int count, int32_t target_pid, int32_t background, pid_t *previous) {
    for (int i = 0; i < count; i++) if (!ws_point_ok(points[i].x, points[i].y)) return WS_ERR_ARG;
    int32_t status = ws_may_act();
    if (status != WS_OK) return status;
    pid_t pid = target_pid > 0 ? target_pid : ws_mac_frontmost_pid();
    if (pid <= 0) return WS_ERR_NOT_FOUND;
    *previous = ws_bring_forward(pid, &points[0]);
    status = atomic_load(&g_stopped) ? WS_ERR_STOPPED : WS_OK;
    for (int i = 0; i < count && status == WS_OK; i++) if (ws_owner_at(points[i]) != pid) status = WS_ERR_OCCLUDED;
    if (status != WS_OK) ws_hand_back(*previous, background);
    return status;
}

int32_t ws_mac_click(double x, double y, int32_t button, int32_t count, int32_t target_pid, int32_t background) {
    @autoreleasepool {
        if (button < 0 || button > 2 || count < 1 || count > 3) return WS_ERR_ARG;
        CGPoint point = CGPointMake(x, y);
        pid_t previous = 0;
        int32_t status = ws_pointer_ready(&point, 1, target_pid, background, &previous);
        if (status != WS_OK) return status;
        ws_click_at(point, button, count);
        ws_hand_back(previous, background);
        return WS_OK;
    }
}

int32_t ws_mac_hover(double x, double y) {
    @autoreleasepool {
        if (!ws_point_ok(x, y)) return WS_ERR_ARG;
        int32_t status = ws_may_act();
        if (status == WS_OK) ws_mouse(kCGEventMouseMoved, CGPointMake(x, y), kCGMouseButtonLeft, 0);
        return status;
    }
}

int32_t ws_mac_drag(double x0, double y0, double x1, double y1, int32_t target_pid, int32_t background) {
    @autoreleasepool {
        CGPoint ends[2] = { CGPointMake(x0, y0), CGPointMake(x1, y1) };
        pid_t previous = 0;
        int32_t status = ws_pointer_ready(ends, 2, target_pid, background, &previous);
        if (status != WS_OK) return status;
        ws_mouse(kCGEventMouseMoved, ends[0], kCGMouseButtonLeft, 0);
        usleep(30000);
        ws_mouse(kCGEventLeftMouseDown, ends[0], kCGMouseButtonLeft, 1);
        usleep(60000);
        // Pages that implement dragging themselves need the moves in between.
        CGPoint at = ends[0];
        for (int step = 1; step <= 12; step++) {
            if (atomic_load(&g_stopped)) { status = WS_ERR_STOPPED; break; }
            double t = step / 12.0;
            at = CGPointMake(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t);
            ws_mouse(kCGEventLeftMouseDragged, at, kCGMouseButtonLeft, 1);
            usleep(15000);
        }
        usleep(60000);
        // Always release, even when stopped, or the person is left with a stuck button.
        ws_mouse(kCGEventLeftMouseUp, at, kCGMouseButtonLeft, 1);
        ws_hand_back(previous, background);
        return status;
    }
}

int32_t ws_mac_scroll(double x, double y, int32_t has_point, int32_t dx, int32_t dy, int32_t target_pid, int32_t background) {
    @autoreleasepool {
        pid_t previous = 0;
        int32_t status;
        if (has_point) {
            CGPoint point = CGPointMake(x, y);
            status = ws_pointer_ready(&point, 1, target_pid, background, &previous);
            if (status == WS_OK) ws_mouse(kCGEventMouseMoved, point, kCGMouseButtonLeft, 0);
        } else {
            // With no point this scrolls whatever is under the pointer, which in the background
            // is the app the person is using.
            if (background) return WS_ERR_ARG;
            status = ws_may_act();
            CGEventRef probe = CGEventCreate(NULL);
            CGPoint pointer = probe ? CGEventGetLocation(probe) : CGPointZero;
            if (probe) CFRelease(probe);
            if (status == WS_OK) status = ws_pointer_ready(&pointer, 1, target_pid, 0, &previous);
        }
        if (status != WS_OK) return status;
        CGEventRef event = CGEventCreateScrollWheelEvent(ws_source(), kCGScrollEventUnitLine, 2, -dy, -dx);
        if (event) CGEventSetFlags(event, 0);
        ws_post(event, 0);
        ws_hand_back(previous, background);
        return WS_OK;
    }
}

/// ANSI virtual key codes.
static NSDictionary<NSString *, NSNumber *> *ws_key_codes(void) {
    static NSDictionary *codes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        codes = @{
            @"return" : @36, @"tab" : @48, @"space" : @49, @"delete" : @51, @"escape" : @53, @"forwarddelete" : @117,
            @"home" : @115, @"end" : @119, @"pageup" : @116, @"pagedown" : @121, @"left" : @123, @"right" : @124,
            @"down" : @125, @"up" : @126, @"f1" : @122, @"f2" : @120, @"f3" : @99, @"f4" : @118, @"f5" : @96, @"f6" : @97,
            @"f7" : @98, @"f8" : @100, @"f9" : @101, @"f10" : @109, @"f11" : @103, @"f12" : @111,
            @"-" : @27, @"=" : @24, @"[" : @33, @"]" : @30, @"\\" : @42, @";" : @41, @"'" : @39, @"," : @43, @"." : @47,
            @"/" : @44, @"`" : @50,
            @"a" : @0, @"s" : @1, @"d" : @2, @"f" : @3, @"h" : @4, @"g" : @5, @"z" : @6, @"x" : @7, @"c" : @8, @"v" : @9,
            @"b" : @11, @"q" : @12, @"w" : @13, @"e" : @14, @"r" : @15, @"y" : @16, @"t" : @17, @"o" : @31, @"u" : @32,
            @"i" : @34, @"p" : @35, @"l" : @37, @"j" : @38, @"k" : @40, @"n" : @45, @"m" : @46,
            @"1" : @18, @"2" : @19, @"3" : @20, @"4" : @21, @"6" : @22, @"5" : @23, @"9" : @25, @"7" : @26, @"8" : @28, @"0" : @29,
        };
    });
    return codes;
}

/// Modifiers in the order cmd, shift, alt, ctrl, fn, then one key, or nil when that is not what
/// the combo is.
static NSArray<NSString *> *ws_combo_parts(NSString *combo) {
    static NSDictionary *alias;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        alias = @{
            @"command" : @"cmd", @"meta" : @"cmd", @"super" : @"cmd", @"option" : @"alt", @"opt" : @"alt", @"control" : @"ctrl",
            @"enter" : @"return", @"backspace" : @"delete", @"esc" : @"escape", @"minus" : @"-", @"plus" : @"=", @"equals" : @"=",
            @"comma" : @",", @"period" : @".", @"slash" : @"/", @"arrowleft" : @"left", @"arrowright" : @"right",
            @"arrowup" : @"up", @"arrowdown" : @"down", @"page_up" : @"pageup", @"page_down" : @"pagedown", @"del" : @"forwarddelete",
        };
    });
    NSString *text = combo.lowercaseString;
    if ([text isEqual:@"+"]) text = @"plus";
    if ([text hasSuffix:@"++"]) text = [[text substringToIndex:text.length - 1] stringByAppendingString:@"plus"];
    NSMutableSet *modifiers = [NSMutableSet new];
    NSString *key = nil;
    NSArray *order = @[ @"cmd", @"shift", @"alt", @"ctrl", @"fn" ];
    for (NSString *raw in [text componentsSeparatedByString:@"+"]) {
        NSString *part = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        part = alias[part] ?: part;
        if ([order containsObject:part]) { [modifiers addObject:part]; continue; }
        if (key || !ws_key_codes()[part]) return nil;
        key = part;
    }
    if (!key) return nil;
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *m in order) if ([modifiers containsObject:m]) [parts addObject:m];
    [parts addObject:key];
    return parts;
}

static int32_t ws_parse_combo(NSString *combo, CGKeyCode *code, CGEventFlags *flags) {
    NSArray<NSString *> *parts = combo ? ws_combo_parts(combo) : nil;
    if (!parts) return WS_ERR_ARG;
    *code = ws_key_codes()[parts.lastObject].unsignedShortValue;
    *flags = 0;
    if ([parts containsObject:@"cmd"]) *flags |= kCGEventFlagMaskCommand;
    if ([parts containsObject:@"shift"]) *flags |= kCGEventFlagMaskShift;
    if ([parts containsObject:@"alt"]) *flags |= kCGEventFlagMaskAlternate;
    if ([parts containsObject:@"ctrl"]) *flags |= kCGEventFlagMaskControl;
    if ([parts containsObject:@"fn"]) *flags |= kCGEventFlagMaskSecondaryFn;
    return WS_OK;
}

int32_t ws_mac_combo_parse(const char *combo, int32_t *out_code, int64_t *out_flags) {
    @autoreleasepool {
        CGKeyCode code = 0;
        CGEventFlags flags = 0;
        if (!out_code || !out_flags || ws_parse_combo(ws_string(combo), &code, &flags) != WS_OK) return WS_ERR_ARG;
        *out_code = code;
        *out_flags = (int64_t)flags;
        return WS_OK;
    }
}

static void ws_key(CGKeyCode code, CGEventFlags flags, pid_t pid) {
    for (int down = 1; down >= 0; down--) {
        CGEventRef event = CGEventCreateKeyboardEvent(ws_source(), code, down);
        if (!event) continue;
        // Arrows and function keys carry these two on real hardware; keep them, drop whatever the
        // person happens to be holding.
        CGEventFlags native = CGEventGetFlags(event) & (kCGEventFlagMaskNumericPad | kCGEventFlagMaskSecondaryFn);
        CGEventSetFlags(event, native | flags);
        ws_post(event, pid);
    }
}

/// Type `text` as Unicode, so it does not depend on the keyboard layout. `newline` is the flags
/// to press Return with. Stops when the person does, or when another app takes the keyboard.
static int32_t ws_type(NSString *text, CGEventFlags newline, pid_t target, int32_t background) {
    NSString *plain = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    pid_t pid = background ? target : 0;
    NSUInteger i = 0, n = plain.length;
    while (i < n) {
        if (atomic_load(&g_stopped)) return WS_ERR_STOPPED;
        if (!background && target > 0 && ws_mac_frontmost_pid() != target) return WS_ERR_NOT_FRONT;
        unichar c = [plain characterAtIndex:i];
        if (c == '\n' || c == '\t') {
            ws_key(c == '\n' ? 36 : 48, c == '\n' ? newline : 0, pid);
            i++;
        } else {
            unichar chunk[20];
            NSUInteger count = 0;
            while (i + count < n && count < 20) {
                unichar next = [plain characterAtIndex:i + count];
                if (next == '\n' || next == '\t') break;
                chunk[count++] = next;
            }
            // Do not split an emoji across two events.
            if (count > 1 && i + count < n && CFStringIsSurrogateHighCharacter(chunk[count - 1])) count--;
            for (int down = 1; down >= 0; down--) {
                CGEventRef event = CGEventCreateKeyboardEvent(ws_source(), 0, down);
                if (!event) return WS_ERR_FAILED;
                CGEventSetFlags(event, 0);
                CGEventKeyboardSetUnicodeString(event, count, chunk);
                ws_post(event, pid);
            }
            i += count;
        }
        usleep(1000);
    }
    return WS_OK;
}

int32_t ws_mac_type_unicode(const char *utf8, int32_t target_pid, int32_t background) {
    @autoreleasepool {
        NSString *text = ws_string(utf8);
        if (!text) return WS_ERR_ARG;
        int32_t status = ws_may_act();
        if (status == WS_OK) status = ws_keyboard_ready(target_pid, background);
        return status == WS_OK ? ws_type(text, 0, target_pid, background) : status;
    }
}

int32_t ws_mac_key_combo(const char *combo, int32_t target_pid, int32_t background) {
    @autoreleasepool {
        CGKeyCode code = 0;
        CGEventFlags flags = 0;
        int32_t status = ws_parse_combo(ws_string(combo), &code, &flags);
        if (status == WS_OK) status = ws_may_act();
        if (status == WS_OK) status = ws_keyboard_ready(target_pid, background);
        if (status == WS_OK) ws_key(code, flags, background ? target_pid : 0);
        return status;
    }
}

// MARK: - Accessibility actions

/// An action that opens a dialog often answers only once the dialog closes. Running into the
/// timeout means the app has it, so report that instead of a failure: retrying would do it twice.
static int32_t ws_perform(id element, CFStringRef action) {
    ws_ax_setup();
    int64_t start = ws_mac_now_ms();
    AXError error = AXUIElementPerformAction((__bridge AXUIElementRef)element, action);
    if (error == kAXErrorSuccess) return WS_OK;
    if (error == kAXErrorCannotComplete && ws_mac_now_ms() - start >= WS_AX_TIMEOUT_MS * 8 / 10) return WS_UNVERIFIED;
    if (error == kAXErrorInvalidUIElement) return WS_ERR_NOT_FOUND;
    return WS_ERR_FAILED;
}

int32_t ws_mac_ax_press(int32_t slot) {
    @autoreleasepool {
        id element = ws_slot(slot, NULL, NULL);
        if (!element) return WS_ERR_NOT_FOUND;
        int32_t status = ws_may_act();
        return status == WS_OK ? ws_perform(element, kAXPressAction) : status;
    }
}

static NSString *ws_element_value(id element) {
    id value = ws_ax_copy((__bridge AXUIElementRef)element, kAXValueAttribute);
    if ([value isKindOfClass:NSAttributedString.class]) return [value string];
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

/// Undo what text systems do on their own: curly quotes, hard spaces, a trailing line break.
static NSString *ws_plain(NSString *s) {
    NSMutableString *out = [s mutableCopy];
    NSDictionary *map = @{ @"\u2018" : @"'", @"\u2019" : @"'", @"\u201c" : @"\"", @"\u201d" : @"\"", @"\u00a0" : @" ",
                           @"\u2028" : @"\n", @"\r\n" : @"\n", @"\r" : @"\n" };
    for (NSString *from in map) [out replaceOccurrencesOfString:from withString:map[from] options:NSLiteralSearch range:NSMakeRange(0, out.length)];
    while ([out hasSuffix:@"\n"]) [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)];
    return out;
}

static NSUInteger ws_characters(NSString *s) {
    __block NSUInteger n = 0;
    [s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByComposedCharacterSequences
                       usingBlock:^(__unused NSString *part, __unused NSRange a, __unused NSRange b, __unused BOOL *stop) { n++; }];
    return n;
}

/// Whether a field shows what was typed. A password field shows bullets, so only the length can
/// be compared there.
static BOOL ws_landed(NSString *shown, NSString *typed) {
    if (!typed.length) return !shown.length;
    if (!shown.length) return NO;
    if ([ws_plain(shown) isEqual:ws_plain(typed)]) return YES;
    NSCharacterSet *notBullet = [NSCharacterSet characterSetWithCharactersInString:@"•●*"].invertedSet;
    return [shown rangeOfCharacterFromSet:notBullet].location == NSNotFound && ws_characters(shown) == ws_characters(typed);
}

static BOOL ws_is_focused(id element) {
    id focused = ws_ax_copy((__bridge AXUIElementRef)element, kAXFocusedAttribute);
    return [focused isKindOfClass:NSNumber.class] && [focused boolValue];
}

/// Focus a field and select its contents without moving the pointer.
static BOOL ws_focus_and_select(id element, pid_t pid) {
    AXUIElementRef ref = (__bridge AXUIElementRef)element;
    id app = ws_ax_app(pid), window = ws_ax_copy(ref, kAXWindowAttribute);
    // Each toolkit honours a different way of asking: the element, the app, or window then element.
    BOOL took = NO;
    for (int round = 0; round < 6 && !took; round++) {
        if (round % 3 == 1) AXUIElementSetAttributeValue((__bridge AXUIElementRef)app, kAXFocusedUIElementAttribute, ref);
        else {
            if (round % 3 == 2 && ws_is_element(window)) {
                AXUIElementSetAttributeValue((__bridge AXUIElementRef)window, kAXMainAttribute, kCFBooleanTrue);
                AXUIElementSetAttributeValue((__bridge AXUIElementRef)window, kAXFocusedAttribute, kCFBooleanTrue);
            }
            AXUIElementSetAttributeValue(ref, kAXFocusedAttribute, kCFBooleanTrue);
        }
        // Browsers move focus a moment later.
        for (int i = 0; i < 6 && !(took = ws_is_focused(element)); i++) ws_pause(20);
    }
    if (!took) return NO;
    NSUInteger length = ws_element_value(element).length;
    if (!length) return YES;
    CFRange range = CFRangeMake(0, (CFIndex)length);
    id value = CFBridgingRelease(AXValueCreate(kAXValueTypeCFRange, &range));
    return AXUIElementSetAttributeValue(ref, kAXSelectedTextRangeAttribute, (__bridge CFTypeRef)value) == kAXErrorSuccess;
}

static int32_t ws_type_and_check(id element, NSString *text, pid_t pid, int32_t background) {
    int32_t status = WS_OK;
    if (text.length) status = ws_type(text, kCGEventFlagMaskShift, pid, background);
    else ws_key(51, 0, background ? pid : 0);
    if (status != WS_OK) return status;
    for (int i = 0; i < 40; i++) {
        if (ws_landed(ws_element_value(element), text)) return WS_OK;
        ws_pause(15);
    }
    return ws_element_value(element) ? WS_ERR_READBACK : WS_UNVERIFIED;
}

int32_t ws_mac_fill_slot(int32_t slot, const char *utf8, int32_t target_pid, int32_t background) {
    @autoreleasepool {
        WSRecord *record = nil;
        pid_t pid = 0;
        id element = ws_slot(slot, &record, &pid);
        NSString *text = ws_string(utf8);
        if (!text) return WS_ERR_ARG;
        if (!element) return WS_ERR_NOT_FOUND;
        int32_t status = ws_may_act();
        if (status != WS_OK) return status;
        // Return in a one-line field submits the form, which nobody approved as part of a fill.
        if (record.oneLine)
            text = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
        // The slot belongs to one app. Another `target_pid` means the caller's snapshot is out of date.
        if (target_pid > 0 && target_pid != pid) return WS_ERR_NOT_FOUND;
        if ((status = ws_keyboard_ready(pid, background)) != WS_OK) return status;

        // Writing the value directly looks right and often is not: SwiftUI, React, and most web
        // inputs never hear about it. Real key events work everywhere.
        if (ws_focus_and_select(element, pid)) {
            status = ws_type_and_check(element, text, pid, background);
            if (status != WS_ERR_READBACK || background) return status;
        } else if (background) return WS_ERR_FOCUS;

        // A browser can report focus before the page has taken the keyboard. A real click settles it.
        CGRect frame = ws_ax_frame((__bridge AXUIElementRef)element);
        CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        pid_t previous = 0;
        if (frame.size.width < 1 || frame.size.height < 1) return WS_ERR_FOCUS;
        if ((status = ws_pointer_ready(&center, 1, pid, 0, &previous)) != WS_OK) return status;
        ws_click_at(center, 0, 1);
        ws_pause(120);
        if ((status = ws_keyboard_ready(pid, 0)) != WS_OK) return status;
        // Select All in whatever does have focus, then typing, would wipe the wrong field.
        id focused = ws_ax_copy((__bridge AXUIElementRef)ws_ax_app(pid), kAXFocusedUIElementAttribute);
        if (ws_is_element(focused) && ![focused isEqual:element] && !ws_is_focused(element)) return WS_ERR_FOCUS;
        if (ws_element_value(element).length) ws_key(0, kCGEventFlagMaskCommand, 0);
        return ws_type_and_check(element, text, pid, 0);
    }
}

static BOOL ws_title_is(id element, NSString *wanted) {
    NSString *title = ws_ax_string((__bridge AXUIElementRef)element, kAXTitleAttribute);
    return title && [title caseInsensitiveCompare:wanted] == NSOrderedSame;
}

static id ws_find_option(id control, NSString *wanted) {
    NSArray *level = ws_ax_children((__bridge AXUIElementRef)control);
    for (int depth = 0; depth < 3 && level.count; depth++) {
        NSMutableArray *next = [NSMutableArray new];
        for (id child in level) {
            if (ws_title_is(child, wanted)) return child;
            [next addObjectsFromArray:ws_ax_children((__bridge AXUIElementRef)child)];
        }
        level = next;
    }
    return nil;
}

/// Browsers show a <select>'s options in a list that is not a child of the control.
static id ws_find_open_option(id app, NSString *wanted) {
    NSMutableArray *queue = [ws_ax_children((__bridge AXUIElementRef)app) mutableCopy];
    NSSet *containers = [NSSet setWithObjects:@"AXMenu", @"AXWindow", @"AXGroup", @"AXList", @"AXUnknown", @"AXScrollArea", nil];
    for (NSUInteger i = 0; i < queue.count && i < 600; i++) {
        NSString *role = ws_ax_string((__bridge AXUIElementRef)queue[i], kAXRoleAttribute);
        if ([role isEqual:@"AXMenuItem"] && ws_title_is(queue[i], wanted)) return queue[i];
        if (role && [containers containsObject:role]) [queue addObjectsFromArray:ws_ax_children((__bridge AXUIElementRef)queue[i])];
    }
    return nil;
}

static BOOL ws_shows(id element, NSString *wanted, int tries) {
    for (int i = 0; i < tries; i++) {
        NSString *value = ws_element_value(element);
        if (value && [value caseInsensitiveCompare:wanted] == NSOrderedSame) return YES;
        ws_pause(20);
    }
    return NO;
}

int32_t ws_mac_select_slot(int32_t slot, const char *option) {
    @autoreleasepool {
        pid_t pid = 0;
        id element = ws_slot(slot, NULL, &pid);
        NSString *wanted = [ws_string(option) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!wanted.length) return WS_ERR_ARG;
        if (!element) return WS_ERR_NOT_FOUND;
        int32_t status = ws_may_act();
        if (status != WS_OK) return status;
        // AppKit keeps the options as children even while the menu is closed.
        id hit = ws_find_option(element, wanted);
        if (hit) {
            status = ws_perform(hit, kAXPressAction);
            if (status < 0) return status;
            return ws_shows(element, wanted, 15) ? WS_OK : WS_UNVERIFIED;
        }
        // Others build them on opening. The press returns only when the menu closes, so do it elsewhere.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ ws_perform(element, kAXPressAction); });
        id app = ws_ax_app(pid);
        int64_t deadline = ws_mac_now_ms() + 2500;
        while (!hit && ws_mac_now_ms() < deadline && !atomic_load(&g_stopped)) {
            ws_pause(40);
            hit = ws_find_option(element, wanted) ?: ws_find_open_option(app, wanted);
        }
        if (hit) {
            ws_perform(hit, kAXPressAction);
            return ws_shows(element, wanted, 15) ? WS_OK : WS_ERR_READBACK;
        }
        // Do not leave the menu hanging open.
        id menu = ws_ax_children((__bridge AXUIElementRef)element).firstObject;
        if (menu) AXUIElementPerformAction((__bridge AXUIElementRef)menu, kAXCancelAction);
        return atomic_load(&g_stopped) ? WS_ERR_STOPPED : WS_ERR_NOT_FOUND;
    }
}

// MARK: - The menu bar as an API

@interface WSCommand : NSObject
@property NSArray<NSString *> *path;
@property id element;
@property NSString *combo; // nil when it has no shortcut
@end
@implementation WSCommand
@end

/// Combo for a menu item's shortcut attributes. Modifier bits: 1 shift, 2 alt, 4 ctrl, 8 no cmd.
static NSString *ws_menu_combo(NSString *character, NSNumber *virtualKey, int modifiers) {
    NSString *key = nil;
    if (character.length) {
        NSDictionary *named = @{ @"\b" : @"delete", @"\x7f" : @"delete", @"\r" : @"return", @"\n" : @"return", @"\t" : @"tab",
                                 @"\x1b" : @"escape", @" " : @"space", @"\u232b" : @"delete", @"\u2326" : @"forwarddelete",
                                 @"+" : @"=", @"\uf728" : @"forwarddelete", @"\uf700" : @"up", @"\uf701" : @"down",
                                 @"\uf702" : @"left", @"\uf703" : @"right" };
        key = named[character] ?: character.lowercaseString;
    } else if (virtualKey) {
        key = [ws_key_codes() allKeysForObject:@(virtualKey.intValue)].firstObject;
    }
    if (!key) return nil;
    NSMutableArray *parts = [NSMutableArray new];
    if (!(modifiers & 8)) [parts addObject:@"cmd"];
    if (modifiers & 1) [parts addObject:@"shift"];
    if (modifiers & 2) [parts addObject:@"alt"];
    if (modifiers & 4) [parts addObject:@"ctrl"];
    [parts addObject:key];
    return [parts componentsJoinedByString:@"+"];
}

static void ws_walk_menu(id element, NSArray *path, int depth, int64_t deadline, NSMutableArray<WSCommand *> *found) {
    for (id child in ws_ax_children((__bridge AXUIElementRef)element)) {
        if (ws_mac_now_ms() > deadline) return;
        AXUIElementRef ref = (__bridge AXUIElementRef)child;
        if ([ws_ax_string(ref, kAXRoleAttribute) isEqual:@"AXMenu"]) { ws_walk_menu(child, path, depth, deadline, found); continue; }
        NSString *title = ws_ax_string(ref, kAXTitleAttribute);
        // The Apple menu is system commands and long lists of recent items.
        if (!title.length || (depth == 0 && [title isEqual:@"Apple"])) continue;
        NSArray *here = [path arrayByAddingObject:title];
        if (ws_ax_children(ref).count) {
            if (depth < 3) ws_walk_menu(child, here, depth + 1, deadline, found);
            continue;
        }
        WSCommand *command = [WSCommand new];
        command.path = here;
        command.element = child;
        id key = ws_ax_copy(ref, CFSTR("AXMenuItemCmdVirtualKey")), modifiers = ws_ax_copy(ref, CFSTR("AXMenuItemCmdModifiers"));
        command.combo = ws_menu_combo(ws_ax_string(ref, CFSTR("AXMenuItemCmdChar")), [key isKindOfClass:NSNumber.class] ? key : nil,
                                      [modifiers isKindOfClass:NSNumber.class] ? [modifiers intValue] : 0);
        [found addObject:command];
    }
}

/// Every command in an app's menu bar. Titles change ("Undo Typing"), and what a shortcut means
/// feeds the safety gate, so the cache is short-lived.
static NSArray<WSCommand *> *ws_menu_commands(pid_t pid, BOOL refresh) {
    static NSMutableDictionary<NSNumber *, NSArray *> *cache;
    @synchronized(ws_slots_lock()) {
        if (!cache) cache = [NSMutableDictionary new];
        NSArray *entry = cache[@(pid)];
        if (!refresh && entry && ws_mac_now_ms() - [entry[0] longLongValue] < 15000) return entry[1];
    }
    NSMutableArray<WSCommand *> *found = [NSMutableArray new];
    id bar = ws_ax_copy((__bridge AXUIElementRef)ws_ax_app(pid), kAXMenuBarAttribute);
    if (ws_is_element(bar)) ws_walk_menu(bar, @[], 0, ws_mac_now_ms() + WS_SNAPSHOT_BUDGET_MS, found);
    @synchronized(ws_slots_lock()) { cache[@(pid)] = @[ @(ws_mac_now_ms()), found ]; }
    return found;
}

/// A menu title without case or the one ellipsis that may end it. Dots anywhere else are kept:
/// "Del...ete" must not name "Delete", since the safety gate judged it as other words.
static NSString *ws_menu_title(NSString *title) {
    NSString *s = [title.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    for (NSString *end in @[ @"…", @"..." ])
        if ([s hasSuffix:end]) { s = [s substringToIndex:s.length - end.length]; break; }
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

static NSArray<NSString *> *ws_menu_key(NSArray<NSString *> *path) {
    NSMutableArray *out = [NSMutableArray new];
    for (NSString *part in path) [out addObject:ws_menu_title(part)];
    return out;
}

static pid_t ws_target_or_front(int32_t target_pid) { return target_pid > 0 ? target_pid : ws_mac_frontmost_pid(); }

int32_t ws_mac_press_menu(const char *path, int32_t target_pid) {
    @autoreleasepool {
        NSString *text = ws_string(path);
        if (!text.length) return WS_ERR_ARG;
        int32_t status = ws_may_act();
        if (status != WS_OK) return status;
        pid_t pid = ws_target_or_front(target_pid);
        if (pid <= 0) return WS_ERR_NOT_FOUND;
        NSArray *wanted = ws_menu_key([text componentsSeparatedByString:@">"]);
        for (int refresh = 0; refresh < 2; refresh++)
            for (WSCommand *command in ws_menu_commands(pid, refresh))
                if ([ws_menu_key(command.path) isEqual:wanted]) {
                    status = ws_perform(command.element, kAXPressAction);
                    if (status >= 0 || refresh) return status;
                    break; // a cached item can be gone; read the menu again
                }
        return WS_ERR_NOT_FOUND;
    }
}

int32_t ws_mac_press_shortcut(const char *combo, int32_t target_pid, char *out_path, int32_t cap) {
    @autoreleasepool {
        NSArray *parts = ws_combo_parts(ws_string(combo) ?: @"");
        if (!parts || !out_path || cap <= 0) return WS_ERR_ARG;
        int32_t status = ws_may_act();
        if (status != WS_OK) return status;
        pid_t pid = ws_target_or_front(target_pid);
        if (pid <= 0) return WS_ERR_NOT_FOUND;
        NSString *wanted = [parts componentsJoinedByString:@"+"];
        for (int refresh = 0; refresh < 2; refresh++)
            for (WSCommand *command in ws_menu_commands(pid, refresh))
                if ([command.combo isEqual:wanted]) {
                    status = ws_perform(command.element, kAXPressAction);
                    if (status >= 0) return ws_write([command.path componentsJoinedByString:@" > "], out_path, cap);
                    if (refresh) return status;
                    break;
                }
        return WS_ERR_NOT_FOUND;
    }
}

int32_t ws_mac_menu_meaning(const char *combo, int32_t target_pid, char *out_path, int32_t cap) {
    @autoreleasepool {
        NSArray *parts = ws_combo_parts(ws_string(combo) ?: @"");
        if (!parts || !out_path || cap <= 0) return WS_ERR_ARG;
        if (!AXIsProcessTrusted()) return WS_ERR_PERMISSION;
        pid_t pid = ws_target_or_front(target_pid);
        if (pid <= 0) return WS_ERR_NOT_FOUND;
        NSString *wanted = [parts componentsJoinedByString:@"+"];
        for (WSCommand *command in ws_menu_commands(pid, NO))
            if ([command.combo isEqual:wanted]) return ws_write([command.path componentsJoinedByString:@" > "], out_path, cap);
        return WS_ERR_NOT_FOUND;
    }
}

// MARK: - Screen

static CGRect g_focus; // guarded by the WSScreen class lock

@interface WSScreen : NSObject <SCStreamOutput, SCStreamDelegate>
@property SCStream *stream;
@property double scale; // screen points per pixel
@property CGDirectDisplayID display;
@end

@implementation WSScreen {
    CVPixelBufferRef _latest;
    NSMutableData *_samples;
    NSMutableData *_runs;
    NSData *_busyAtAction;
    CGRect _sampleFocus;
    CFTimeInterval _lastSample;
    int32_t _changes;
}

- (void)dealloc { if (_latest) CVPixelBufferRelease(_latest); }

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    if ([[attachments.firstObject objectForKey:SCStreamFrameInfoStatus] integerValue] != SCFrameStatusComplete) return;
    CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
    if (!buffer) return;
    CGRect focus;
    @synchronized(WSScreen.class) { focus = g_focus; }
    NSMutableData *samples = [self sampleBuffer:buffer focus:focus];
    @synchronized(self) {
        [self compareSamples:samples focus:focus time:NSProcessInfo.processInfo.systemUptime];
        CVPixelBufferRetain(buffer);
        if (_latest) CVPixelBufferRelease(_latest);
        _latest = buffer;
    }
}

// Called under the stream lock or with an isolated synthetic test stream.
- (void)compareSamples:(NSMutableData *)samples focus:(CGRect)focus time:(CFTimeInterval)now {
    // macOS marks the whole display dirty when any window changes, so compare pixels on a
    // sparse grid. A blinking caret or a clock tick stays under the threshold.
    NSUInteger total = samples.length / 4, differing = total;
    // Track runs of nearby dirty samples. Only suppress persistent local
    // animation, never a broad repaint, a new focus, or a change after idle.
    if (_samples.length != samples.length || !CGRectEqualToRect(focus, _sampleFocus) ||
        now - _lastSample > 0.25) {
        _busyAtAction = nil;
        _runs = [NSMutableData dataWithLength:(total + 15) / 16];
    }
    if (_samples.length == samples.length && CGRectEqualToRect(focus, _sampleFocus)) {
        const uint32_t *a = _samples.bytes, *b = samples.bytes;
        differing = 0;
        uint8_t *runs = _runs.mutableBytes;
        const uint8_t *mask = _busyAtAction.bytes;
        NSUInteger busy = 0;
        for (NSUInteger i = 0; i < total; i += 16) {
            NSUInteger dirty = 0;
            for (NSUInteger j = i; j < MIN(i + 16, total); j++) dirty += a[j] != b[j];
            uint8_t *run = &runs[i / 16];
            if (mask && mask[i / 16] >= 2) busy += dirty;
            *run = dirty ? MIN(2, *run + 1) : 0;
            differing += dirty;
        }
        if (busy <= total / 8) differing -= busy;
    }
    _lastSample = now;
    _sampleFocus = focus;
    _samples = samples;
    if (differing >= MAX(4.0, total * 0.0004)) _changes++;
}

- (NSMutableData *)sampleBuffer:(CVPixelBufferRef)buffer focus:(CGRect)focus {
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    CGRect full = CGRectMake(0, 0, width, height), region = full;
    BOOL narrowed = focus.size.width > 0 && focus.size.height > 0;
    if (narrowed) region = CGRectIntegral(CGRectIntersection(full, CGRectMake(focus.origin.x / self.scale, focus.origin.y / self.scale,
                                                                              focus.size.width / self.scale, focus.size.height / self.scale)));
    NSMutableData *samples = [NSMutableData new];
    if (CGRectIsEmpty(region)) return samples;
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t stride = CVPixelBufferGetBytesPerRow(buffer), step = narrowed ? 3 : 6;
    for (size_t y = CGRectGetMinY(region); base && y < CGRectGetMaxY(region) && y < height; y += step) {
        const uint32_t *row = (const uint32_t *)(base + y * stride);
        for (size_t x = CGRectGetMinX(region); x < CGRectGetMaxX(region) && x < width; x += step) [samples appendBytes:&row[x] length:4];
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return samples;
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error { @synchronized(self) { self.stream = nil; } }

// Freeze the pre-action mask. An animation started by this action must
// still hold settle open, even if it runs for several consecutive frames.
- (int32_t)mark {
    @synchronized(self) {
        _busyAtAction = [_runs copy];
        return _changes;
    }
}

- (int32_t)changes { @synchronized(self) { return _changes; } }

- (CVPixelBufferRef)copyLatest CF_RETURNS_RETAINED {
    @synchronized(self) { return _latest ? CVPixelBufferRetain(_latest) : NULL; }
}
@end

static WSScreen *g_screen; // guarded by the WSScreen class lock

static WSScreen *ws_screen(void) {
    @synchronized(WSScreen.class) { return g_screen.stream ? g_screen : nil; }
}

/// ScreenCaptureKit can stop answering for minutes. Every call into it is given a limit, and an
/// answer that comes later is ignored. Returns nil on timeout or error.
static id ws_bounded(double seconds, void (^work)(void (^done)(id value))) {
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    __block id result = nil;
    NSObject *lock = [NSObject new];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        work(^(id value) {
            @synchronized(lock) { result = value; }
            dispatch_semaphore_signal(finished);
        });
    });
    if (dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)))) return nil;
    @synchronized(lock) { return result; }
}

static SCShareableContent *ws_shareable(double seconds) {
    return ws_bounded(seconds, ^(void (^done)(id)) {
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES
                                                     completionHandler:^(SCShareableContent *content, __unused NSError *error) { done(content); }];
    });
}

/// The whole display without our own overlay, so the agent never reads its own annotations.
static SCContentFilter *ws_display_filter(SCShareableContent *content, SCDisplay *display) {
    NSMutableArray *own = [NSMutableArray new];
    for (SCRunningApplication *app in content.applications) if (app.processID == getpid()) [own addObject:app];
    return [[SCContentFilter alloc] initWithDisplay:display excludingApplications:own exceptingWindows:@[]];
}

static SCDisplay *ws_pick_display(SCShareableContent *content, CGDirectDisplayID selected) {
    for (SCDisplay *display in content.displays) if (display.displayID == selected) return display;
    return nil;
}

static void ws_stop_stream(SCStream *stream, double seconds) {
    if (!stream) return;
    ws_bounded(seconds, ^(void (^done)(id)) { [stream stopCaptureWithCompletionHandler:^(__unused NSError *error) { done(@YES); }]; });
}

int32_t ws_mac_screen_start(int32_t max_long_edge) {
    return ws_mac_screen_start_display(max_long_edge, 0);
}

void ws_mac_screen_origin(double *x, double *y) {
    WSScreen *screen = ws_screen();
    CGPoint p = screen ? CGDisplayBounds(screen.display).origin : CGPointZero;
    if (x) *x = p.x;
    if (y) *y = p.y;
}

int32_t ws_mac_screen_start_display(int32_t max_long_edge, int32_t display_index) {
    @autoreleasepool {
        CGDirectDisplayID ids[64];
        uint32_t count = 0;
        if (CGGetActiveDisplayList(64, ids, &count) != kCGErrorSuccess || (uint32_t)display_index >= count) return WS_ERR_NOT_FOUND;
        if (ws_screen().display == ids[display_index]) return WS_OK;
        if (ws_screen()) ws_mac_screen_stop();
        if (!CGPreflightScreenCaptureAccess()) return WS_ERR_PERMISSION;
        SCShareableContent *content = ws_shareable(5);
        if (!content) return WS_ERR_TIMEOUT;
        SCDisplay *display = ws_pick_display(content, ids[display_index]);
        if (!display) return WS_ERR_NOT_FOUND;
        double edge = max_long_edge > 0 ? MIN(MAX(max_long_edge, 320), 4096) : 1280;
        double factor = MIN(1.0, edge / MAX(display.width, display.height));
        SCStreamConfiguration *config = [SCStreamConfiguration new];
        config.width = (size_t)(display.width * factor);
        config.height = (size_t)(display.height * factor);
        config.minimumFrameInterval = CMTimeMake(1, 30);
        config.pixelFormat = kCVPixelFormatType_32BGRA;
        config.showsCursor = NO; // the pointer is the person's, not part of the screen
        config.queueDepth = 4;
        WSScreen *screen = [WSScreen new];
        screen.display = display.displayID;
        screen.scale = (double)display.width / config.width;
        SCStream *stream = [[SCStream alloc] initWithFilter:ws_display_filter(content, display) configuration:config delegate:screen];
        dispatch_queue_t queue = dispatch_queue_create("wingsuit.screen", DISPATCH_QUEUE_SERIAL);
        if (![stream addStreamOutput:screen type:SCStreamOutputTypeScreen sampleHandlerQueue:queue error:NULL]) return WS_ERR_FAILED;
        NSNumber *started = ws_bounded(5, ^(void (^done)(id)) {
            [stream startCaptureWithCompletionHandler:^(NSError *error) { done(@(error == nil)); }];
        });
        if (!started.boolValue) {
            // It may still start later, with nobody left to stop it.
            ws_stop_stream(stream, 1);
            return started ? WS_ERR_FAILED : WS_ERR_TIMEOUT;
        }
        SCStream *extra = nil;
        @synchronized(WSScreen.class) {
            if (g_screen.stream) extra = stream; // two threads started at once
            else { screen.stream = stream; g_screen = screen; }
        }
        ws_stop_stream(extra, 1);
        return WS_OK;
    }
}

void ws_mac_screen_stop(void) {
    @autoreleasepool {
        SCStream *stream;
        @synchronized(WSScreen.class) { stream = g_screen.stream; g_screen = nil; }
        ws_stop_stream(stream, 2);
    }
}

double ws_mac_screen_scale(void) { @autoreleasepool { return ws_screen().scale; } }

int32_t ws_mac_screen_mark(void) { @autoreleasepool { return [ws_screen() mark]; } }
int32_t ws_mac_screen_change_count(void) { @autoreleasepool { return ws_screen().changes; } }

void ws_mac_screen_focus(double x, double y, double w, double h) {
    @autoreleasepool {
        BOOL valid = ws_point_ok(x, y) && ws_point_ok(w, h) && w > 0 && h > 0;
        double ox, oy;
        ws_mac_screen_origin(&ox, &oy);
        x -= ox;
        y -= oy;
        @synchronized(WSScreen.class) { g_focus = valid ? CGRectMake(x, y, w, h) : CGRectZero; }
    }
}

static int32_t ws_check_size(size_t width, size_t height, const uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    *out_w = (int32_t)width;
    *out_h = (int32_t)height;
    if (!width || !height || width > 16384 || height > 16384) return WS_ERR_FAILED;
    return out && (int64_t)(width * height * 4) <= (int64_t)cap ? WS_OK : WS_ERR_BUFFER;
}

int32_t ws_mac_screen_capture_rgba(uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    @autoreleasepool {
        if (!out_w || !out_h) return WS_ERR_ARG;
        *out_w = *out_h = 0;
        WSScreen *screen = ws_screen();
        if (!screen) return WS_ERR_NOT_RUNNING;
        CVPixelBufferRef buffer = NULL;
        // The first frame lands shortly after the stream starts.
        for (int i = 0; i < 50 && !(buffer = [screen copyLatest]); i++) ws_pause(20);
        if (!buffer) return WS_ERR_TIMEOUT;
        size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
        int32_t status = ws_check_size(width, height, out, cap, out_w, out_h);
        if (status == WS_OK && CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess) {
            const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
            size_t stride = CVPixelBufferGetBytesPerRow(buffer);
            if (!base) status = WS_ERR_FAILED;
            for (size_t y = 0; base && y < height; y++) {
                const uint8_t *from = base + y * stride;
                uint8_t *to = out + y * width * 4;
                for (size_t x = 0; x < width; x++, from += 4, to += 4) { to[0] = from[2]; to[1] = from[1]; to[2] = from[0]; to[3] = 255; }
            }
            CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
        } else if (status == WS_OK) status = WS_ERR_FAILED;
        CVPixelBufferRelease(buffer);
        return status == WS_OK ? (int32_t)(width * height * 4) : status;
    }
}

static int32_t ws_capture_window(int32_t pid, int32_t window_id, double *x, double *y, double *w, double *h, int32_t max_long_edge,
                                   uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    @autoreleasepool {
        if (!x || !y || !w || !h || !out_w || !out_h || (pid <= 0 && window_id <= 0)) return WS_ERR_ARG;
        *out_w = *out_h = 0;
        if (!CGPreflightScreenCaptureAccess()) return WS_ERR_PERMISSION;
        SCShareableContent *content = ws_shareable(3);
        if (!content) return WS_ERR_TIMEOUT;
        // The window whose frame is closest to the one accessibility reported.
        SCWindow *best = nil;
        double bestDistance = INFINITY;
        for (SCWindow *window in content.windows) {
            CGRect f = window.frame;
            if (window_id && window.windowID == (CGWindowID)window_id) { best = window; break; }
            if (window_id || window.owningApplication.processID != pid || f.size.width < 2 || f.size.height < 2) continue;
            double distance = fabs(f.origin.x - *x) + fabs(f.origin.y - *y) + fabs(f.size.width - *w) + fabs(f.size.height - *h);
            if (distance < bestDistance) { best = window; bestDistance = distance; }
        }
        if (!best) return WS_ERR_NOT_FOUND;
        CGRect frame = best.frame;
        double edge = max_long_edge > 0 ? MIN(MAX(max_long_edge, 320), 4096) : 1280;
        double factor = MIN(1.0, edge / MAX(frame.size.width, frame.size.height));
        SCStreamConfiguration *config = [SCStreamConfiguration new];
        config.width = (size_t)MAX(1, frame.size.width * factor);
        config.height = (size_t)MAX(1, frame.size.height * factor);
        config.showsCursor = NO;
        config.ignoreShadowsSingleWindow = YES; // a shadow would shift every coordinate
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:best];
        id picture = ws_bounded(3, ^(void (^done)(id)) {
            [SCScreenshotManager captureImageWithFilter:filter configuration:config
                                      completionHandler:^(CGImageRef image, __unused NSError *error) { done((__bridge id)image); }];
        });
        if (!picture) return WS_ERR_TIMEOUT;
        CGImageRef image = (__bridge CGImageRef)picture;
        size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
        int32_t status = ws_check_size(width, height, out, cap, out_w, out_h);
        if (status != WS_OK) return status;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef context = CGBitmapContextCreate(out, width, height, 8, width * 4, space,
                                                     (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(space);
        if (!context) return WS_ERR_FAILED;
        CGContextSetRGBFillColor(context, 0, 0, 0, 1);
        CGContextFillRect(context, CGRectMake(0, 0, width, height));
        CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
        CGContextRelease(context);
        for (size_t i = 3; i < width * height * 4; i += 4) out[i] = 255;
        *x = frame.origin.x; *y = frame.origin.y; *w = frame.size.width; *h = frame.size.height;
        return (int32_t)(width * height * 4);
    }
}

// MARK: - Watchdog

enum { APPROVAL_NONE, APPROVAL_WAITING, APPROVAL_YES, APPROVAL_NO };
static atomic_int g_approval, g_ptt;
static atomic_llong g_human_ms, g_escape_ms; // 0 = never
static CFMachPortRef g_tap;                  // guarded by the WSRecord class lock
static CFRunLoopRef g_tap_loop;

static BOOL ws_answer(int answer) {
    int waiting = APPROVAL_WAITING;
    return atomic_compare_exchange_strong(&g_approval, &waiting, answer);
}

/// What one event means. Returns YES when it answered the agent's question and must not also be
/// typed into whatever app has focus.
static BOOL ws_watch(CGEventType type, CGEventRef event, int64_t now) {
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == WS_EVENT_TAG) return NO; // the agent, not the person
    int64_t code = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    CGEventFlags flags = CGEventGetFlags(event);
    if (type == kCGEventFlagsChanged) {
        // 61 is Right Option; 0x40 is its own bit, so holding Left Option does not confuse it.
        if (code == 61) atomic_store(&g_ptt, (flags & 0x40) != 0);
        return NO;
    }
    if (type == kCGEventKeyDown && !CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat)) {
        if (code == 53) {
            // Count this press first: Esc twice must stop even when the first one declined a step.
            int64_t last = atomic_exchange(&g_escape_ms, now);
            if (last && now - last < 600) atomic_store(&g_stopped, 1);
            if (ws_answer(APPROVAL_NO)) return YES;
        } else if (code == 16 && (flags & kCGEventFlagMaskAlternate) && !(flags & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl))) {
            // Only a key on a real keyboard says yes: those come from no process. Another program
            // posting this key could otherwise approve on the person's behalf. Anyone may decline.
            // The answer to a question is not the person taking over.
            if (CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) == 0 && ws_answer(APPROVAL_YES)) return YES;
        }
    }
    atomic_store(&g_human_ms, now);
    return NO;
}

static CGEventRef ws_tap_callback(__unused CGEventTapProxy proxy, CGEventType type, CGEventRef event, __unused void *context) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        @synchronized(WSRecord.class) { if (g_tap) CGEventTapEnable(g_tap, true); }
        return event;
    }
    return ws_watch(type, event, ws_mac_now_ms()) ? NULL : event;
}

int32_t ws_mac_watchdog_start(void) {
    @autoreleasepool {
        @synchronized(WSRecord.class) {
            if (g_tap) return WS_OK;
            if (!AXIsProcessTrusted() && !CGPreflightListenEventAccess()) return WS_ERR_PERMISSION;
            CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved) | CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventRightMouseDown)
                | CGEventMaskBit(kCGEventOtherMouseDown) | CGEventMaskBit(kCGEventLeftMouseDragged) | CGEventMaskBit(kCGEventRightMouseDragged)
                | CGEventMaskBit(kCGEventScrollWheel) | CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventFlagsChanged);
            CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, ws_tap_callback, NULL);
            // Listening alone cannot swallow an approval key, but the kill switch still works.
            if (!tap) tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly, mask, ws_tap_callback, NULL);
            if (!tap) return WS_ERR_PERMISSION;
            // Its own thread: the kill switch must work while the agent is busy or stuck.
            dispatch_semaphore_t ready = dispatch_semaphore_create(0);
            __block CFRunLoopRef loop = NULL;
            CFRetain(tap);
            NSThread *thread = [[NSThread alloc] initWithBlock:^{
                CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
                CGEventTapEnable(tap, true);
                loop = (CFRunLoopRef)CFRetain(CFRunLoopGetCurrent());
                dispatch_semaphore_signal(ready);
                CFRunLoopRun();
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
                CFRelease(source);
                CFRelease(tap);
            }];
            thread.name = @"wingsuit.watchdog";
            thread.qualityOfService = NSQualityOfServiceUserInteractive;
            [thread start];
            dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
            g_tap = tap;
            g_tap_loop = loop;
            return WS_OK;
        }
    }
}

void ws_mac_watchdog_shutdown(void) {
    @autoreleasepool {
        @synchronized(WSRecord.class) {
            if (!g_tap) return;
            CGEventTapEnable(g_tap, false);
            CFMachPortInvalidate(g_tap);
            CFRelease(g_tap);
            g_tap = NULL;
            CFRunLoopStop(g_tap_loop);
            CFRelease(g_tap_loop);
            g_tap_loop = NULL;
        }
        atomic_store(&g_ptt, 0);
        ws_answer(APPROVAL_NO);
    }
}

int32_t ws_mac_watchdog_is_listening(void) { @synchronized(WSRecord.class) { return g_tap && CGEventTapIsEnabled(g_tap) ? 1 : 0; } }
int32_t ws_mac_watchdog_is_stopped(void) { return atomic_load(&g_stopped) ? 1 : 0; }
void ws_mac_watchdog_stop(void) { atomic_store(&g_stopped, 1); }
void ws_mac_watchdog_reset(void) { atomic_store(&g_escape_ms, 0); atomic_store(&g_stopped, 0); }
int32_t ws_mac_watchdog_ptt_down(void) { return atomic_load(&g_ptt); }

int32_t ws_mac_watchdog_human_active(int32_t within_ms) {
    int64_t last = atomic_load(&g_human_ms);
    return last && ws_mac_now_ms() - last < within_ms ? 1 : 0;
}

int32_t ws_mac_watchdog_await_approval(int32_t timeout_ms) {
    if (!ws_mac_watchdog_is_listening() || atomic_load(&g_stopped)) return 0;
    int none = APPROVAL_NONE;
    if (!atomic_compare_exchange_strong(&g_approval, &none, APPROVAL_WAITING)) return 0; // already asking something else
    int64_t deadline = ws_mac_now_ms() + timeout_ms;
    while (atomic_load(&g_approval) == APPROVAL_WAITING && !atomic_load(&g_stopped) && ws_mac_now_ms() < deadline) ws_pause(15);
    // Silence is never consent, and neither is an approval followed by a stop.
    return atomic_exchange(&g_approval, APPROVAL_NONE) == APPROVAL_YES && !atomic_load(&g_stopped) ? 1 : 0;
}

// MARK: - Overlay

/// Lay a caption out over as many lines as it needs. It may be the question behind an approval, so
/// it shrinks before anything is cut, and a cut says how much is missing.
static NSAttributedString *ws_caption_layout(NSString *caption, NSSize screen, NSRect *box) {
    static const CGFloat BOTTOM = 64;
    NSSize room = NSMakeSize(screen.width * 0.8 - 20, screen.height - 2 * BOTTOM - 10);
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByWordWrapping;
    NSString *text = caption;
    NSUInteger keep = caption.length;
    NSAttributedString *string;
    NSRect used;
    for (CGFloat size = 14;;) {
        string = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName : [NSFont systemFontOfSize:size weight:NSFontWeightMedium], NSForegroundColorAttributeName : NSColor.whiteColor, NSParagraphStyleAttributeName : style }];
        used = [string boundingRectWithSize:NSMakeSize(room.width, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin];
        if (used.size.height <= room.height || keep == 0) break;
        if (size > 9) { size -= 1; continue; }
        keep = MIN(keep - 1, (NSUInteger)(keep * room.height / used.size.height));
        if (keep) keep = [caption rangeOfComposedCharacterSequenceAtIndex:keep].location;
        text = [[caption substringToIndex:keep] stringByAppendingFormat:@"… [%lu more characters not shown]", (unsigned long)(caption.length - keep)];
    }
    CGFloat width = ceil(used.size.width) + 20;
    *box = NSMakeRect((screen.width - width) / 2, BOTTOM, width, ceil(used.size.height) + 10);
    return string;
}

@interface WSCanvas : NSView
@property NSPoint ring;
@property NSRect spotlight;
@property BOOL hasRing;
@property int64_t ringId;
@property NSString *ringLabel, *caption;
@end

@implementation WSCanvas
- (void)drawRect:(NSRect)dirty {
    NSColor *accent = [NSColor colorWithCalibratedRed:0.13 green:0.72 blue:0.86 alpha:1];
    if (self.hasRing) {
        NSBezierPath *path = !NSIsEmptyRect(self.spotlight) ? [NSBezierPath bezierPathWithRect:self.spotlight] : [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(self.ring.x - 18, self.ring.y - 18, 36, 36)];
        path.lineWidth = 3;
        [accent setStroke];
        [path stroke];
        [[accent colorWithAlphaComponent:0.18] setFill];
        [path fill];
        if (self.ringLabel.length) [self pill:ws_clip(self.ringLabel, 40) size:12 left:self.ring.x + 26 y:self.ring.y - 10];
    }
    if (self.caption.length) {
        NSRect box;
        NSAttributedString *text = ws_caption_layout(self.caption, self.bounds.size, &box);
        [[NSColor colorWithCalibratedWhite:0.08 alpha:0.88] setFill];
        CGFloat radius = MIN(box.size.height / 2, 16);
        [[NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius] fill];
        [text drawWithRect:NSInsetRect(box, 10, 5) options:NSStringDrawingUsesLineFragmentOrigin];
    }
}

/// A rounded one-line label.
- (void)pill:(NSString *)text size:(CGFloat)size left:(CGFloat)left y:(CGFloat)y {
    NSAttributedString *string = [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName : [NSFont systemFontOfSize:size weight:NSFontWeightMedium], NSForegroundColorAttributeName : NSColor.whiteColor }];
    NSSize measured = string.size;
    left = MAX(0, MIN(left, self.bounds.size.width - measured.width - 20));
    y = MAX(0, MIN(y, self.bounds.size.height - measured.height - 10));
    NSRect rect = NSMakeRect(left, y, measured.width + 20, measured.height + 10);
    [[NSColor colorWithCalibratedWhite:0.08 alpha:0.88] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:rect.size.height / 2 yRadius:rect.size.height / 2] fill];
    [string drawAtPoint:NSMakePoint(rect.origin.x + 10, rect.origin.y + 5)];
}
@end

/// Leave a panel that appeared after the stream started out of the stream too.
static void ws_screen_refresh_filter(void) {
    WSScreen *screen = ws_screen();
    if (!screen) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SCShareableContent *content = ws_shareable(3);
        SCDisplay *display = ws_pick_display(content, screen.display);
        if (display) [screen.stream updateContentFilter:ws_display_filter(content, display) completionHandler:^(__unused NSError *error) {}];
    });
}

static void ws_redraw(void) {
    g_panel.contentView.needsDisplay = YES;
    [g_panel displayIfNeeded];
    [CATransaction flush];
}

void ws_mac_overlay_show(void) {
    ws_on_main(^{
        @autoreleasepool {
            NSScreen *screen = NSScreen.screens.firstObject; // the one input coordinates start from
            if (g_panel || !screen) return;
            [NSApplication sharedApplication];
            // A command-line tool may not show windows until it says it is an app without a Dock icon.
            if (NSApp.activationPolicy == NSApplicationActivationPolicyProhibited) [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            NSPanel *panel = [[NSPanel alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                          backing:NSBackingStoreBuffered defer:NO];
            panel.releasedWhenClosed = NO;
            panel.opaque = NO;
            panel.backgroundColor = NSColor.clearColor;
            panel.hasShadow = NO;
            panel.hidesOnDeactivate = NO;
            panel.level = NSScreenSaverWindowLevel;
            panel.ignoresMouseEvents = YES;
            panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary
                | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
            panel.contentView = [[WSCanvas alloc] initWithFrame:NSMakeRect(0, 0, screen.frame.size.width, screen.frame.size.height)];
            [panel orderFrontRegardless];
            g_panel = panel;
            atomic_store(&g_overlay_window, (int)panel.windowNumber);
            ws_redraw();
            ws_screen_refresh_filter();
        }
    });
}

void ws_mac_overlay_ping(double x, double y, const char *label) {
    ws_mac_overlay_spotlight(x, y, 0, 0, label, 700);
}

void ws_mac_overlay_spotlight(double x, double y, double w, double h, const char *label, int32_t duration_ms) {
    if (!ws_point_ok(x, y)) return;
    NSString *text = ws_string(label) ?: @"";
    ws_on_main(^{
        if (!g_panel) return;
        WSCanvas *canvas = (WSCanvas *)g_panel.contentView;
        NSPoint global = NSMakePoint(x, NSMaxY(NSScreen.screens.firstObject.frame) - y);
        for (NSScreen *screen in NSScreen.screens) {
            if (NSPointInRect(global, screen.frame)) {
                if (!NSEqualRects(g_panel.frame, screen.frame)) [g_panel setFrame:screen.frame display:NO];
                break;
            }
        }
        canvas.ring = [g_panel convertPointFromScreen:global];
        canvas.spotlight = w > 0 && h > 0 ? NSMakeRect(canvas.ring.x, canvas.ring.y - h, w, h) : NSZeroRect;
        canvas.ringLabel = text;
        canvas.hasRing = YES;
        int64_t mine = ++canvas.ringId;
        ws_redraw();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)MAX(duration_ms, 0) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (canvas.ringId != mine) return;
            canvas.hasRing = NO;
            ws_redraw();
        });
    });
}

void ws_mac_overlay_caption(const char *text) {
    NSString *caption = ws_string(text) ?: @"";
    ws_on_main(^{
        if (!g_panel) return;
        ((WSCanvas *)g_panel.contentView).caption = caption;
        ws_redraw();
    });
}

void ws_mac_overlay_hide(void) {
    ws_on_main(^{
        [g_panel orderOut:nil];
        [g_panel close];
        g_panel = nil;
        atomic_store(&g_overlay_window, 0);
        [CATransaction flush];
    });
}

// MARK: - Microphone

enum { WS_RATE = 16000, WS_RING = WS_RATE * 30 };

/// The last 30 seconds of samples. When nobody reads, the oldest go first.
typedef struct {
    float *data;
    size_t start, count;
} WSRing;

static void ws_ring_push(WSRing *ring, const float *samples, size_t n) {
    for (size_t i = 0; i < n; i++) {
        ring->data[(ring->start + ring->count) % WS_RING] = samples[i];
        if (ring->count < WS_RING) ring->count++; else ring->start = (ring->start + 1) % WS_RING;
    }
}

static size_t ws_ring_pop(WSRing *ring, float *out, size_t max) {
    size_t n = MIN(max, ring->count);
    for (size_t i = 0; i < n; i++) out[i] = ring->data[(ring->start + i) % WS_RING];
    ring->start = (ring->start + n) % WS_RING;
    ring->count -= n;
    return n;
}

@interface WSMic : NSObject
@property AVAudioEngine *engine;
@property id observer;
@end
@implementation WSMic
@end

static WSMic *g_mic;   // guarded by the WSMic class lock, as is the ring
static WSRing g_ring;

int32_t ws_mac_mic_permission(void) {
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
        case AVAuthorizationStatusAuthorized: return 3;
        case AVAuthorizationStatusDenied: return 2;
        case AVAuthorizationStatusRestricted: return 1;
        default: return 0;
    }
}

static void ws_mic_append(AVAudioPCMBuffer *buffer, AVAudioConverter *converter) {
    AVAudioFrameCount capacity = (AVAudioFrameCount)(buffer.frameLength * (WS_RATE / buffer.format.sampleRate)) + 64;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:converter.outputFormat frameCapacity:capacity];
    if (!out) return;
    __block BOOL fed = NO;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:out error:NULL withInputFromBlock:^AVAudioBuffer *(__unused AVAudioPacketCount count, AVAudioConverterInputStatus *input) {
        *input = fed ? AVAudioConverterInputStatus_NoDataNow : AVAudioConverterInputStatus_HaveData;
        if (fed) return nil;
        fed = YES;
        return buffer;
    }];
    if (status == AVAudioConverterOutputStatus_Error || !out.floatChannelData) return;
    @synchronized(WSMic.class) { if (g_ring.data) ws_ring_push(&g_ring, out.floatChannelData[0], out.frameLength); }
}

static void ws_mic_teardown(WSMic *mic) {
    if (!mic) return;
    [NSNotificationCenter.defaultCenter removeObserver:mic.observer];
    @try {
        [mic.engine.inputNode removeTapOnBus:0];
        [mic.engine stop];
    } @catch (NSException *problem) {}
}

int32_t ws_mac_mic_start(void) {
    @autoreleasepool {
        @synchronized(WSMic.class) { if (g_mic) return WS_OK; }
        if (ws_mac_mic_permission() == 0) {
            NSNumber *granted = ws_bounded(60, ^(void (^done)(id)) {
                [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) { done(@(ok)); }];
            });
            if (!granted) return WS_ERR_TIMEOUT;
        }
        if (ws_mac_mic_permission() != 3) return WS_ERR_PERMISSION;
        WSMic *mic = [WSMic new];
        mic.engine = [AVAudioEngine new];
        // Audio devices that vanish mid-setup are reported as Objective-C exceptions.
        @try {
            AVAudioInputNode *input = mic.engine.inputNode;
            AVAudioFormat *format = [input outputFormatForBus:0];
            if (format.sampleRate <= 0 || format.channelCount == 0) return WS_ERR_NOT_FOUND;
            AVAudioFormat *target = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:WS_RATE channels:1 interleaved:NO];
            AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:format toFormat:target];
            if (!converter) return WS_ERR_FAILED;
            [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, __unused AVAudioTime *when) { ws_mic_append(buffer, converter); }];
            [mic.engine prepare];
            @synchronized(WSMic.class) {
                if (!g_ring.data) g_ring.data = calloc(WS_RING, sizeof(float));
                if (!g_ring.data) return WS_ERR_FAILED;
                g_ring.start = g_ring.count = 0;
            }
            if (![mic.engine startAndReturnError:NULL]) { ws_mic_teardown(mic); return WS_ERR_FAILED; }
        } @catch (NSException *problem) {
            ws_mic_teardown(mic);
            return WS_ERR_FAILED;
        }
        // Plugging in headphones stops the engine. Say so, and let the caller start again.
        __weak WSMic *weak = mic;
        mic.observer = [NSNotificationCenter.defaultCenter addObserverForName:AVAudioEngineConfigurationChangeNotification object:mic.engine queue:nil usingBlock:^(__unused NSNotification *note) {
            WSMic *gone = weak;
            @synchronized(WSMic.class) { if (!gone || g_mic != gone) return; g_mic = nil; }
            // Not from inside the engine's own notification, which can deadlock.
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ ws_mic_teardown(gone); });
        }];
        WSMic *extra = nil;
        @synchronized(WSMic.class) { if (g_mic) extra = mic; else g_mic = mic; }
        ws_mic_teardown(extra);
        return WS_OK;
    }
}

int32_t ws_mac_mic_read(float *out, int32_t max_samples) {
    if (!out || max_samples <= 0) return WS_ERR_ARG;
    @synchronized(WSMic.class) {
        size_t n = g_ring.data ? ws_ring_pop(&g_ring, out, (size_t)max_samples) : 0;
        return n || g_mic ? (int32_t)n : WS_ERR_NOT_RUNNING;
    }
}

int32_t ws_mac_mic_available(void) { @synchronized(WSMic.class) { return (int32_t)g_ring.count; } }

void ws_mac_mic_stop(void) {
    @autoreleasepool {
        WSMic *mic;
        @synchronized(WSMic.class) { mic = g_mic; g_mic = nil; }
        ws_mic_teardown(mic);
    }
}

// MARK: - Self checks

static id ws_test_value(AXValueType type, const void *value) { return CFBridgingRelease(AXValueCreate(type, value)); }

static NSArray *ws_test_fields(NSDictionary *set, CGRect frame) {
    NSMutableArray *fields = [NSMutableArray new];
    for (NSString *name in ws_attributes()) [fields addObject:set[name] ?: NSNull.null];
    fields[F_POSITION] = ws_test_value(kAXValueTypeCGPoint, &frame.origin);
    fields[F_SIZE] = ws_test_value(kAXValueTypeCGSize, &frame.size);
    return fields;
}

int32_t ws_mac_ax_fixture(char *out_json, int32_t cap) {
    @autoreleasepool {
        WSSnapshot *snap = [WSSnapshot new];
        snap.app = @"Fixture \"App\"";
        snap.window = @"Sign in\\\n\t\x01";
        snap.url = @"https://example.com/login";
        snap.pid = 4242;
        snap.windowFrame = CGRectMake(100, 50, 400, 300);
        snap.hasWindow = YES;
        snap.modal = ws_is_modal(@"AXSheet", @"");
        unichar half = 0xD83D;
        NSArray *items = @[
            @[ @{ @"AXRole" : @"AXButton", @"AXSubrole" : @"AXCloseButton" }, @[ @110, @60, @14, @14 ] ],
            @[ @{ @"AXRole" : @"AXStaticText", @"AXValue" : @"Email" }, @[ @120, @100, @60, @20 ] ],
            @[ @{ @"AXRole" : @"AXTextField", @"AXValue" : @"zoë@example.com 🛩", @"AXFocused" : @YES }, @[ @200, @100, @200, @22 ] ],
            @[ @{ @"AXRole" : @"AXTextField", @"AXSubrole" : @"AXSecureTextField", @"AXTitle" : @"Password", @"AXValue" : @"hunter2" }, @[ @200, @140, @200, @22 ] ],
            @[ @{ @"AXRole" : @"AXCheckBox", @"AXTitle" : @"Remember me", @"AXValue" : @1 }, @[ @200, @180, @120, @18 ] ],
            @[ @{ @"AXRole" : @"AXButton", @"AXTitle" : [@"Half " stringByAppendingString:[NSString stringWithCharacters:&half length:1]], @"AXEnabled" : @NO }, @[ @200, @220, @80, @24 ] ],
            @[ @{ @"AXRole" : @"AXButton", @"AXTitle" : @"Outside the window" }, @[ @2000, @2000, @80, @24 ] ],
            @[ @{ @"AXRole" : @"AXGroup", @"AXTitle" : @"Container" }, @[ @120, @100, @300, @200 ] ],
        ];
        CGRect window = snap.windowFrame;
        for (NSArray *item in items) {
            NSArray *n = item[1];
            NSArray *fields = ws_test_fields(item[0], CGRectMake([n[0] doubleValue], [n[1] doubleValue], [n[2] doubleValue], [n[3] doubleValue]));
            if (ws_field_secure(fields)) [snap.secureFrames addObject:[NSValue valueWithRect:ws_field_frame(fields)]];
            WSRecord *r = ws_make_record(fields, 3, @"/Window/Sheet", &window, snap.records.lastObject);
            if (r) [snap.records addObject:r];
        }
        return ws_snapshot_write(snap, out_json, cap);
    }
}

/// Built and inspected, never posted.
static BOOL ws_test_key_from(int64_t pid, CGEventType type, CGKeyCode code, CGEventFlags flags, int64_t tag, int64_t now) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, true);
    if (!event) return NO;
    CGEventSetType(event, type);
    CGEventSetFlags(event, flags);
    CGEventSetIntegerValueField(event, kCGEventSourceUserData, tag);
    CGEventSetIntegerValueField(event, kCGEventSourceUnixProcessID, pid);
    BOOL swallowed = ws_watch(type, event, now);
    CFRelease(event);
    return swallowed;
}

/// A key on the real keyboard.
static BOOL ws_test_key(CGEventType type, CGKeyCode code, CGEventFlags flags, int64_t tag, int64_t now) {
    return ws_test_key_from(0, type, code, flags, tag, now);
}

static int32_t ws_selftest_watchdog(void) {
    // Tagged events are the agent's: they neither stop, answer, nor count as the person.
    atomic_store(&g_approval, APPROVAL_WAITING);
    for (int i = 0; i < 2; i++) if (ws_test_key(kCGEventKeyDown, 53, 0, WS_EVENT_TAG, 5000 + i)) return 10;
    if (ws_test_key(kCGEventKeyDown, 16, kCGEventFlagMaskAlternate, WS_EVENT_TAG, 5010)) return 11;
    if (atomic_load(&g_stopped) || atomic_load(&g_human_ms) || atomic_load(&g_approval) != APPROVAL_WAITING) return 12;
    // Option+Y approves and is swallowed. A plain Y is typing.
    if (ws_test_key(kCGEventKeyDown, 16, 0, 0, 5020) || atomic_load(&g_approval) != APPROVAL_WAITING) return 13;
    if (atomic_load(&g_human_ms) != 5020) return 14;
    if (!ws_test_key(kCGEventKeyDown, 16, kCGEventFlagMaskAlternate, 0, 5030) || atomic_load(&g_approval) != APPROVAL_YES) return 15;
    // The same key posted by another program is not an answer, though its Escape is.
    atomic_store(&g_approval, APPROVAL_WAITING);
    if (ws_test_key_from(4242, kCGEventKeyDown, 16, kCGEventFlagMaskAlternate, 0, 5040) || atomic_load(&g_approval) != APPROVAL_WAITING) return 22;
    if (!ws_test_key_from(4242, kCGEventKeyDown, 53, 0, 0, 5050) || atomic_load(&g_approval) != APPROVAL_NO) return 23;
    atomic_store(&g_escape_ms, 0);
    // One Escape declines; a second within 600 ms stops; a slow second does not.
    atomic_store(&g_approval, APPROVAL_WAITING);
    if (!ws_test_key(kCGEventKeyDown, 53, 0, 0, 6000) || atomic_load(&g_approval) != APPROVAL_NO || atomic_load(&g_stopped)) return 16;
    ws_test_key(kCGEventKeyDown, 53, 0, 0, 6700);
    if (atomic_load(&g_stopped)) return 17;
    ws_test_key(kCGEventKeyDown, 53, 0, 0, 7200);
    if (!atomic_load(&g_stopped)) return 18;
    // Right Option is push-to-talk; Left Option is not.
    ws_test_key(kCGEventFlagsChanged, 58, kCGEventFlagMaskAlternate | 0x20, 0, 7300);
    if (atomic_load(&g_ptt)) return 19;
    ws_test_key(kCGEventFlagsChanged, 61, kCGEventFlagMaskAlternate | 0x40, 0, 7310);
    if (!atomic_load(&g_ptt)) return 20;
    ws_test_key(kCGEventFlagsChanged, 61, 0, 0, 7320);
    return atomic_load(&g_ptt) ? 21 : 0;
}

static int32_t ws_selftest_owner(void) {
    NSDictionary *(^window)(int, int, double, CGRect) = ^(int number, int pid, double alpha, CGRect r) {
        return @{ (__bridge NSString *)kCGWindowNumber : @(number), (__bridge NSString *)kCGWindowOwnerPID : @(pid),
                  (__bridge NSString *)kCGWindowAlpha : @(alpha), (__bridge NSString *)kCGWindowBounds : CFBridgingRelease(CGRectCreateDictionaryRepresentation(r)) };
    };
    CGRect screen = CGRectMake(0, 0, 1000, 800);
    CGPoint point = CGPointMake(300, 300);
    NSArray *windows = @[ window(1, 77, 1, screen), window(2, 50, 1, screen), window(3, 60, 0, screen), window(4, 10, 1, CGRectMake(200, 200, 300, 300)), window(5, 11, 1, screen) ];
    if (ws_owner_in(windows, point, 50, YES, 1) != 10) return 30;                    // overlay, Dock, and invisible window skipped
    if (ws_owner_in(windows, point, 50, NO, 1) != 50) return 31;                     // over the Dock itself
    if (ws_owner_in(windows, point, 50, YES, 0) != 77) return 32;                    // our other windows do count
    if (ws_owner_in(windows, CGPointMake(5, 5), 50, YES, 1) != 11) return 33;
    if (ws_owner_in(windows, CGPointMake(-5, 5), 50, YES, 1) != 0) return 34;
    return 0;
}

static int32_t ws_selftest_text(void) {
    if (!ws_landed(@"It\u2019s", @"It's") || !ws_landed(@"•••", @"abc") || ws_landed(@"••", @"abc") || ws_landed(@"abd", @"abc")) return 40;
    if (!ws_landed(@"", @"") || !ws_landed(nil, @"") || ws_landed(nil, @"a") || ws_landed(@"left over", @"")) return 41;
    if (![ws_menu_combo(@"S", nil, 1) isEqual:@"cmd+shift+s"] || ![ws_menu_combo(@"", @51, 0) isEqual:@"cmd+delete"]) return 42;
    if (![[ws_combo_parts(@"Ctrl+Meta+Enter") componentsJoinedByString:@"+"] isEqual:@"cmd+ctrl+return"]) return 43;
    if (ws_combo_parts(@"cmd") || ws_combo_parts(@"a+b") || ws_combo_parts(@"cmd+nope") || ws_combo_parts(@"")) return 44;
    if (![ws_combo_parts(@"cmd++") isEqual:@[ @"cmd", @"=" ]]) return 45;
    if (![ws_menu_key(@[ @"File ", @" Save As…" ]) isEqual:ws_menu_key(@[ @"file", @"save as..." ])]) return 46;
    if ([ws_menu_title(@"Del...ete") isEqual:@"delete"] || [ws_menu_title(@"Del…ete") isEqual:@"delete"] || [ws_menu_title(@"…Delete") isEqual:@"delete"]) return 48;
    // A caption is shown whole over several lines, and a cut one says so.
    NSSize screen = NSMakeSize(1280, 800);
    NSRect one, many;
    NSString *question = [@"" stringByPaddingToLength:900 withString:@"delete the shared folder, " startingAtIndex:0];
    ws_caption_layout(@"ok", screen, &one);
    if (![ws_caption_layout(question, screen, &many).string isEqual:question] || many.size.height < 3 * one.size.height) return 55;
    if (many.origin.x < 0 || NSMaxX(many) > screen.width || NSMaxY(many) > screen.height) return 56;
    NSString *flood = [@"" stringByPaddingToLength:60000 withString:question startingAtIndex:0];
    if (![ws_caption_layout(flood, screen, &many).string hasSuffix:@"more characters not shown]"] || NSMaxY(many) > screen.height) return 57;
    char small[4];
    if (ws_write(@"aéé", small, 4) != 3 || strcmp(small, "aé")) return 47;
    return 0;
}

static int32_t ws_selftest_ring(void) {
    WSRing ring = { calloc(WS_RING, sizeof(float)), 0, 0 };
    if (!ring.data) return 50;
    float out[4];
    for (int i = 0; i < WS_RING + 2; i++) { float v = i; ws_ring_push(&ring, &v, 1); }
    int32_t failed = 0;
    if (ring.count != WS_RING || ws_ring_pop(&ring, out, 4) != 4 || out[0] != 2 || out[3] != 5) failed = 51; // the oldest two are gone
    else if (ring.count != WS_RING - 4) failed = 52;
    free(ring.data);
    return failed;
}

static int32_t ws_selftest_busy_screen(void) {
    WSScreen *screen = [WSScreen new];
    NSMutableData *samples = [NSMutableData dataWithLength:256 * sizeof(uint32_t)];
    for (int i = 0; i < 3; i++) {
        memset(samples.mutableBytes, i, 16 * sizeof(uint32_t));
        [screen compareSamples:[samples mutableCopy] focus:CGRectZero time:1.0 + i * 0.04];
    }
    int32_t mark = [screen mark];
    memset(samples.mutableBytes, 3, 16 * sizeof(uint32_t));
    [screen compareSamples:[samples mutableCopy] focus:CGRectZero time:1.12];
    if (screen.changes != mark) return __LINE__;
    memset(samples.mutableBytes, 4, 32 * sizeof(uint32_t));
    [screen compareSamples:samples focus:CGRectZero time:1.16];
    return screen.changes == mark + 1 ? 0 : __LINE__;
}

int32_t ws_mac_selftest(void) {
    @autoreleasepool {
        if (ws_mac_watchdog_is_listening()) return WS_ERR_FAILED; // would mix with real events
        int stopped = atomic_load(&g_stopped);
        long long human = atomic_exchange(&g_human_ms, 0);
        atomic_store(&g_escape_ms, 0);
        atomic_store(&g_stopped, 0);
        int32_t failed = ws_selftest_watchdog();
        atomic_store(&g_approval, APPROVAL_NONE);
        atomic_store(&g_ptt, 0);
        atomic_store(&g_escape_ms, 0);
        atomic_store(&g_human_ms, human);
        atomic_store(&g_stopped, stopped);
        if (!failed) failed = ws_selftest_owner();
        if (!failed) failed = ws_selftest_text();
        if (!failed) failed = ws_selftest_ring();
        if (!failed) failed = ws_selftest_busy_screen();
        return failed;
    }
}

int32_t ws_mac_window_capture_rgba(int32_t pid, double *x, double *y, double *w, double *h, int32_t max_long_edge,
                                   uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    return ws_capture_window(pid, 0, x, y, w, h, max_long_edge, out, cap, out_w, out_h);
}

int32_t ws_mac_window_capture_id_rgba(int32_t window_id, double *x, double *y, double *w, double *h, int32_t max_long_edge,
                                   uint8_t *out, int32_t cap, int32_t *out_w, int32_t *out_h) {
    return ws_capture_window(0, window_id, x, y, w, h, max_long_edge, out, cap, out_w, out_h);
}

int32_t ws_mac_list_windows(char *out_json, int32_t cap) {
    @autoreleasepool {
        if (!out_json || cap <= 0) return WS_ERR_ARG;
        NSArray *rows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly |
            kCGWindowListExcludeDesktopElements, kCGNullWindowID));
        CGDirectDisplayID ids[64];
        uint32_t count = 0;
        CGGetActiveDisplayList(64, ids, &count);
        pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
        NSMutableArray *windows = [NSMutableArray array];
        for (NSDictionary *row in rows) {
            if ([row[(id)kCGWindowLayer] intValue] != 0) continue;
            CGRect frame;
            if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)row[(id)kCGWindowBounds], &frame) ||
                CGRectIsEmpty(frame)) continue;
            pid_t pid = [row[(id)kCGWindowOwnerPID] intValue];
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            uint32_t display = 0;
            double area = 0;
            for (uint32_t i = 0; i < count; ++i) {
                CGRect part = CGRectIntersection(frame, CGDisplayBounds(ids[i]));
                double overlap = part.size.width * part.size.height;
                if (overlap > area) { area = overlap; display = i; }
            }
            [windows addObject:@{@"app":app.localizedName ?: row[(id)kCGWindowOwnerName] ?: @"",
                @"bundle_id":app.bundleIdentifier ?: @"", @"pid":@(pid), @"window_id":row[(id)kCGWindowNumber],
                @"title":row[(id)kCGWindowName] ?: @"", @"display":@(display),
                @"x":@(frame.origin.x), @"y":@(frame.origin.y), @"w":@(frame.size.width), @"h":@(frame.size.height),
                @"frontmost":@(pid == front)}];
            if (pid == front) front = -1;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:windows options:0 error:nil];
        if (!data || data.length >= (NSUInteger)cap) return WS_ERR_BUFFER;
        memcpy(out_json, data.bytes, data.length);
        out_json[data.length] = 0;
        return (int32_t)data.length;
    }
}

int32_t ws_mac_clipboard_read(char *out, int32_t cap) {
    @autoreleasepool {
        return ws_write([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] ?: @"", out, cap);
    }
}

static AVSpeechSynthesizer *g_speech;
void ws_mac_tts_speak(const char *utf8) {
    @autoreleasepool {
        NSString *text = ws_string(utf8);
        if (!text.length) return;
        @synchronized(AVSpeechSynthesizer.class) {
            if (!g_speech) g_speech = [AVSpeechSynthesizer new];
            [g_speech speakUtterance:[AVSpeechUtterance speechUtteranceWithString:text]];
        }
    }
}
int32_t ws_mac_tts_is_speaking(void) {
    @synchronized(AVSpeechSynthesizer.class) { return g_speech.isSpeaking; }
}
void ws_mac_tts_stop(void) {
    @synchronized(AVSpeechSynthesizer.class) { [g_speech stopSpeakingAtBoundary:AVSpeechBoundaryImmediate]; }
}
