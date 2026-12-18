import Foundation
import WingsuitCore

// Model clients, written against plain HTTP so there is no SDK to keep up
// with. A planner only has to stream text; everything else is the loop's job.

enum SSE {
    /// POST a JSON body and yield the payload of each `data:` line.
    static func events(_ request: URLRequest) -> AsyncThrowingStream<[String: Any], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var body = ""
                        for try await line in bytes.lines { body += line; if body.count > 2000 { break } }
                        throw WingsuitError("HTTP \(status) from \(request.url?.host ?? "?"): \(body)")
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if let data = payload.data(using: .utf8),
                           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            continuation.yield(object)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // The loop drops the stream the moment it has what it needs.
            // Cancelling here closes the connection so generation stops.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func post(_ url: URL, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

/// Claude through the Messages API.
///
/// Speed settings, all deliberate:
///   - thinking off and effort low: the task each turn is "write a few short
///     lines", and time to first token is what the person feels.
///   - the system prompt carries a cache marker, so from the second turn on
///     it is read from cache at a fraction of the input price.
public struct AnthropicPlanner: Planner {
    public var name: String { "anthropic/\(model)" }
    public var model: String
    public var apiKey: String
    public var baseURL: URL
    public var maxTokens: Int

    public init(model: String = "claude-haiku-5-5", apiKey: String,
                baseURL: URL = URL(string: "https://api.anthropic.com")!, maxTokens: Int = 1024) {
        self.model = model; self.apiKey = apiKey; self.baseURL = baseURL; self.maxTokens = maxTokens
    }

    public func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
        var wire: [[String: Any]] = messages.map { message in
            var content: [[String: Any]] = []
            if let image = message.imageJPEG {
                content.append([
                    "type": "image",
                    "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()],
                ])
            }
            content.append(["type": "text", "text": message.text])
            return ["role": message.role.rawValue, "content": content]
        }
        // Second cache marker on the newest message: the whole conversation so
        // far becomes a cached prefix for the next turn.
        if var last = wire.last, var content = last["content"] as? [[String: Any]], !content.isEmpty {
            content[content.count - 1]["cache_control"] = ["type": "ephemeral"]
            last["content"] = content
            wire[wire.count - 1] = last
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "thinking": ["type": "disabled"],
            "output_config": ["effort": "low"],
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": wire,
        ]
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try SSE.post(
                        baseURL.appendingPathComponent("v1/messages"),
                        headers: ["x-api-key": apiKey, "anthropic-version": "2026-10-21"], body: body)
                    for try await event in SSE.events(request) {
                        switch event["type"] as? String {
                        case "message_start":
                            if let usage = (event["message"] as? [String: Any])?["usage"] as? [String: Any] {
                                let cached = usage["cache_read_input_tokens"] as? Int ?? 0
                                let written = usage["cache_creation_input_tokens"] as? Int ?? 0
                                let fresh = (usage["input_tokens"] as? Int ?? 0) + written
                                continuation.yield(.usage(Usage(input: fresh + cached, cachedInput: cached, cacheWrite: written)))
                            }
                        case "content_block_delta":
                            if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                               let text = delta["text"] as? String {
                                continuation.yield(.text(text))
                            }
                        case "message_delta":
                            if let usage = event["usage"] as? [String: Any], let out = usage["output_tokens"] as? Int {
                                continuation.yield(.usage(Usage(output: out)))
                            }
                            if let delta = event["delta"] as? [String: Any], delta["stop_reason"] as? String == "refusal" {
                                throw WingsuitError("the model declined this request")
                            }
                        case "error":
                            throw WingsuitError("stream error: \(event["error"] ?? event)")
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Any server that speaks the Chat Completions streaming format: OpenAI,
/// Gemini's compatibility endpoint, Groq, Cerebras, OpenRouter, or a model
/// running on this Mac behind a local server.
public struct OpenAICompatPlanner: Planner {
    public var name: String { "\(baseURL.host ?? "openai")/\(model)" }
    public var model: String
    public var apiKey: String
    public var baseURL: URL
    /// Extra top-level body fields, e.g. ["reasoning_effort": "none"].
    public var extra: [String: String]

    public init(model: String, apiKey: String, baseURL: URL = URL(string: "https://api.openai.com/v1")!,
                extra: [String: String] = [:]) {
        self.model = model; self.apiKey = apiKey; self.baseURL = baseURL; self.extra = extra
    }

    public func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
        var wire: [[String: Any]] = [["role": "system", "content": system]]
        for message in messages {
            if let image = message.imageJPEG {
                wire.append([
                    "role": message.role.rawValue,
                    "content": [
                        ["type": "text", "text": message.text],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]],
                    ] as [[String: Any]],
                ])
            } else {
                wire.append(["role": message.role.rawValue, "content": message.text])
            }
        }
        var body: [String: Any] = [
            "model": model, "stream": true, "stream_options": ["include_usage": true], "messages": wire,
        ]
        for (key, value) in extra { body[key] = value }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try SSE.post(
                        baseURL.appendingPathComponent("chat/completions"),
                        headers: ["authorization": "Bearer \(apiKey)"], body: body)
                    for try await event in SSE.events(request) {
                        if let choices = event["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let text = delta["content"] as? String, !text.isEmpty {
                            continuation.yield(.text(text))
                        }
                        if let usage = event["usage"] as? [String: Any] {
                            let cached = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
                            continuation.yield(.usage(Usage(
                                input: usage["prompt_tokens"] as? Int ?? 0, cachedInput: cached,
                                output: usage["completion_tokens"] as? Int ?? 0)))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
