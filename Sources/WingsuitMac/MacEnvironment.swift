import AppKit
import ApplicationServices
import WingsuitCore

/// The real body: eyes (accessibility tree + screen stream) and hands
/// (accessibility actions + synthetic input) for one Mac.
public final class MacEnvironment: Environment, @unchecked Sendable {
    public let reader = AXReader()
    public let hands = Hands()
    public let screen = ScreenWatcher()
    public var overlay: Overlay?
    private let registry = IdRegistry()
    private var handles: [Int: AXUIElement] = [:]
    private var changeMark = 0
    private var lastFingerprint = 0
    /// Under `.auto`, attach a screenshot when the tree has fewer controls
    /// than this. A canvas, a game or a badly labelled app looks like that.
    public var sparseThreshold = 5
    /// Work on this process rather than the frontmost app.
    public var target: pid_t? { didSet { reader.target = target; hands.keyboardPID = background ? target : nil } }
    /// Never take the keyboard or the pointer from the person: press and
    /// write through accessibility, and deliver keys straight to the target.
    public var background = false { didSet { hands.keyboardPID = background ? target : nil } }
    private var seen: Set<pid_t> = []
    private var currentPID: pid_t?

    public init() {}

    public convenience init(target: pid_t, background: Bool) {
        self.init()
        self.target = target
        self.background = background
        hands.keyboardPID = background ? target : nil
        reader.target = target
    }

    /// The process that owns the topmost ordinary window at a screen point.
    /// A synthetic click lands on whatever that is, so this is checked
    /// before every click at a position.
    /// Whether a point (top-left origin, as accessibility reports it) lies
    /// where app windows can be, clear of the Dock and the menu bar.
    static func inUsableArea(_ point: CGPoint) -> Bool {
        guard let height = NSScreen.screens.first?.frame.height else { return false }
        let flipped = CGPoint(x: point.x, y: height - point.y)
        return NSScreen.screens.contains { $0.visibleFrame.contains(flipped) }
    }

    /// Whether a field shows what was typed. A password field reports
    /// bullets, so there only the length can be compared.
    static func landed(_ shown: String?, _ typed: String) -> Bool {
        guard let shown else { return false }
        if shown == typed { return true }
        return !typed.isEmpty && shown.count == typed.count && shown.allSatisfy { $0 == "•" || $0 == "●" || $0 == "*" }
    }

    /// Who is in the way, in words the model and a log reader can use.
    static func ownerName(at point: CGPoint) -> String {
        guard let pid = owner(at: point) else { return "nothing (the point is off screen)" }
        return "a window of " + (NSRunningApplication(processIdentifier: pid)?.localizedName ?? "another app")
    }

    static func owner(at point: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        var dock: pid_t?
        for window in list {
            // Front to back, every layer: a floating panel, a banner or a
            // menu over the point takes the click just as a window would.
            // Only wingsuit's own overlay (which ignores clicks) is skipped.
            guard let owner = (window[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }), owner != me,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(point) else { continue }
            // The Dock owns a transparent window the size of the whole screen
            // (seen on macOS 15, where it sits above every app). It only
            // takes clicks where the Dock itself is drawn, which is outside
            // the area macOS leaves for app windows.
            if dock == nil { dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier ?? -1 }
            if owner == dock, inUsableArea(point) { continue }
            return owner
        }
        return nil
    }

    /// Posted key events go to whichever app is in front. Before any are
    /// sent, confirm that app is the one being worked on.
    private func keyboardReady() async throws {
        guard !background, let wanted = target ?? currentPID else { return }
        if Frontmost.pid() == wanted { return }
        if target != nil { await bringForward() }
        guard Frontmost.pid() == wanted else {
            throw WingsuitError("another app came to the front, so nothing was typed (the keys would have gone to it)")
        }
    }

    public func meaning(of action: Action) -> String? {
        guard case .key(let combo) = action, combo.contains("+"), let pid = target ?? currentPID else { return nil }
        let wanted = Hands.normalizeCombo(combo)
        return hands.menuCommands(pid: pid).first { $0.key == wanted }?.path.joined(separator: " > ")
    }

