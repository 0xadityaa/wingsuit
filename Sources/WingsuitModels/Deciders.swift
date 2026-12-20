import Foundation
import WingsuitCore

// Decision models: they return a probability for each option you declare and
// never generate text. That is why they answer in about a tenth of a second
// and bill input tokens only. Both vendors use nearly the same shape, and
// both let many questions share one request, so the gate's questions cost
// one round trip between them.

enum DecisionWire {
    static func questions(_ questions: [Question], yesNoCriteria: (String, String)?) -> [String: Any] {
        var out: [String: Any] = [:]
        for q in questions {
            switch q.kind {
            case .yesNo:
                out[q.key] = ["type": "noul", "instructions": q.instructions]
            case .choice(let options):
                out[q.key] = ["type": "choice", "instructions": q.instructions, "criteria": options]
            }
        }
        return out
    }

    static func answers(_ data: Data, from host: String) throws -> [String: Answer] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: [String: Any]] else {
            throw WingsuitError("unexpected reply from \(host): \(String(data: data.prefix(400), encoding: .utf8) ?? "")")
        }
        return answers.mapValues { raw in
            Answer(yes: raw["noul"] as? Double, choice: raw["choice"] as? String,
                   probabilities: raw["probabilities"] as? [String: Double] ?? [:])
        }
    }

    static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw WingsuitError("HTTP \(status) from \(request.url?.host ?? "?"): \(String(data: data.prefix(400), encoding: .utf8) ?? "")")
        }
        return data
    }
}

/// Google's Gemini Decision models, through the Decisions API.
public struct GeminiDecider: Decider {
    public var name: String { model }
    public var model: String
    public var apiKey: String

    public init(model: String = "gemini-decision-2", apiKey: String) {
        self.model = model; self.apiKey = apiKey
    }

    public func decide(context: String, imageJPEG: Data?, questions: [Question]) async throws -> [String: Answer] {
        var input: [[String: Any]] = [["type": "text", "text": context]]
        if let image = imageJPEG {
            // "low" keeps a screenshot to a few hundred tokens. The gate needs
            // the gist of the screen, not the fine print.
            input.append(["type": "image", "data": image.base64EncodedString(), "mime_type": "image/jpeg", "resolution": "low"])
        }
        let body: [String: Any] = [
            "model": model, "input": input,
            "questions": DecisionWire.questions(questions, yesNoCriteria: nil),
        ]
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try DecisionWire.answers(try await DecisionWire.send(request), from: "Gemini Decision")
    }
}

/// TypeSafe AI's Jev ("System One").
///
/// Text only by default. Jev's image input is an opt-in preview that the
/// vendor labels not production-ready, so it is off unless you ask for it.
public struct JevDecider: Decider {
    public var name: String { model }
    public var model: String
    public var apiKey: String
    public var sendImages: Bool

    public init(model: String = "jev-latest", apiKey: String, sendImages: Bool = false) {
        self.model = model; self.apiKey = apiKey; self.sendImages = sendImages
    }

    public func decide(context: String, imageJPEG: Data?, questions: [Question]) async throws -> [String: Answer] {
        var body: [String: Any] = [
            "model": model,
            "questions": DecisionWire.questions(questions, yesNoCriteria: nil),
        ]
        var request = URLRequest(url: URL(string: "https://api.typesafe.ai/v1/systemone")!)
        if sendImages, let image = imageJPEG {
            // Every asset must be referenced in the request, so the state names it.
            body["state"] = ["situation": context, "screenshot": "screen-1"]
            body["assets"] = ["screen-1": ["type": "image", "format": "jpg", "data_base64": image.base64EncodedString()]]
            request.setValue("true", forHTTPHeaderField: "TypeSafe-Danger-Zone-Images")
        } else {
            body["state"] = context
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try DecisionWire.answers(try await DecisionWire.send(request), from: "Jev")
    }
}

/// Reads provider choices from the environment so nothing secret is ever
/// written to a config file.
public enum ModelConfig {
    /// Subscriptions usable on this Mac with no API key: a vendor's
    /// command-line tool that is installed. Signing in is the tool's own
    /// business; an unsigned tool reports that on the first run.
    public static func subscriptions() -> [(spec: String, name: String, path: String)] {
        var found: [(spec: String, name: String, path: String)] = []
        if let path = CLI.find("claude") { found.append(("claude-cli:haiku", "Claude subscription (Claude Code)", path)) }
        if let path = CLI.find("codex") { found.append(("codex-cli:gpt-6-luna", "ChatGPT subscription (Codex)", path)) }
        return found
    }

