import Foundation

/// Where an action lands: a numbered element from the tree, or a raw point
/// in screenshot pixels when the tree has nothing to offer.
public enum Target: Equatable, Sendable {
    case element(Int)
    case point(Double, Double)
}

public enum MouseButton: String, Sendable { case left, right }
public enum ScrollDirection: String, Sendable { case up, down, left, right }

/// Everything the model can ask for. One action is one short line of text:
///
///     click 12
///     fill 7 "hello@example.com"
///     key cmd+t
///     done "Sent the email"
///
/// A line costs about 4 to 8 output tokens. The same action as a JSON tool
/// call costs 25 to 40. Output tokens are the slowest part of every turn,
/// so the format is a speed decision.
public enum Action: Equatable, Sendable {
    case click(Target, button: MouseButton, count: Int)
    /// Set a text field's value directly through accessibility. No keystrokes.
    case fill(Int, String)
    /// Choose an option of a pop-up menu by name, without opening the menu.
    case select(Int, String)
    case type(String)
    case key(String)
    /// Choose a menu-bar command by its path, e.g. "File > New Folder".
    case menu(String)
    case scroll(Target?, ScrollDirection, Int)
    /// Press at one place, move, release at another. Always the real pointer.
    case drag(Target, Target)
    case open(String)
    case url(String)
    case wait(Double)
    /// Check that some text has appeared on screen as a result of the
    /// actions before it. Lets the model finish in the same reply without
    /// reporting something it has not seen: the agent does the seeing.
    case expect(String)
    /// Ask for a screenshot on the next turn.
    case look
    case say(String)
    case ask(String)
    case done(String)

    /// The element this action needs to still exist, if any.
    public var elementID: Int? {
        switch self {
        case .click(.element(let id), _, _), .fill(let id, _), .select(let id, _): return id
        case .scroll(.some(.element(let id)), _, _): return id
        default: return nil
        }
    }

    /// Typing and key presses go wherever focus is. They do not name a target.
    public var isBlind: Bool {
        switch self {
        case .type, .key: return true
        default: return false
        }
    }

    /// The same action aimed at a different element number. Used when a
    /// recorded action is replayed against a freshly read screen.
    public func retargeted(to id: Int) -> Action {
        switch self {
        case .click(.element, let button, let count): return .click(.element(id), button: button, count: count)
        case .fill(_, let text): return .fill(id, text)
        case .select(_, let option): return .select(id, option)
        case .scroll(.some(.element), let direction, let amount): return .scroll(.element(id), direction, amount)
        default: return self
        }
    }

    public var endsRun: Bool {
        switch self {
        case .done, .ask: return true
        default: return false
        }
    }

    /// The canonical one-line form.
    public var line: String {
        func q(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        func t(_ target: Target) -> String {
            switch target {
            case .element(let id): return "\(id)"
            case .point(let x, let y): return "@\(Int(x)),\(Int(y))"
            }
        }
        switch self {
        case .click(let target, let button, let count):
            var s = "click \(t(target))"
            if button == .right { s += " right" }
            if count == 2 { s += " double" }
            return s
        case .fill(let id, let text): return "fill \(id) \(q(text))"
        case .select(let id, let option): return "select \(id) \(q(option))"
        case .type(let text): return "type \(q(text))"
        case .key(let combo): return "key \(combo)"
        case .menu(let path): return "menu \(q(path))"
        case .scroll(let target, let dir, let n):
            return "scroll " + (target.map { t($0) + " " } ?? "") + "\(dir.rawValue) \(n)"
        case .drag(let from, let to):
            func t(_ target: Target) -> String {
                switch target {
                case .element(let id): return "\(id)"
                case .point(let x, let y): return "@\(Int(x)),\(Int(y))"
                }
            }
            return "drag \(t(from)) to \(t(to))"
        case .open(let app): return "open \(q(app))"
        case .url(let u): return "url \(q(u))"
        case .wait(let s): return "wait \(s)"
        case .expect(let text): return "expect \(q(text))"
        case .look: return "look"
        case .say(let s): return "say \(q(s))"
        case .ask(let s): return "ask \(q(s))"
        case .done(let s): return "done \(q(s))"
        }
    }
}

public enum ActionParser {
    /// Parse one line. Returns nil for blanks, comments and prose, so a
    /// chatty model cannot make the agent do something by accident.
    public static func parse(_ raw: String) -> Action? {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("- ") { line.removeFirst(2) }
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("```") { return nil }
        let tokens = tokenize(line)
        guard let verb = tokens.first?.text.lowercased(), !tokens[0].quoted else { return nil }
        let args = Array(tokens.dropFirst())

        func target(_ token: Token?) -> Target? {
            guard let token, !token.quoted else { return nil }
            if token.text.hasPrefix("@") {
                let parts = token.text.dropFirst().split(separator: ",")
                guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return nil }
                return .point(x, y)
            }
            return Int(token.text).map { .element($0) }
        }
        func text(_ index: Int) -> String? {
            // Unquoted trailing text is accepted: `type hello world`.
            guard index < args.count else { return nil }
            if args[index].quoted { return args[index].text }
            return args[index...].map(\.text).joined(separator: " ")
        }

