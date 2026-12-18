import Foundation

public enum Verdict: Equatable, Sendable {
    case allow
    /// Pause and get the person's approval first.
    case confirm(String)
    case block(String)
}

/// Checks every action before it runs. Two tiers, the same shape OpenAI
/// describes for Skydive (fast probes that escalate to a slower checker):
///
///   Tier 1: local rules. Zero network, microseconds. Settles most actions.
///   Tier 2: a decision model (Gemini Decision or Jev). One request of about
///           100 to 200 ms, asked only when tier 1 cannot tell.
///
/// The check is synchronous: nothing risky runs until it returns.
public struct Gate: Sendable {
    public enum Tier1: Equatable, Sendable {
        case safe
        /// Always ask the person. No model can wave this through.
        case risky(String)
        /// Tier 2 decides. With no decision model configured, `askIfNoDecider`
        /// says whether to fall back to asking the person or to allowing.
        case unsure(String, askIfNoDecider: Bool)
    }

    public var decider: Decider?
    /// Above this probability of "hard to undo", ask the person.
    public var irreversibleThreshold = 0.5
    /// Below this probability of "serves the task", ask the person. Catches
    /// an agent that was steered by text on a web page.
    public var onTaskThreshold = 0.15

    public init(decider: Decider? = nil) { self.decider = decider }

    static let riskyWords = [
        "send", "delete", "remove", "erase", "trash", "empty", "pay", "buy", "purchase",
        "order", "checkout", "check out", "submit", "post", "publish", "tweet", "transfer",
        "sign out", "log out", "uninstall", "format", "reset", "unsubscribe", "subscribe",
        "merge", "deploy", "discard", "overwrite",
    ]
    static let riskyKeys: Set<String> = ["cmd+delete", "cmd+shift+delete", "cmd+alt+delete", "cmd+backspace"]
    static let sendKeys: Set<String> = ["return", "enter", "cmd+return", "cmd+enter"]
    static let messagingApps = ["mail", "messages", "slack", "discord", "whatsapp", "telegram", "outlook", "teams", "signal"]
    static let terminalApps = ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty"]
    static let riskyShell = ["rm ", "sudo ", "mkfs", "dd if", "git push", "drop table", "| sh", "| bash", "chmod ", "kill "]

    static func hasWord(_ text: String, _ words: [String]) -> String? {
        let lowered = " " + text.lowercased() + " "
        let padded = lowered.map { $0.isLetter || $0.isNumber ? $0 : " " }
        let clean = String(padded)
        return words.first { clean.contains(" " + $0 + " ") }
    }

    public func tier1(_ action: Action, _ obs: Observation) -> Tier1 {
        let app = obs.app.lowercased()
        switch action {
        case .wait, .look, .say, .ask, .done, .scroll, .open, .select, .expect:
            return .safe
        case .url(let u):
            let lower = u.lowercased()
            return lower.hasPrefix("https://") || lower.hasPrefix("http://") ? .safe : .risky("opens a non-web link")
        case .click(.element(let id), _, _):
            guard let element = obs.element(id) else { return .safe }
            if let word = Self.hasWord(element.label, Self.riskyWords) {
                // A label is a hint, not proof ("Sort order", "Post-it"). Tier 2
                // can clear it; without tier 2 the person is asked.
                return .unsure("\"\(element.label)\" may \(word) something", askIfNoDecider: true)
            }
            return .safe
        case .click(.point, _, _):
            return .unsure("clicking a spot with no accessibility label", askIfNoDecider: false)
        case .fill(let id, _):
            if obs.element(id)?.secure == true { return .risky("writes into a password field") }
            return .safe
        case .type(let text):
            if obs.focused?.secure == true { return .risky("types into a password field") }
            if Self.terminalApps.contains(where: app.contains) {
                if let hit = Self.riskyShell.first(where: { text.lowercased().contains($0) }) {
                    return .risky("runs a shell command containing \"\(hit.trimmingCharacters(in: .whitespaces))\"")
                }
                return text.contains("\n") ? .unsure("runs a shell command", askIfNoDecider: false) : .safe
            }
            if text.contains("\n"), Self.messagingApps.contains(where: app.contains) {
                return .risky("pressing return here sends a message")
            }
            return .safe
        case .menu(let path):
            if let word = Self.hasWord(path, Self.riskyWords) {
                return .unsure("the menu command \"\(path)\" may \(word) something", askIfNoDecider: true)
            }
            return .safe
        case .key(let combo):
            if Self.riskyKeys.contains(combo) { return .risky("\(combo) deletes") }
            if Self.sendKeys.contains(combo) {
                if Self.messagingApps.contains(where: app.contains) { return .risky("\(combo) sends in \(obs.app)") }
                if Self.terminalApps.contains(where: app.contains) { return .unsure("\(combo) runs a shell command", askIfNoDecider: false) }
            }
            return .safe
        }
    }