    /// The model `run` would use with nothing set, for display.
    public static func defaultSpec(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let spec = env["WINGSUIT_MODEL"], spec.contains(":"), !spec.hasPrefix("http") { return spec }
        if env["ANTHROPIC_API_KEY"] != nil { return "anthropic:" + (env["WINGSUIT_MODEL"] ?? "claude-haiku-5-5") }
        if env["OPENAI_API_KEY"] != nil, let model = env["WINGSUIT_MODEL"] { return "openai:" + model }
        return subscriptions().first?.spec
    }

    public static func planner(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> Planner {
        if let spec = env["WINGSUIT_MODEL"], spec.contains(":"), !spec.hasPrefix("http") { return try planner(spec: spec, env: env) }
        let provider = env["WINGSUIT_PROVIDER"]?.lowercased()
            ?? (env["ANTHROPIC_API_KEY"] != nil ? "anthropic" : env["OPENAI_API_KEY"] != nil ? "openai" : "")
        switch provider {
        case "anthropic":
            guard let key = env["ANTHROPIC_API_KEY"] else { throw WingsuitError("set ANTHROPIC_API_KEY") }
            return AnthropicPlanner(model: env["WINGSUIT_MODEL"] ?? "claude-haiku-5-5", apiKey: key)
        case "openai":
            guard let key = env["OPENAI_API_KEY"] else { throw WingsuitError("set OPENAI_API_KEY") }
            guard let model = env["WINGSUIT_MODEL"] else {
                throw WingsuitError("set WINGSUIT_MODEL to the model id your OpenAI-compatible server expects")
            }
            let base = env["OPENAI_BASE_URL"].flatMap(URL.init(string:)) ?? URL(string: "https://api.openai.com/v1")!
            var extra: [String: String] = [:]
            if let effort = env["WINGSUIT_REASONING_EFFORT"] { extra["reasoning_effort"] = effort }
            return OpenAICompatPlanner(model: model, apiKey: key, baseURL: base, extra: extra)
        default:
            // No key and nothing chosen: use a subscription the person
            // already has, through its command-line tool.
            if let found = subscriptions().first { return try planner(spec: found.spec, env: env) }
            throw WingsuitError("""
                no model found. Install and sign in to Claude Code or Codex, or set one of:
                  WINGSUIT_MODEL=claude-cli:haiku            (no key: uses your Claude subscription through the `claude` command)
                  WINGSUIT_MODEL=codex-cli:gpt-6-luna        (no key: uses your ChatGPT subscription through the `codex` command)
                  ANTHROPIC_API_KEY=...                      (uses claude-haiku-5-5; override with WINGSUIT_MODEL)
                  OPENAI_API_KEY=... WINGSUIT_MODEL=...      (any Chat Completions server; set OPENAI_BASE_URL for Groq, Cerebras, Gemini, local)
                """)
        }
    }

    public static func decider(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Decider? {
        let choice = env["WINGSUIT_DECIDER"]?.lowercased()
        if choice == "none" { return nil }
        if choice != "jev", let key = env["GEMINI_API_KEY"] {
            return GeminiDecider(model: env["WINGSUIT_DECIDER_MODEL"] ?? "gemini-decision-2", apiKey: key)
        }
        if let key = env["TYPESAFE_API_KEY"] {
            return JevDecider(model: env["WINGSUIT_DECIDER_MODEL"] ?? "jev-latest", apiKey: key)
        }
        return nil
    }
}
