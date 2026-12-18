import Foundation

/// A stopwatch on every phase of every turn. You cannot make the loop fast
/// without knowing where each millisecond goes, so this is built in from the
/// start rather than added later.
public final class Trace: @unchecked Sendable {
    public struct Span: Codable, Sendable {
        public var name: String
        public var turn: Int
        public var startMs: Double
        public var ms: Double
        public var note: String
    }

    private let lock = NSLock()
    private let origin = DispatchTime.now().uptimeNanoseconds
    public private(set) var spans: [Span] = []
    public private(set) var usage = Usage()
    public var turn = 0

    public init() {}

    public func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000 }

    public func record(_ name: String, from start: Double, note: String = "") {
        let span = Span(name: name, turn: turn, startMs: start, ms: now() - start, note: note)
        lock.lock(); spans.append(span); lock.unlock()
    }

    public func add(_ u: Usage) { lock.lock(); usage = usage + u; lock.unlock() }

    public func measure<T>(_ name: String, note: String = "", _ body: () async throws -> T) async rethrows -> T {
        let start = now()
        defer { record(name, from: start, note: note) }
        return try await body()
    }

    /// Total milliseconds per phase name, in first-seen order.
    public func totals() -> [(name: String, ms: Double, count: Int)] {
        var order: [String] = []
        var sums: [String: (Double, Int)] = [:]
        for s in spans {
            if sums[s.name] == nil { order.append(s.name) }
            let cur = sums[s.name] ?? (0, 0)
            sums[s.name] = (cur.0 + s.ms, cur.1 + 1)
        }
        return order.map { ($0, sums[$0]!.0, sums[$0]!.1) }
    }

    public func summary(wallMs: Double) -> String {
        var lines: [String] = []
        let rows = totals()
        let widest = max(rows.map(\.ms).max() ?? 1, 1)
        for row in rows {
            let bar = String(repeating: "█", count: max(1, Int((row.ms / widest) * 28)))
            let name = row.name.padding(toLength: 12, withPad: " ", startingAt: 0)
            lines.append("  \(name) \(String(format: "%8.0f ms", row.ms))  ×\(String(format: "%-3d", row.count)) \(bar)")
        }
        lines.append("  wall         \(String(format: "%8.0f ms", wallMs))")
        if usage.input + usage.output > 0 {
            lines.append("  tokens       in \(usage.input) (cached \(usage.cachedInput))  out \(usage.output)")
        }
        return lines.joined(separator: "\n")
    }

    public func json() -> Data {
        struct Out: Codable { var spans: [Span]; var input: Int; var cachedInput: Int; var output: Int }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(Out(spans: spans, input: usage.input, cachedInput: usage.cachedInput, output: usage.output))) ?? Data()
    }
}

/// Shared stop and pause signal. The safety layer writes to it from an event
/// tap; the loop reads it before every single action.
public final class Interrupt: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var lastHuman: Date?

    public init() {}

    public func stop() { lock.lock(); stopped = true; lock.unlock() }
    /// Clear a stop so the same signal can serve the next run.
    public func reset() { lock.lock(); stopped = false; lastHuman = nil; lock.unlock() }
    public var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Called when the person touches the mouse or keyboard.
    public func noteHuman(at date: Date = Date()) { lock.lock(); lastHuman = date; lock.unlock() }

    /// The person was active within the last `seconds`. They always win.
    public func humanActive(within seconds: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let last = lastHuman else { return false }
        return Date().timeIntervalSince(last) < seconds
    }
}