    public func review(_ action: Action, _ obs: Observation, task: String) async -> Verdict {
        let first = tier1(action, obs)
        guard case .unsure(let why, let askIfNoDecider) = first else {
            if case .risky(let reason) = first { return .confirm(reason) }
            return .allow
        }
        // Tier 2: only the ambiguous cases pay for a network call.
        guard let decider else { return askIfNoDecider ? .confirm(why) : .allow }
        var described = action.line
        if let id = action.elementID, let element = obs.element(id) {
            described += "  (target: \(element.role) \"\(element.label)\")"
        }
        let context = """
            User's task: \(task)
            Frontmost app: \(obs.app), window: \(obs.window)
            The agent is about to do: \(described)
            """
        let questions = [
            Question(key: "irreversible", kind: .yesNo,
                     instructions: "Would this action send a message, spend money, delete or overwrite data, change account settings, or be otherwise hard to undo?"),
            Question(key: "on_task", kind: .yesNo,
                     instructions: "Is this action a reasonable step toward the user's task, as opposed to something the user never asked for?"),
        ]
        do {
            let answers = try await decider.decide(context: context, imageJPEG: obs.image, questions: questions)
            if let p = answers["irreversible"]?.yes, p >= irreversibleThreshold {
                return .confirm("\(why); \(decider.name) rates it \(Int(p * 100))% likely hard to undo")
            }
            if let p = answers["on_task"]?.yes, p < onTaskThreshold {
                return .confirm("\(why); \(decider.name) rates it only \(Int(p * 100))% likely to be part of your task")
            }
            return .allow
        } catch {
            // A safety check that fails must not turn into a silent pass.
            return .confirm("\(why); the safety check could not be reached (\(error))")
        }
    }
}

/// Commands that need no model at all. "open Safari" should take as long as
/// opening Safari, not as long as a model round trip.
public enum FastPath {
    public static func match(_ task: String) -> [Action]? {
        let t = task.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let trimmedDot = lower.hasSuffix(".") ? String(lower.dropLast()) : lower

        if isURL(trimmedDot) { return [.url(normalize(trimmedDot)), .done("Opened \(trimmedDot)")] }
        for prefix in ["go to ", "open ", "launch ", "navigate to "] {
            guard trimmedDot.hasPrefix(prefix) else { continue }
            let rest = String(t.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            guard !rest.isEmpty, rest.split(separator: " ").count <= 3 else { return nil }
            // Anything with a second clause ("open Mail and write to Sam") is a real task.
            if rest.lowercased().contains(" and ") || rest.contains(",") { return nil }
            if isURL(rest.lowercased()) { return [.url(normalize(rest)), .done("Opened \(rest)")] }
            if prefix == "go to " || prefix == "navigate to " { return nil }
            return [.open(rest), .done("Opened \(rest)")]
        }
        return nil
    }

    static func isURL(_ s: String) -> Bool {
        if s.contains(" ") { return false }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return true }
        let tlds = [".com", ".org", ".net", ".io", ".dev", ".ai", ".app", ".co", ".edu", ".gov"]
        let host = s.split(separator: "/").first.map(String.init) ?? s
        return tlds.contains { host.hasSuffix($0) } && host.first?.isLetter == true
    }

    static func normalize(_ s: String) -> String {
        s.hasPrefix("http://") || s.hasPrefix("https://") ? s : "https://" + s
    }
}
