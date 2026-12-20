import CryptoKit
import Foundation

/// A task the agent has already done once, saved as the exact steps that
/// worked. Replaying it needs no model: zero tokens, no network, and the
/// same result every time. Elements are remembered by what they are (role,
/// label, place in the tree), not by number, so a replay finds them again on
/// a freshly read screen.
public struct Recipe: Codable, Sendable {
    public struct Step: Codable, Sendable {
        public var line: String
        public var role: String?
        public var label: String?
        public var key: String?
        public init(line: String, role: String? = nil, label: String? = nil, key: String? = nil) {
            self.line = line; self.role = role; self.label = label; self.key = key
        }

        /// Find this step's element on the current screen: the identical
        /// tree position first, then a unique role-and-label match.
        public func resolve(in observation: Observation) -> UIElement? {
            if let key, let exact = observation.elements.first(where: { $0.key == key }) { return exact }
            guard let label, !label.isEmpty else { return nil }
            var matches = observation.elements.filter { $0.label == label && (role == nil || $0.role == role) }
            // A caption and its control can share a name; the control is the one meant.
            if matches.count > 1 { matches = matches.filter { $0.role != "text" && $0.role != "heading" } }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    public var task: String
    public var app: String
    public var steps: [Step]
    public var recordedWith: String
    public var recordedAt: Date
    public var clean = true

    /// Build a recipe from what a successful run actually did.
    public init(task: String, app: String, journal: [JournalEntry], recordedWith: String) {
        self.task = task
        self.app = app
        self.recordedWith = recordedWith
        self.recordedAt = Date()
        // A run that had to recover from a failed step is not a clean
        // recording: replaying only the steps that worked would skip
        // whatever made the recovery necessary.
        // Nor is one that typed a password: it is never written to disk.
        self.clean = journal.allSatisfy { $0.ok && $0.secret != true }
        // Pauses are dropped: a replay waits for each element to appear
        // instead of sleeping for however long the model once guessed.
        self.steps = journal.filter { $0.ok && !$0.line.hasPrefix("wait ") }
            .map { Step(line: $0.line, role: $0.role, label: $0.label, key: $0.key) }
    }

    /// A recipe is only safe to keep if nothing in it depends on a number
    /// that has no element behind it (a raw screen coordinate).
    public var isReplayable: Bool {
        clean && !steps.isEmpty && steps.allSatisfy { step in
            guard let action = ActionParser.parse(step.line) else { return false }
            if case .click(.point, _, _) = action { return false }
            if case .drag = action { return false }
            return action.elementID == nil || step.key != nil
        }
    }
}

/// Recipes on disk, one file per (app, task).
public struct RecipeStore: Sendable {
    public var directory: URL
    public init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".wingsuit/recipes")
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!? "))
    }

    public func url(task: String, app: String) -> URL {
        let digest = SHA256.hash(data: Data((app.lowercased() + "\n" + Self.normalize(task)).utf8))
        let name = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }

    public func load(task: String, app: String) -> Recipe? {
        guard let data = try? Data(contentsOf: url(task: task, app: app)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Recipe.self, from: data)
    }

    public func save(_ recipe: Recipe) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(recipe).write(to: url(task: recipe.task, app: recipe.app), options: .atomic)
    }

    public func all() -> [Recipe] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Recipe.self, from: Data(contentsOf: $0)) }
            .sorted { $0.recordedAt > $1.recordedAt }
    }

    public func remove(task: String, app: String) { try? FileManager.default.removeItem(at: url(task: task, app: app)) }
}

/// An append-only record of every action, where each line carries the hash
/// of the line before it. Editing or deleting any earlier line breaks every
/// hash after it, which `verify` detects.
public final class AuditLog: @unchecked Sendable {
    public let url: URL
    private var last: String
    private let lock = NSLock()

    public init(url: URL? = nil) {
        let target = url ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".wingsuit/audit.jsonl")
        self.url = target
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        last = Self.lines(target).last.flatMap(Self.field("hash")) ?? Self.genesis
    }

    static let genesis = String(repeating: "0", count: 64)
    static func lines(_ url: URL) -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    static func field(_ name: String) -> (String) -> String? {
        { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?[name] as? String
        }
    }
    static func hash(_ previous: String, _ body: String) -> String {
        SHA256.hash(data: Data((previous + body).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func append(task: String, _ entry: JournalEntry) {
        lock.lock(); defer { lock.unlock() }
        var fields: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: Date()), "task": task, "app": entry.app,
            "action": entry.line, "verdict": entry.verdict, "result": entry.result, "source": entry.source,
        ]
        if let label = entry.label { fields["target"] = "\(entry.role ?? "") \"\(label)\"" }
        if let approved = entry.approved { fields["approved"] = approved }
        guard let body = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let text = String(data: body, encoding: .utf8) else { return }
        let hash = Self.hash(last, text)
        // The body is stored as a string so the bytes that were hashed are
        // exactly the bytes on disk.
        let record: [String: Any] = ["prev": last, "hash": hash, "body": text]
        guard let line = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(line + Data("\n".utf8)); try? handle.close()
        } else {
            try? (line + Data("\n".utf8)).write(to: url)
        }
        last = hash
    }

    /// Returns the number of intact records, and the 1-based line of the
    /// first broken one if the chain does not hold.
    public static func verify(_ url: URL) -> (count: Int, brokenAt: Int?) {
        var previous = genesis
        for (index, line) in lines(url).enumerated() {
            guard let prev = field("prev")(line), let hash = field("hash")(line), let body = field("body")(line),
                  prev == previous, Self.hash(prev, body) == hash else { return (index, index + 1) }
            previous = hash
        }
        return (lines(url).count, nil)
    }
}
