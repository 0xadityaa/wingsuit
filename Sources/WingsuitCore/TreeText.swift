import Foundation

/// Hands out short, stable numbers for elements.
///
/// The model sees `[12] button "Send"`. If the same button is still there on
/// the next read of the tree it is still 12, so a batch of actions written
/// against an older view stays valid, and a later turn can be sent as a diff.
public final class IdRegistry: @unchecked Sendable {
    private var ids: [String: Int] = [:]
    private var next = 1
    private let lock = NSLock()
    public init() {}

    public func id(for key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let existing = ids[key] { return existing }
        let id = next
        next += 1
        ids[key] = id
        return id
    }

    /// Fill in ids for a freshly read tree. Duplicate keys get a suffix so two
    /// identical "Delete" buttons stay distinguishable.
    public func assign(_ elements: [UIElement]) -> [UIElement] {
        var seen: [String: Int] = [:]
        return elements.map { element in
            var e = element
            let n = seen[e.key, default: 0]
            seen[e.key] = n + 1
            if n > 0 { e.key += "#\(n + 1)" }
            e.id = id(for: e.key)
            return e
        }
    }
}

/// The screen as text. This is the single biggest cost lever in the project:
/// a tree of 80 elements is roughly 600 tokens, a screenshot is 1,100 to 2,200.
public enum TreeText {
    static func clip(_ s: String, _ max: Int) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }

    public static func line(_ e: UIElement) -> String {
        var s = String(repeating: " ", count: min(e.depth, 6)) + "[\(e.id)] \(e.role)"
        if !e.label.isEmpty { s += " \"\(clip(e.label, 60))\"" }
        if let value = e.value, !value.isEmpty, value != e.label {
            s += " = \"\(e.secure ? "•••" : clip(value, 60))\""
        }
        if e.focused { s += " *focused" }
        if !e.enabled { s += " (disabled)" }
        return s
    }

    public static func header(_ o: Observation) -> String {
        "app: \(o.app) | window: \(clip(o.window, 60))" + (o.hasModal ? " | dialog open" : "")
    }

    public static func full(_ o: Observation) -> String {
        if let raw = o.raw { return header(o) + "\n" + raw }
        return ([header(o)] + o.elements.map(line)).joined(separator: "\n")
    }

    /// Changes since `old`, or nil when a diff would not be shorter than the
    /// whole tree (a different window, a page navigation).
    public static func diff(from old: Observation, to new: Observation) -> String? {
        guard old.app == new.app, new.raw == nil else { return nil }
        let before = Dictionary(old.elements.map { ($0.id, line($0)) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(new.elements.map { ($0.id, line($0)) }, uniquingKeysWith: { a, _ in a })
        var out: [String] = []
        for e in old.elements where after[e.id] == nil { out.append("- [\(e.id)]") }
        for e in new.elements {
            guard let now = after[e.id] else { continue }
            if before[e.id] == nil { out.append("+ " + now.trimmingCharacters(in: .whitespaces)) }
            else if before[e.id] != now { out.append("~ " + now.trimmingCharacters(in: .whitespaces)) }
        }
        if out.isEmpty { return header(new) + "\n(no change)" }
        guard out.count * 2 < max(new.elements.count, 4) else { return nil }
        return header(new) + "\n" + out.joined(separator: "\n")
    }

    /// Rough token estimate (about 4 characters per token) for budgeting.
    public static func tokens(_ text: String) -> Int { max(1, text.utf8.count / 4) }
}
