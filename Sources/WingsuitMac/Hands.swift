import AppKit
import ApplicationServices
import WingsuitCore

/// Mouse and keyboard, by posting the same low-level events real hardware
/// produces. Every event carries a tag so the safety tap can tell the
/// agent's input from the person's.
public final class Hands {
    /// "WING" in ASCII. Stamped on every synthetic event.
    public static let tag: Int64 = 0x57494E47
    private let source = CGEventSource(stateID: .combinedSessionState)

    /// When set, keyboard events are delivered straight to this process, so
    /// typing reaches an app that is not in front and never lands in
    /// whatever the person is using.
    public var keyboardPID: pid_t?

    public init() {}

    private func post(_ event: CGEvent?, keyboard: Bool = false) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        if keyboard, let pid = keyboardPID { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
    }

    public func move(to point: CGPoint) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    }

    public func click(at point: CGPoint, button: MouseButton = .left, count: Int = 1) {
        let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) =
            button == .left ? (.leftMouseDown, .leftMouseUp, .left) : (.rightMouseDown, .rightMouseUp, .right)
        move(to: point)
        for n in 1...max(count, 1) {
            for type in [down, up] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                post(event)
                // A press and release in the same instant is dropped by some toolkits.
                usleep(15_000)
            }
        }
    }

    /// Press, move in small steps, release. Pages that implement dragging
    /// themselves need the intermediate moves, not only the two ends.
    public func drag(from start: CGPoint, to end: CGPoint) {
        move(to: start)
        usleep(30_000)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left))
        usleep(60_000)
        let steps = 12
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let at = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: at, mouseButton: .left))
            usleep(15_000)
        }
        usleep(60_000)
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left))
    }

    public func scroll(at point: CGPoint?, direction: ScrollDirection, amount: Int) {
        if let point { move(to: point) }
        let (dy, dx): (Int32, Int32) = switch direction {
        case .up: (Int32(amount), 0)
        case .down: (-Int32(amount), 0)
        case .left: (0, Int32(amount))
        case .right: (0, -Int32(amount))
        }
        post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
    }

    /// Type text as Unicode, a chunk per event, so it works on any keyboard
    /// layout and is not limited to keys that exist. Newlines become Return.
    public func type(_ text: String) throws {
        for (index, piece) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { try key("return") }
            var units = Array(piece.utf16)
            while !units.isEmpty {
                let chunk = Array(units.prefix(20))
                units.removeFirst(chunk.count)
                for isDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                    event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(event, keyboard: true)
                }
            }
        }
    }

    public func key(_ combo: String) throws {
        var flags: CGEventFlags = []
        var keyName = ""
        for part in combo.lowercased().split(separator: "+").map(String.init) {
            switch part {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: keyName = part
            }
        }
        guard let code = Self.keyCodes[keyName] else { throw WingsuitError("unknown key \"\(keyName)\" in \(combo)") }
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = flags
            post(event, keyboard: true)
        }
    }

    /// ANSI virtual key codes.
    static let keyCodes: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
            "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
            "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
            "f9": 101, "f10": 109, "f11": 103, "f12": 111,
            "-": 27, "minus": 27, "=": 24, "plus": 24, "[": 33, "]": 30, "\\": 42, ";": 41, "'": 39,
            ",": 43, "comma": 43, ".": 47, "period": 47, "/": 44, "slash": 44, "`": 50,
        ]
        let letters: [(String, CGKeyCode)] = [
            ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8),
            ("v", 9), ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17),
            ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("9", 25), ("7", 26),
            ("8", 28), ("0", 29), ("o", 31), ("u", 32), ("i", 34), ("p", 35), ("l", 37), ("j", 38),
            ("k", 40), ("n", 45), ("m", 46),
        ]
        for (name, code) in letters { map[name] = code }
        return map
    }()

    // MARK: - Accessibility actions (no cursor involved)

    /// Press a control directly. The app receives "this button was pressed"
    /// rather than a mouse event, so there is no cursor travel and no chance
    /// of missing a target that moved.
    public func press(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Write a text field's value in one call instead of one event per
    /// character. Returns false if the field did not take it, so the caller
    /// can fall back to real typing.
    public func setValue(_ element: AXUIElement, _ text: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue,
              AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString) == .success
        else { return false }
        var readBack: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &readBack)
        return (readBack as? String) == text
    }

    /// Give a text field keyboard focus and select its contents, with no
    /// pointer movement. Returns false if the field would not take focus.
    public func focusAndSelectAll(_ element: AXUIElement, currentLength: Int) -> Bool {
        func isFocused() -> Bool {
            var focused: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &focused)
            return (focused as? Bool) == true
        }
        // Three ways to ask, because each toolkit honours a different one:
        // the element itself, the app's "focused element", and (when focus
        // is parked on a button) the window first and then the element.
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let app = AXUIElementCreateApplication(pid)
        var window: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &window)
        let asks: [() -> Void] = [
            { AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) },
            { AXUIElementSetAttributeValue(app, kAXFocusedUIElementAttribute as CFString, element) },
            {
                if let window { AXUIElementSetAttributeValue(window as! AXUIElement, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementSetAttributeValue(window as! AXUIElement, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
                AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            },
        ]
        var took = false
        // Browsers move focus asynchronously: ask, then look a few times.
        outer: for ask in asks + asks {
            ask()
            for _ in 0..<6 {
                if isFocused() { took = true; break outer }
                usleep(20_000)
            }
        }
        guard took else { return false }
        guard currentLength > 0 else { return true }
        var range = CFRange(location: 0, length: currentLength)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    /// Pick an option of a pop-up button by name. AppKit keeps the options
    /// as children of the button even while the menu is closed, so the
    /// option can be pressed directly. SwiftUI builds them only when the
    /// menu opens, so the fallback opens it, presses the option and lets the
    /// menu close itself.
    public func select(_ element: AXUIElement, option: String) async -> Bool {
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &value)
            return (value as? [AXUIElement]) ?? []
        }
        func title(_ e: AXUIElement) -> String {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &value)
            return (value as? String) ?? ""
        }
        let wanted = option.lowercased()
        func find() -> AXUIElement? {
            var queue = children(element)
            var depth = 0
            while !queue.isEmpty, depth < 3 {
                if let hit = queue.first(where: { title($0).lowercased() == wanted }) { return hit }
                queue = queue.flatMap(children)
                depth += 1
            }
            return nil
        }
        if let hit = find() { return press(hit) }
        // (Typing the option's name into a focused <select> was tried and
        // removed: Chrome reports the control as focused while the keys
        // still go to the field that had focus before, so the option's
        // name was typed into an email field.)
        // Opening a menu blocks the caller until the menu closes, so open it
        // from another thread and keep going.
        let opener = element
        DispatchQueue.global().async { _ = AXUIElementPerformAction(opener, kAXPressAction as CFString) }
        // Browsers show a <select>'s options in a separate list that is
        // not a child of the control, so look across the whole app too.
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let app = AXUIElementCreateApplication(pid)
        func role(_ e: AXUIElement) -> String {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &value)
            return (value as? String) ?? ""
        }
        func findInOpenMenus() -> AXUIElement? {
            var queue = children(app), visited = 0
            while !queue.isEmpty, visited < 600 {
                let next = queue.removeFirst()
                visited += 1
                let kind = role(next)
                if kind == "AXMenuItem" || kind == "AXMenuButton", title(next).lowercased() == wanted { return next }
                // Only menus and their containers are worth walking into.
                if ["AXMenu", "AXWindow", "AXGroup", "AXList", "AXUnknown", "AXScrollArea"].contains(kind) { queue.append(contentsOf: children(next)) }
            }
            return nil
        }
        for _ in 0..<25 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if let hit = find() ?? findInOpenMenus() {
                _ = press(hit)
                for _ in 0..<15 {
                    if (value(element) ?? "").lowercased() == wanted { return true }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                return (value(element) ?? "").lowercased() == wanted
            }
        }
        // Nothing matched: close the menu again rather than leave it hanging.
        if let menu = children(element).first { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
        return false
    }

    // MARK: - The menu bar as an API

    public struct MenuCommand {
        public var path: [String]
        public var element: AXUIElement
        public var key: String?
    }
    private var menus: [pid_t: [MenuCommand]] = [:]

    /// Every command in an app's menu bar, with its shortcut. A menu item can
    /// be pressed through accessibility without opening the menu and without
    /// the app being in front, so this is how shortcuts reach a background app.
    public func menuCommands(pid: pid_t, refresh: Bool = false) -> [MenuCommand] {
        if !refresh, let cached = menus[pid] { return cached }
        func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
        }
        var found: [MenuCommand] = []
        func walk(_ element: AXUIElement, _ path: [String], _ depth: Int) {
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                let role = attribute(child, kAXRoleAttribute) as? String ?? ""
                if role == "AXMenu" { walk(child, path, depth); continue }
                guard let title = attribute(child, kAXTitleAttribute) as? String, !title.isEmpty else { continue }
                // The Apple menu holds system commands (and long lists of recent items).
                if depth == 0, title == "Apple" { continue }
                let here = path + [title]
                let hasSubmenu = !((attribute(child, kAXChildrenAttribute) as? [AXUIElement]) ?? []).isEmpty
                if hasSubmenu {
                    if depth < 2 { walk(child, here, depth + 1) }
                    continue
                }
                var key: String?
                if let char = attribute(child, "AXMenuItemCmdChar") as? String, !char.isEmpty {
                    let modifiers = (attribute(child, "AXMenuItemCmdModifiers") as? Int) ?? 0
                    var parts: [String] = []
                    if modifiers & 8 == 0 { parts.append("cmd") }
                    if modifiers & 1 != 0 { parts.append("shift") }
                    if modifiers & 2 != 0 { parts.append("alt") }
                    if modifiers & 4 != 0 { parts.append("ctrl") }
                    key = (parts + [char.lowercased()]).joined(separator: "+")
                }
                found.append(MenuCommand(path: here, element: child, key: key))
            }
        }
        if let bar = attribute(AXUIElementCreateApplication(pid), kAXMenuBarAttribute) {
            walk(bar as! AXUIElement, [], 0)
        }
        menus[pid] = found
        return found
    }

    static func normalizeCombo(_ combo: String) -> String {
        let alias = ["command": "cmd", "meta": "cmd", "super": "cmd", "option": "alt", "opt": "alt", "control": "ctrl"]
        let parts = combo.lowercased().split(separator: "+").map { alias[String($0)] ?? String($0) }
        let order = ["cmd", "shift", "alt", "ctrl"]
        return (order.filter(parts.contains) + parts.filter { !order.contains($0) }).joined(separator: "+")
    }

    /// Run the menu command bound to a shortcut. False if no command has it.
    public func pressShortcut(_ combo: String, pid: pid_t) -> String? {
        let wanted = Self.normalizeCombo(combo)
        for refresh in [false, true] {
            if let hit = menuCommands(pid: pid, refresh: refresh).first(where: { $0.key == wanted }), press(hit.element) {
                return hit.path.joined(separator: " > ")
            }
        }
        return nil
    }

    public func pressMenu(_ path: String, pid: pid_t) -> Bool {
        func clean(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
        }
        let wanted = path.split(separator: ">").map { clean(String($0)) }
        for refresh in [false, true] {
            if let hit = menuCommands(pid: pid, refresh: refresh).first(where: { $0.path.map(clean) == wanted }) {
                return press(hit.element)
            }
        }
        return false
    }

    public func value(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        // A number field reports a number, not text.
        return (value as? String) ?? (value as? NSNumber).map { "\($0)" }
    }

    public func increment(_ element: AXUIElement, up: Bool) -> Bool {
        AXUIElementPerformAction(element, (up ? kAXIncrementAction : kAXDecrementAction) as CFString) == .success
    }

    public func focus(_ element: AXUIElement) {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
}
