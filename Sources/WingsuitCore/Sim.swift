import Foundation

// A pretend desktop and a pretend model. They exist so the loop can be
// tested and demonstrated with no permissions, no API key and no network.
// Timings here are inputs you choose, not measurements of anything real.

/// A tiny fake mail app: an inbox, a compose window, a "sent" screen.
public final class SimDesktop: Environment, @unchecked Sendable {
    public struct Latency: Sendable {
        /// Reading the accessibility tree.
        public var tree = 0.025
        /// Capturing and encoding a screenshot.
        public var screenshot = 0.060
        /// Posting the click or keystrokes.
        public var act = 0.010
        /// How long the app takes to finish reacting.
        public var uiResponse = 0.120
        /// A classic harness sleeps a fixed time after every action instead
        /// of watching the screen. nil means "watch the screen".
        public var fixedSleep: Double? = nil
        public init() {}
    }

    public enum Screen: Sendable { case inbox, compose, sent }

    public var latency: Latency
    public private(set) var screen: Screen = .inbox
    public private(set) var fields: [String: String] = ["To": "", "Subject": "", "Message body": ""]
    public private(set) var log: [String] = []
    private let registry = IdRegistry()
    private var busyUntil = Date.distantPast

    public init(latency: Latency = Latency()) { self.latency = latency }

    private func nap(_ seconds: Double) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    public func observe(image: ImagePolicy) async throws -> Observation {
        let withImage = image == .always
        await nap(latency.tree + (withImage ? latency.screenshot : 0))
        var elements: [UIElement] = []
        func add(_ role: String, _ label: String, value: String? = nil, pressable: Bool = false) {
            elements.append(UIElement(key: "\(role)|\(label)", role: role, label: label, value: value,
                                      frame: Rect(x: 100, y: Double(80 + elements.count * 40), w: 200, h: 28),
                                      depth: 1, pressable: pressable))
        }
        switch screen {
        case .inbox:
            add("button", "New Message", pressable: true)
            add("button", "Get Mail", pressable: true)
            add("text", "Inbox, 3 unread")
            add("link", "Quarterly numbers, from Dana")
            add("link", "Lunch Friday?, from Sam")
        case .compose:
            add("textfield", "To", value: fields["To"])
            add("textfield", "Subject", value: fields["Subject"])
            add("textarea", "Message body", value: fields["Message body"])
            add("button", "Send", pressable: true)
            add("button", "Discard", pressable: true)
        case .sent:
            add("text", "Message sent")
            add("button", "New Message", pressable: true)
        }
        return Observation(app: "Mail", window: screen == .compose ? "New Message" : "Inbox",
                           elements: registry.assign(elements),
                           image: withImage ? Data([0xFF, 0xD8, 0xFF, 0xD9]) : nil)
    }

    public func perform(_ action: Action, in observation: Observation) async throws -> String {
        await nap(latency.act)
        log.append(action.line)
        switch action {
        case .click(.element(let id), _, _):
            guard let element = observation.element(id) else { throw WingsuitError("no element \(id)") }
            switch element.label {
            case "New Message": screen = .compose
            case "Send":
                guard !(fields["To"] ?? "").isEmpty else { throw WingsuitError("cannot send without a recipient") }
                screen = .sent
            case "Discard":
                screen = .inbox
                fields = fields.mapValues { _ in "" }
            default: break
            }
        case .fill(let id, let text):
            guard let element = observation.element(id), fields[element.label] != nil else {
                throw WingsuitError("element \(id) is not a text field")
            }
            fields[element.label] = text
        default:
            break
        }
        busyUntil = Date().addingTimeInterval(latency.uiResponse)
        return "ok"
    }

    public func settle(timeout: Double, quick: Bool) async -> SettleResult {
        let start = Date()
        if let fixed = latency.fixedSleep {
            await nap(fixed)
            return SettleResult(changed: true, waited: fixed)
        }
        let remaining = min(max(busyUntil.timeIntervalSinceNow, 0), timeout)
        await nap(remaining)
        return SettleResult(changed: true, waited: Date().timeIntervalSince(start))
    }
}

/// A model that already knows the answer and only costs time. It lets the
/// demo isolate what the loop's structure is worth, with the model's
/// intelligence held constant.
public struct OraclePlanner: Planner {
    public var name: String { "oracle" }
    /// Seconds before the first token.
    public var timeToFirstToken: Double
    public var tokensPerSecond: Double
    /// Lines the model is willing to write per reply.
    public var batch: Int
    public var imageTokens: Int
    /// Groups of lines. A group boundary is a point where the model must see
    /// the new screen before it can go on. `{Label}` becomes that element's id.
    public var script: [[String]]

    public init(timeToFirstToken: Double = 0.45, tokensPerSecond: Double = 150, batch: Int = 8,
                imageTokens: Int = 1334, script: [[String]]) {
        self.timeToFirstToken = timeToFirstToken; self.tokensPerSecond = tokensPerSecond
        self.batch = batch; self.imageTokens = imageTokens; self.script = script
    }

    public static let emailScript: [[String]] = [
        ["click {New Message}"],
        [
            "fill {To} \"sam@example.com\"", "fill {Subject} \"Lunch Friday\"",
            "fill {Message body} \"Noon works for me. See you then.\"", "click {Send}",
        ],
        ["done \"Sent the email to Sam\""],
    ]

    public func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
        let transcript = messages.filter { $0.role == .user }.map(\.text).joined(separator: "\n")
        // Work out how far along we are from what the agent has already been told ran.
        let done = messages.filter { $0.role == .assistant }
            .flatMap { $0.text.split(separator: "\n") }
            .filter { ActionParser.parse(String($0)) != nil }.count
        var remaining = done
        var lines: [String] = []
        for group in script {
            if remaining >= group.count { remaining -= group.count; continue }
            lines = Array(group.dropFirst(remaining).prefix(batch))
            break
        }
        let resolved = lines.map { Self.resolve($0, in: transcript) }
        let inputTokens = TreeText.tokens(system) + messages.reduce(0) {
            $0 + TreeText.tokens($1.text) + ($1.imageJPEG == nil ? 0 : imageTokens)
        }
        let ttft = timeToFirstToken
        let tps = tokensPerSecond
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.usage(Usage(input: inputTokens)))
                try? await Task.sleep(nanoseconds: UInt64(ttft * 1_000_000_000))
                for line in resolved {
                    if Task.isCancelled { break }
                    let tokens = TreeText.tokens(line) + 1
                    try? await Task.sleep(nanoseconds: UInt64(Double(tokens) / tps * 1_000_000_000))
                    if Task.isCancelled { break }
                    continuation.yield(.usage(Usage(output: tokens)))
                    continuation.yield(.text(line + "\n"))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func resolve(_ line: String, in transcript: String) -> String {
        guard let open = line.firstIndex(of: "{"), let close = line.firstIndex(of: "}") else { return line }
        let label = String(line[line.index(after: open)..<close])
        var id = "0"
        // Find the newest `[n] role "Label"` line in everything shown so far.
        for row in transcript.split(separator: "\n").reversed() where row.contains("\"\(label)\"") {
            if let l = row.firstIndex(of: "["), let r = row.firstIndex(of: "]"), l < r {
                id = String(row[row.index(after: l)..<r])
                break
            }
        }
        return line.replacingCharacters(in: open...close, with: id)
    }
}