        switch verb {
        case "click":
            guard let tgt = target(args.first) else { return nil }
            let flags = Set(args.dropFirst().map { $0.text.lowercased() })
            return .click(tgt, button: flags.contains("right") ? .right : .left,
                          count: flags.contains("double") ? 2 : 1)
        case "fill":
            guard args.count >= 2, !args[0].quoted, let id = Int(args[0].text), let value = text(1) else { return nil }
            return .fill(id, value)
        case "select":
            guard args.count >= 2, !args[0].quoted, let id = Int(args[0].text), let value = text(1) else { return nil }
            return .select(id, value)
        case "type":
            return text(0).map { .type($0) }
        case "key":
            guard let combo = args.first, !combo.quoted else { return nil }
            return .key(combo.text.lowercased())
        case "menu":
            return text(0).map { .menu($0) }
        case "scroll":
            var rest = args
            var tgt: Target?
            if let first = rest.first, let parsed = target(first) { tgt = parsed; rest.removeFirst() }
            guard let dirToken = rest.first, let dir = ScrollDirection(rawValue: dirToken.text.lowercased()) else { return nil }
            let amount = rest.count > 1 ? Int(rest[1].text) ?? 3 : 3
            return .scroll(tgt, dir, max(1, min(amount, 50)))
        case "drag":
            let ends = args.filter { $0.quoted || $0.text.lowercased() != "to" }
            guard ends.count == 2, let from = target(ends[0]), let to = target(ends[1]) else { return nil }
            return .drag(from, to)
        case "open":
            return text(0).map { .open($0) }
        case "url":
            return text(0).map { .url($0) }
        case "wait":
            return .wait(min(max(args.first.flatMap { Double($0.text) } ?? 0.5, 0), 10))
        case "expect":
            return text(0).map { .expect($0) }
        case "look":
            return .look
        case "say":
            return text(0).map { .say($0) }
        case "ask":
            return text(0).map { .ask($0) }
        case "done":
            return .done(text(0) ?? "")
        default:
            return nil
        }
    }

    struct Token { var text: String; var quoted: Bool }

    static func tokenize(_ line: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var inQuote = false
        var escaped = false
        var wasQuoted = false
        for ch in line {
            if inQuote {
                if escaped {
                    current.append(ch == "n" ? "\n" : ch == "t" ? "\t" : ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inQuote = false
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" && current.isEmpty {
                inQuote = true
                wasQuoted = true
            } else if ch == " " || ch == "\t" {
                if !current.isEmpty || wasQuoted { tokens.append(Token(text: current, quoted: wasQuoted)) }
                current = ""
                wasQuoted = false
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty || wasQuoted { tokens.append(Token(text: current, quoted: wasQuoted)) }
        return tokens
    }
}

/// Turns a stream of text chunks into complete lines, as early as possible.
/// This is what lets the first action run while the model is still writing
/// the second one.
public struct LineSplitter {
    private var buffer = ""
    public init() {}

    public mutating func feed(_ chunk: String) -> [String] {
        buffer += chunk
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: "\n") {
            lines.append(String(buffer[..<newline]))
            buffer = String(buffer[buffer.index(after: newline)...])
        }
        return lines
    }

    public mutating func flush() -> String? {
        defer { buffer = "" }
        return buffer.trimmingCharacters(in: .whitespaces).isEmpty ? nil : buffer
    }
}
