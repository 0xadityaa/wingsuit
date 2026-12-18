import Foundation
import WingsuitCore

// Planners that reach a model through a vendor's command-line tool instead
// of an API key, so a Claude or ChatGPT subscription is enough to run
// wingsuit. The tools are used as plain model endpoints: their own tools,
// settings and system prompts are switched off wherever the tool allows it.

enum CLI {
    static func find(_ name: String) -> String? {
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/.claude/local"]
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + extra
        return path.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let workDirectory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wingsuit-cli")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

/// Claude through the Claude Code CLI. One process is kept open for a whole
/// task and fed one message per turn, so there is no start-up cost after the
/// first turn and the conversation is cached on the provider's side.
public final class ClaudeCLIPlanner: Planner, @unchecked Sendable {
    public var name: String { "claude-cli/\(model)" }
    public let model: String
    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var lines: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator?
    private var pending: Task<Void, Never>?
    private var billed = 0.0

    private var fresh = false
    static let stallSeconds = 75.0

    final class Silence: @unchecked Sendable {
        private var last = Date()
        private let lock = NSLock()
        func reset() { lock.lock(); last = Date(); lock.unlock() }
        var seconds: Double { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(last) }
    }

    public init(model: String) { self.model = model }
    deinit { process?.terminate() }

    /// Start the tool before the task is known, so its start-up is not
    /// part of the first reply. The app does this when the command bar opens.
    public func warm(system: String) {
        lock.lock(); defer { lock.unlock() }
        if process?.isRunning != true { try? start(system: system) }
    }

    private func start(system: String) throws {
        process?.terminate()
        guard let binary = CLI.find("claude") else { throw WingsuitError("the `claude` command was not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = [
            "-p", "--model", model, "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--system-prompt", system, "--tools", "", "--strict-mcp-config",
            "--setting-sources", "", "--no-session-persistence",
        ]
        p.currentDirectoryURL = CLI.workDirectory
        // Thinking before each reply costs seconds and buys nothing when the
        // reply is a few action lines read off a labelled screen.
        var environment = ProcessInfo.processInfo.environment
        environment["MAX_THINKING_TOKENS"] = "0"
        p.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        input = stdin.fileHandleForWriting
        lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
        billed = 0
        fresh = true
    }

    public func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            let previous = pending
            let task = Task { [self] in
                // A reply the loop stopped reading early must still finish
                // before the next message can be sent.
                await previous?.value
                do {
                    try await turn(system: system, messages: messages) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            pending = task
            lock.unlock()
        }
    }

    private func turn(system: String, messages: [ChatMessage], yield: (PlanChunk) -> Void) async throws {
        guard let last = messages.last else { return }
        // A session that was warmed and never used serves the first turn.
        if process?.isRunning != true || (messages.count == 1 && !fresh) { try start(system: system) }
        fresh = false
        var content: [[String: Any]] = []
        if let image = last.imageJPEG {
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]])
        }
        content.append(["type": "text", "text": last.text])
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        input?.write(try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))

        // A stalled tool (a rate limit it waits out silently, a dropped
        // connection) must not hang the agent. If nothing arrives for a
        // while, stop the tool; the read below then ends with an error.
        let silence = Silence()
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if silence.seconds > Self.stallSeconds { self?.process?.terminate(); return }
            }
        }
        defer { watchdog.cancel() }

        while let line = try await lines?.next() {
            silence.reset()
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = object["type"] as? String else { continue }
            if type == "stream_event", let event = object["event"] as? [String: Any] {
                switch event["type"] as? String {
                case "content_block_delta":
                    if let text = (event["delta"] as? [String: Any])?["text"] as? String { yield(.text(text)) }
                case "message_start":
                    if let usage = (event["message"] as? [String: Any])?["usage"] as? [String: Any] {
                        let cached = usage["cache_read_input_tokens"] as? Int ?? 0
                        let written = usage["cache_creation_input_tokens"] as? Int ?? 0
                        yield(.usage(Usage(input: (usage["input_tokens"] as? Int ?? 0) + written + cached,
                                           cachedInput: cached, cacheWrite: written)))
                    }
                case "message_delta":
                    if let out = (event["usage"] as? [String: Any])?["output_tokens"] as? Int { yield(.usage(Usage(output: out))) }
                default: break
                }
            } else if type == "result" {
                if object["is_error"] as? Bool == true {
                    throw WingsuitError("claude: \(object["result"] as? String ?? "request failed")")
                }
                // The tool reports what the session would have cost at API list prices.
                if let total = object["total_cost_usd"] as? Double {
                    var usage = Usage()
                    usage.costUSD = max(0, total - billed)
                    billed = total
                    yield(.usage(usage))
                }
                return
            }
        }
        throw WingsuitError(silence.seconds > Self.stallSeconds - 3
            ? "claude sent nothing for \(Int(Self.stallSeconds)) s and was stopped (a usage limit, or the network)"
            : "claude exited before finishing its reply")
    }
}

/// An OpenAI model through the Codex CLI. Codex has no way to keep a bare
/// conversation open, so every turn starts the tool again and sends the
/// whole conversation. That adds seconds per turn and Codex's own system
/// prompt to every request; the numbers it produces say more about the tool
/// than about the model.
public struct CodexCLIPlanner: Planner {
    public var name: String { "codex-cli/\(model)" }
    public let model: String
    public init(model: String) { self.model = model }

    public func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let binary = CLI.find("codex") else { throw WingsuitError("the `codex` command was not found") }
                    var prompt = system + "\n\nYou have no tools here. Reply with action lines only.\n"
                    for message in messages {
                        prompt += "\n=== " + (message.role == .user ? "SCREEN AND RESULTS" : "YOUR EARLIER REPLY") + " ===\n" + message.text + "\n"
                    }
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: binary)
                    var arguments = ["exec", "--json", "--skip-git-repo-check", "--ephemeral", "-s", "read-only", "-m", model,
                                     "-c", "model_reasoning_effort=\"low\""]
                    var imageFile: URL?
                    if let image = messages.last?.imageJPEG {
                        let url = CLI.workDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
                        try image.write(to: url)
                        arguments += ["-i", url.path]
                        imageFile = url
                    }
                    p.arguments = arguments + ["-"]
                    p.currentDirectoryURL = CLI.workDirectory
                    let stdin = Pipe(), stdout = Pipe()
                    p.standardInput = stdin
                    p.standardOutput = stdout
                    p.standardError = FileHandle.nullDevice
                    try p.run()
                    stdin.fileHandleForWriting.write(Data(prompt.utf8))
                    try stdin.fileHandleForWriting.close()
                    defer { if let imageFile { try? FileManager.default.removeItem(at: imageFile) } }
                    var failure: String?
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        if Task.isCancelled { p.terminate(); break }
                        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                        switch object["type"] as? String {
                        case "item.completed":
                            if let item = object["item"] as? [String: Any], item["type"] as? String == "agent_message",
                               let text = item["text"] as? String { continuation.yield(.text(text + "\n")) }
                        case "turn.completed":
                            if let usage = object["usage"] as? [String: Any] {
                                continuation.yield(.usage(Usage(
                                    input: usage["input_tokens"] as? Int ?? 0, cachedInput: usage["cached_input_tokens"] as? Int ?? 0,
                                    output: usage["output_tokens"] as? Int ?? 0)))
                            }
                        case "error", "turn.failed":
                            failure = (object["message"] as? String) ?? ((object["error"] as? [String: Any])?["message"] as? String) ?? "request failed"
                        default: break
                        }
                    }
                    if let failure { throw WingsuitError("codex: \(failure)") }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