    /// Bring the target app's window to the front and confirm that it got
    /// there. Returns the app that was in front, so focus can be handed back.
    @discardableResult
    private func bringForward(covering point: CGPoint? = nil) async -> NSRunningApplication? {
        guard let target else { return nil }
        let front = Frontmost.app()
        func onTop() -> Bool {
            if let point { return Self.owner(at: point) == target }
            return Frontmost.pid() == target
        }
        // Even when the window is already visible, clicking it activates
        // its app, so the caller still needs to know who to hand focus back to.
        if onTop() { return front?.processIdentifier == target ? nil : front }
        let app = AXUIElementCreateApplication(target)
        // Asking an app to activate is refused by macOS when another app is
        // active; accessibility is allowed to. Raise the window as well.
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var window: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &window) == .success, let window {
            AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
        }
        NSRunningApplication(processIdentifier: target)?.activate(options: [.activateAllWindows])
        for _ in 0..<40 where !onTop() { try? await Task.sleep(nanoseconds: 25_000_000) }
        try? await Task.sleep(nanoseconds: 80_000_000)
        return front?.processIdentifier == target ? nil : front
    }

    private func handBack(_ app: NSRunningApplication?) async {
        guard let app, background else { return }
        try? await Task.sleep(nanoseconds: 60_000_000)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Start the screen stream. Returns a warning instead of failing, since
    /// the agent can still work from the accessibility tree alone.
    public func start() async -> String? {
        // A background target is watched through accessibility and
        // screenshotted per window; the display stream would show whatever
        // sits on top of it.
        if target != nil && background { return nil }
        do {
            try await screen.start()
            return nil
        } catch {
            return "screen stream unavailable (\(error)); running on the accessibility tree only"
        }
    }

    static func fingerprint(_ elements: [UIElement]) -> Int {
        var hasher = Hasher()
        for e in elements { hasher.combine(e.key); hasher.combine(e.value); hasher.combine(e.focused) }
        return hasher.finalize()
    }

    public func observe(image: ImagePolicy) async throws -> Observation {
        var snapshot = try reader.snapshot()
        // Electron and Chromium build their tree only after the first request.
        if !seen.contains(snapshot.pid) {
            seen.insert(snapshot.pid)
            var tries = 0
            while snapshot.elements.isEmpty, tries < 6 {
                try await Task.sleep(nanoseconds: 150_000_000)
                snapshot = try reader.snapshot()
                tries += 1
            }
        }
        screen.focus = snapshot.windowFrame
        currentPID = snapshot.pid
        let elements = registry.assign(snapshot.elements)
        handles = Dictionary(zip(elements.map(\.id), snapshot.handles), uniquingKeysWith: { first, _ in first })
        lastFingerprint = Self.fingerprint(elements)
        let controls = elements.filter { $0.role != "text" && $0.role != "heading" && $0.role != "image" }.count
        let attach = image == .always || (image == .auto && controls < sparseThreshold)
        var shot: (data: Data, origin: CGPoint)?
        var imageScale = screen.scale
        if attach {
            if screen.isRunning {
                shot = screen.capture()
            } else if let frame = snapshot.windowFrame {
                shot = await screen.windowShot(pid: snapshot.pid, frame: frame)
                imageScale = 1
            }
        }
        var observation = Observation(app: snapshot.app, window: snapshot.window, elements: elements,
                                      hasModal: snapshot.hasModal, image: shot?.data, imageScale: imageScale)
        // Coordinates are window-relative whether or not a picture was taken
        // this turn, so a point from an earlier screenshot still lands.
        let origin = shot?.origin ?? snapshot.windowFrame?.origin ?? .zero
        observation.imageOriginX = Double(origin.x)
        observation.imageOriginY = Double(origin.y)
        return observation
    }

    public func perform(_ action: Action, in observation: Observation) async throws -> String {
        changeMark = screen.changeCount()
        if ScreenWatcher.debug {
            FileHandle.standardError.write("\(Int(Date().timeIntervalSince1970 * 1000) % 100000) ACT \(action.line)\n".data(using: .utf8)!)
        }
        func point(of id: Int) throws -> (CGPoint, UIElement, AXUIElement) {
            guard let element = observation.element(id), let handle = handles[id] else {
                throw WingsuitError("element \(id) is not available")
            }
            return (CGPoint(x: element.frame.centerX, y: element.frame.centerY), element, handle)
        }
        switch action {
        case .click(.element(let id), let button, let count):
            let (center, element, handle) = try point(of: id)
            await overlay?.ping(at: center, label: element.label)
            // Fast route: tell the app the control was pressed. No cursor.
            if button == .left, count == 1, element.pressable, hands.press(handle) { return "pressed" }
            if button == .left, count == 1, element.label == "increase" || element.label == "decrease", hands.press(handle) { return "pressed" }
            let previous = await bringForward(covering: center)
            if let pid = self.target ?? currentPID, Self.owner(at: center) != pid {
                await handBack(previous)
                throw WingsuitError("\(Self.ownerName(at: center)) is on top of that element, so nothing was clicked")
            }
            hands.click(at: center, button: button, count: count)
            await handBack(previous)
            return "clicked"
        case .select(let id, let option):
            let (center, element, handle) = try point(of: id)
            await overlay?.ping(at: center, label: element.label)
            try await keyboardReady()
            if await hands.select(handle, option: option) { return "selected" }
            throw WingsuitError("\"\(option)\" is not an option of element \(id); click it to open it and pick from what appears")
        case .click(.point(let x, let y), let button, let count):
            let target = CGPoint(x: x * observation.imageScale + observation.imageOriginX,
                                 y: y * observation.imageScale + observation.imageOriginY)
            await overlay?.ping(at: target, label: "")
            // A click at a raw point is the one thing that cannot be done
            // behind the person's back: the window has to be in front and
            // the real pointer has to land on it. In background mode the
            // window comes forward for a moment and focus is handed back.
            let previous = await bringForward(covering: target)
            // A click at a screen position lands on whatever is there. If
            // the window did not come forward (another app is full screen,
            // or on another desktop), clicking would hit the wrong app.
            if let pid = self.target ?? currentPID, Self.owner(at: target) != pid {
                await handBack(previous)
                throw WingsuitError("\(Self.ownerName(at: target)) is on top at that point, so nothing was clicked; use an element number, a menu command or a key instead")
            }
            hands.click(at: target, button: button, count: count)
            await handBack(previous)
            return previous != nil && background ? "clicked (the window was brought forward briefly)" : "clicked"
        case .fill(let id, let text):
            let (center, element, handle) = try point(of: id)
            await overlay?.ping(at: center, label: element.label)
            // Writing the value attribute looks like it works and often does
            // not: SwiftUI, React and most web inputs keep their own copy of
            // the text and never hear about the write. Real key events are
            // the only route every toolkit honours, so: focus the field
            // through accessibility (no click), select what is there, type.
            try await keyboardReady()
            if hands.focusAndSelectAll(handle, currentLength: (element.value ?? "").utf16.count) {
                if text.isEmpty { try hands.key("delete") } else { try hands.type(text) }
                // Key events are delivered asynchronously. Wait for the field
                // to show the text rather than guessing how long that takes.
                for _ in 0..<40 {
                    if Self.landed(hands.value(handle), text) { return "typed" }
                    try await Task.sleep(nanoseconds: 15_000_000)
                }
                // A browser can report a field as focused while its page has
                // not actually taken the keyboard (seen in Chrome when the
                // fill is the first thing done on a page). When the app is
                // in front, a real click on the field settles it: click,
                // select what is there, type again.
                if !background, let pid = self.target ?? currentPID, Self.owner(at: center) == pid {
                    hands.click(at: center)
                    try await Task.sleep(nanoseconds: 120_000_000)
                    if !(hands.value(handle) ?? "").isEmpty { try hands.key("cmd+a") }
                    if text.isEmpty { try hands.key("delete") } else { try hands.type(text) }
                    for _ in 0..<40 {
                        if Self.landed(hands.value(handle), text) { return "typed" }
                        try await Task.sleep(nanoseconds: 15_000_000)
                    }
                }
                throw WingsuitError("typed, but the \(element.role) now shows \"\(hands.value(handle) ?? "")\" (it may not accept typed text)")
            }
            // No fallback to writing the value attribute: that is the write
            // that reports success and changes nothing. Behind the person's
            // back there is no honest alternative, so say what happened.
            if background {
                throw WingsuitError("the \(element.role) would not take keyboard focus (a dialog may be covering it)")
            }
            await bringForward(covering: center)
            if let pid = self.target, Self.owner(at: center) != pid {
                throw WingsuitError("could not bring the window to the front to type into the \(element.role)")
            }
            hands.click(at: center)
            try await Task.sleep(nanoseconds: 60_000_000)
            try hands.key("cmd+a")
            try hands.type(text)
            return "clicked and typed"
        case .type(let text):
            try await keyboardReady()
            try hands.type(text)
            return "typed"
        case .key(let combo):
            // A shortcut is a menu command with a key attached. Pressing the
            // command itself works when the app is not in front, where
            // posted key events are ignored.
            if background, combo.contains("+"), let pid = currentPID, let command = hands.pressShortcut(combo, pid: pid) {
                return "ran \(command)"
            }
            try await keyboardReady()
            try hands.key(combo)
            return "pressed"
        case .menu(let path):
            guard let pid = currentPID else { throw WingsuitError("no app to send the menu command to") }
            guard hands.pressMenu(path, pid: pid) else {
                throw WingsuitError("no menu command \"\(path)\"; write the path as it appears in the menu bar, e.g. \"File > New Folder\"")
            }
            return "chosen"
        case .drag(let from, let to):
            func resolve(_ target: Target) throws -> CGPoint {
                switch target {
                case .element(let id): return try point(of: id).0
                case .point(let x, let y):
                    return CGPoint(x: x * observation.imageScale + observation.imageOriginX,
                                   y: y * observation.imageScale + observation.imageOriginY)
                }
            }
            let start = try resolve(from), end = try resolve(to)
            await overlay?.ping(at: start, label: "")
            // A drag is the real pointer held down across the screen: the
            // window has to be in front and own both ends.
            let previous = await bringForward(covering: start)
            for spot in [start, end] {
                if let pid = self.target ?? currentPID, Self.owner(at: spot) != pid {
                    await handBack(previous)
                    throw WingsuitError("\(Self.ownerName(at: spot)) is on top at one end of the drag, so nothing was dragged")
                }
            }
            hands.drag(from: start, to: end)
            await handBack(previous)
            return "dragged"
        case .scroll(let target, let direction, let amount):
            var at: CGPoint?
            switch target {
            case .element(let id): at = try point(of: id).0
            case .point(let x, let y):
                at = CGPoint(x: x * observation.imageScale + observation.imageOriginX,
                             y: y * observation.imageScale + observation.imageOriginY)
            case nil: at = nil
            }
            // Scrolling moves the real pointer and scrolls whatever is
            // under it, so it gets the same check as a click.
            guard let at else {
                if background { throw WingsuitError("name an element to scroll; scrolling \"wherever the pointer is\" would scroll the app you are using") }
                try await keyboardReady()
                hands.scroll(at: nil, direction: direction, amount: amount)
                return "scrolled"
            }
            let previous = await bringForward(covering: at)
            if let pid = self.target ?? currentPID, Self.owner(at: at) != pid {
                await handBack(previous)
                throw WingsuitError("another window is on top at that point, so nothing was scrolled")
            }
            hands.scroll(at: at, direction: direction, amount: amount)
            await handBack(previous)
            return "scrolled"
        case .open(let name):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", name]
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw WingsuitError("no app named \"\(name)\"") }
            return "opened"
        case .url(let string):
            guard let url = URL(string: string), NSWorkspace.shared.open(url) else {
                throw WingsuitError("could not open \(string)")
            }
            return "opened"
        case .wait(let seconds):
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return "waited"
        case .look, .say, .ask, .done, .expect:
            return "ok"
        }
    }

    public func settle(timeout: Double, quick: Bool) async -> SettleResult {
        if screen.isRunning {
            return quick
                ? await screen.settle(since: changeMark, quiet: 0.05, minimum: 0.03, timeout: min(timeout, 0.6))
                : await screen.settle(since: changeMark, timeout: timeout)
        }
        // No screen stream: watch the accessibility tree. A read queues
        // behind whatever the app is doing, so the first read already
        // reflects an action the app handled synchronously.
        let start = Date()
        let before = lastFingerprint
        func read() -> Int? {
            guard let snapshot = try? reader.snapshot() else { return nil }
            return Self.fingerprint(registry.assign(snapshot.elements))
        }
        var current = read() ?? before
        if quick {
            // Between two actions of a batch: one read if nothing moved, and
            // if something did, wait only until two reads agree.
            guard current != before else { return SettleResult(changed: false, waited: Date().timeIntervalSince(start)) }
            while Date().timeIntervalSince(start) < min(timeout, 0.6) {
                try? await Task.sleep(nanoseconds: 25_000_000)
                let next = read() ?? current
                if next == current { break }
                current = next
            }
            return SettleResult(changed: true, waited: Date().timeIntervalSince(start))
        }
        // Before the model looks: give a slow reaction (a page load, a sheet
        // sliding in) a moment to begin, then wait for it to finish.
        var stableSince = Date()
        while Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 30_000_000)
            let next = read() ?? current
            if next != current { current = next; stableSince = Date() }
            let quietFor = Date().timeIntervalSince(stableSince)
            let waitedForAStart = Date().timeIntervalSince(start) >= 0.2
            if quietFor >= 0.09, current != before || waitedForAStart { break }
        }
        return SettleResult(changed: current != before, waited: Date().timeIntervalSince(start))
    }
}

/// What macOS has and has not allowed. Each permission maps to one sense.
public enum Permissions {
    public struct Status {
        public var accessibility: Bool
        public var screenRecording: Bool
        public var inputMonitoring: Bool
    }

    /// A locked screen shows no app windows, so nothing can be read or
    /// operated until the person unlocks it. wingsuit never unlocks a Mac
    /// or keeps one from locking.
    public static var screenLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    public static func check() -> Status {
        Status(accessibility: AXIsProcessTrusted(),
               screenRecording: CGPreflightScreenCaptureAccess(),
               inputMonitoring: CGPreflightListenEventAccess())
    }

    /// Ask macOS to show its permission prompts.
    public static func request() {
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        _ = CGRequestScreenCaptureAccess()
        _ = CGRequestListenEventAccess()
    }
}
