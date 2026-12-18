import Foundation
import WingsuitCore

/// One place that knows where each provider lives. A model is named as
/// `provider:model-id`, for example `anthropic:claude-haiku-5-5`,
/// `groq:some-model` or `ollama:some-local-model`.
public struct Provider: Sendable {
    public var id: String
    public var baseURL: String
    public var keyVariable: String?

    public static let all: [Provider] = [
        Provider(id: "anthropic", baseURL: "https://api.anthropic.com", keyVariable: "ANTHROPIC_API_KEY"),
        Provider(id: "openai", baseURL: "https://api.openai.com/v1", keyVariable: "OPENAI_API_KEY"),
        Provider(id: "gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", keyVariable: "GEMINI_API_KEY"),
        Provider(id: "groq", baseURL: "https://api.groq.com/openai/v1", keyVariable: "GROQ_API_KEY"),
        Provider(id: "cerebras", baseURL: "https://api.cerebras.ai/v1", keyVariable: "CEREBRAS_API_KEY"),
        Provider(id: "openrouter", baseURL: "https://openrouter.ai/api/v1", keyVariable: "OPENROUTER_API_KEY"),
        // Models running on this Mac. No key, no network, nothing leaves the machine.
        Provider(id: "ollama", baseURL: "http://localhost:11434/v1", keyVariable: nil),
        Provider(id: "lmstudio", baseURL: "http://localhost:1234/v1", keyVariable: nil),
    ]
}

extension ModelConfig {
    /// Build a planner from `provider:model`. The key is read from the
    /// environment, or from `keys` when the app supplies it from the Keychain.
    public static func planner(
        spec: String, env: [String: String] = ProcessInfo.processInfo.environment, keys: [String: String] = [:]
    ) throws -> Planner {
        guard let colon = spec.firstIndex(of: ":") else {
            throw WingsuitError("name a model as provider:model, for example anthropic:claude-haiku-5-5")
        }
        let providerID = String(spec[..<colon]).lowercased()
        let model = String(spec[spec.index(after: colon)...])
        // Subscriptions, through the vendor's own command-line tool. No key.
        if providerID == "claude-cli" { return ClaudeCLIPlanner(model: model) }
        if providerID == "codex-cli" { return CodexCLIPlanner(model: model) }
        guard let provider = Provider.all.first(where: { $0.id == providerID }) else {
            throw WingsuitError("unknown provider \"\(providerID)\". Known: claude-cli, codex-cli, \(Provider.all.map(\.id).joined(separator: ", "))")
        }
        var key = ""
        if let variable = provider.keyVariable {
            guard let found = keys[variable] ?? env[variable], !found.isEmpty else { throw WingsuitError("set \(variable) to use \(spec)") }
            key = found
        }
        if providerID == "anthropic" { return AnthropicPlanner(model: model, apiKey: key) }
        var extra: [String: String] = [:]
        if let effort = env["WINGSUIT_REASONING_EFFORT"] { extra["reasoning_effort"] = effort }
        return OpenAICompatPlanner(model: model, apiKey: key, baseURL: URL(string: provider.baseURL)!, extra: extra)
    }
}

/// Dollars per million tokens. Prices change and differ by account, so they
/// live in a file you can edit, with the page they came from and the date.
public struct ModelPrice: Codable, Sendable {
    public var input: Double
    public var cachedInput: Double
    public var cacheWrite: Double?
    public var output: Double
    public var source: String
    public var asOf: String
}

public struct PriceTable: Sendable {
    /// Keyed by planner name, e.g. "anthropic/claude-haiku-5-5".
    public var models: [String: ModelPrice]

    public static func load(_ paths: [String] = ["bench/prices.json", NSHomeDirectory() + "/.wingsuit/prices.json"]) -> PriceTable {
        for path in paths {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let models = try? JSONDecoder().decode([String: ModelPrice].self, from: data) {
                return PriceTable(models: models)
            }
        }
        return PriceTable(models: [:])
    }

    /// nil when the model has no listed price, so a missing price can never
    /// be mistaken for "free".
    public func cost(model: String, usage: Usage) -> Double? {
        if usage.costUSD > 0 { return usage.costUSD }
        guard let price = models[model] else { return nil }
        let fresh = Double(usage.input - usage.cachedInput - usage.cacheWrite)
        return (fresh * price.input + Double(usage.cachedInput) * price.cachedInput
            + Double(usage.cacheWrite) * (price.cacheWrite ?? price.input) + Double(usage.output) * price.output) / 1_000_000
    }
}
