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

    public init() {}

    /// Start the screen stream. Returns a warning instead of failing, since
    /// the agent can still work from the accessibility tree alone.
    public func start() async -> String? {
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
        let snapshot = try reader.snapshot()
        let elements = registry.assign(snapshot.elements)
        handles = Dictionary(zip(elements.map(\.id), snapshot.handles), uniquingKeysWith: { first, _ in first })
        lastFingerprint = Self.fingerprint(elements)
        let controls = elements.filter { $0.role != "text" && $0.role != "heading" && $0.role != "image" }.count
        let attach = image == .always || (image == .auto && controls < sparseThreshold)
        return Observation(app: snapshot.app, window: snapshot.window, elements: elements,
                           hasModal: snapshot.hasModal, image: attach ? screen.jpeg() : nil,
                           imageScale: screen.scale)
    }

    public func perform(_ action: Action, in observation: Observation) async throws -> String {
        changeMark = screen.changeCount()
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
            hands.click(at: center, button: button, count: count)
            return "clicked"
        case .click(.point(let x, let y), let button, let count):
            let target = CGPoint(x: x * observation.imageScale, y: y * observation.imageScale)
            await overlay?.ping(at: target, label: "")
            hands.click(at: target, button: button, count: count)
            return "clicked"
        case .fill(let id, let text):
            let (center, element, handle) = try point(of: id)
            await overlay?.ping(at: center, label: element.label)
            if hands.setValue(handle, text) { return "set" }
            // Some fields (many web inputs) ignore a direct write. Type instead.
            hands.click(at: center)
            try await Task.sleep(nanoseconds: 60_000_000)
            try hands.key("cmd+a")
            try hands.type(text)
            return "typed"
        case .type(let text):
            try hands.type(text)
            return "typed"
        case .key(let combo):
            try hands.key(combo)
            return "pressed"
        case .scroll(let target, let direction, let amount):
            var at: CGPoint?
            switch target {
            case .element(let id): at = try point(of: id).0
            case .point(let x, let y): at = CGPoint(x: x * observation.imageScale, y: y * observation.imageScale)
            case nil: at = nil
            }
            hands.scroll(at: at, direction: direction, amount: amount)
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
        case .look, .say, .ask, .done:
            return "ok"
        }
    }

    public func settle(timeout: Double) async -> SettleResult {
        if screen.isRunning {
            return await screen.settle(since: changeMark, timeout: timeout)
        }
        // No screen stream: watch the accessibility tree until two reads agree.
        let start = Date()
        let before = lastFingerprint
        var previous: Int?
        while Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard let snapshot = try? reader.snapshot() else { continue }
            let now = Self.fingerprint(registry.assign(snapshot.elements))
            if now == previous {
                return SettleResult(changed: now != before, waited: Date().timeIntervalSince(start))
            }
            previous = now
        }
        return SettleResult(changed: true, waited: timeout)
    }
}

/// What macOS has and has not allowed. Each permission maps to one sense.
public enum Permissions {
    public struct Status {
        public var accessibility: Bool
        public var screenRecording: Bool
        public var inputMonitoring: Bool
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
