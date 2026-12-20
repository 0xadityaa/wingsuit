import AppKit
import WingsuitCore
import WingsuitMac

// REAL (AGI Inc, Apache-2.0): tasks on hosted copies of well-known sites
// (food delivery, mail, calendar, shopping, travel). Version 2 has 121 tasks,
// each graded by the benchmark's own Python script from the site's final
// state. The agent drives an ordinary Chrome from outside through
// accessibility. The harness, not the agent, uses Chrome's debugging port
// for the two things the benchmark's own SDK does with Playwright: telling
// the site which task is being run, and reading the final state.
//
// A run here is self-reported: leaderboard entries go through the SDK.
// The tasks are not bundled. The first run clones the SDK into
// ~/.wingsuit/bench, or set WINGSUIT_REAL to an existing checkout.

enum Real {
    static let repository = "https://github.com/agi-inc/agisdk"

    static func checkout() -> String? {
        let relative = "/src/agisdk/REAL/browsergym/webclones/v2"
        var root = ProcessInfo.processInfo.environment["WINGSUIT_REAL"] ?? NSHomeDirectory() + "/.wingsuit/bench/agisdk"
        if !FileManager.default.fileExists(atPath: root + relative + "/tasks") {
            root = NSHomeDirectory() + "/.wingsuit/bench/agisdk"
            try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/.wingsuit/bench", withIntermediateDirectories: true)
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["clone", "--quiet", "--depth", "1", repository, root]
            guard (try? git.run()) != nil else { return nil }
            while git.isRunning { usleep(100_000) }
        }
        return FileManager.default.fileExists(atPath: root + relative + "/tasks") ? root + relative : nil
    }

    static func get(_ url: String, method: String = "GET") -> Data? {
        guard let target = URL(string: url) else { return nil }
        var request = URLRequest(url: target, timeoutInterval: 5)
        request.httpMethod = method
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in result = data; done.signal() }.resume()
        _ = done.wait(timeout: .now() + 6)
        return result
    }

    /// One command over Chrome's debugging socket, answered or timed out.
    static func command(_ socket: String, _ method: String, _ params: [String: Any]) -> [String: Any]? {
        guard let url = URL(string: socket),
              let body = try? JSONSerialization.data(withJSONObject: ["id": 1, "method": method, "params": params]),
              let text = String(data: body, encoding: .utf8) else { return nil }
        let task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 64 * 1024 * 1024
        task.resume()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer: [String: Any]?
        @Sendable func listen() {
            task.receive { result in
                guard case .success(let message) = result else { done.signal(); return }
                var data: Data?
                switch message {
                case .string(let string): data = string.data(using: .utf8)
                case .data(let raw): data = raw
                @unknown default: break
                }
                if let data, let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any], parsed["id"] as? Int == 1 {
                    answer = parsed
                    done.signal()
                } else {
                    listen()
                }
            }
        }
        task.send(.string(text)) { _ in }
        listen()
        _ = done.wait(timeout: .now() + 15)
        task.cancel(with: .goingAway, reason: nil)
        return answer
    }

    struct Tab { var id: String; var socket: String }

    static func tabs(_ port: Int) -> [Tab] {
        guard let data = get("http://127.0.0.1:\(port)/json"), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.filter { $0["type"] as? String == "page" }.compactMap {
            guard let id = $0["id"] as? String, let socket = $0["webSocketDebuggerUrl"] as? String else { return nil }
            return Tab(id: id, socket: socket)
        }
    }

    static func newTab(_ port: Int, _ url: String) -> Tab? {
        let escaped = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url
        guard let data = get("http://127.0.0.1:\(port)/json/new?\(escaped)", method: "PUT"),
              let made = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = made["id"] as? String, let socket = made["webSocketDebuggerUrl"] as? String else { return nil }
        return Tab(id: id, socket: socket)
    }

    /// The site's state as its /finish page prints it.
    static func finishState(_ tab: Tab, site: String) -> String? {
        _ = command(tab.socket, "Page.navigate", ["url": site + "/finish"])
        for _ in 0..<20 {
            usleep(300_000)
            let reply = command(tab.socket, "Runtime.evaluate",
                                ["expression": "(document.querySelector('pre') || {}).innerText || ''", "returnByValue": true])
            if let text = ((reply?["result"] as? [String: Any])?["result"] as? [String: Any])?["value"] as? String, text.count > 2 { return text }
        }
        return nil
    }
}

func realScenarios() -> [Scenario] {
    guard let root = Real.checkout(), let files = try? FileManager.default.contentsOfDirectory(atPath: root + "/tasks") else { return [] }
    return files.filter { $0.hasSuffix(".json") }.sorted().compactMap { file -> Scenario? in
        guard let data = FileManager.default.contents(atPath: root + "/tasks/" + file),
              let task = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = task["id"] as? String, let goal = task["goal"] as? String,
              let website = task["website"] as? [String: Any], var site = website["url"] as? String,
              let evals = task["evals"] as? [[String: Any]], let script = evals.first?["script"] as? String else { return nil }
        while site.hasSuffix("/") { site.removeLast() }
        let name = website["name"] as? String ?? "the site"
        return Scenario(
            id: id, suite: "real", app: "REAL: \(name) in Chrome",
            prompt: goal + "\n\n(The site, \(name), is already open in this Chrome window. Do the task on this site only.)",
            probes: "REAL v2 \(id)",
            front: true,
            ready: { $0.elements.count > 6 },
            maxTurns: 30, maxSeconds: 240
        ) { background in
            let profile = NSTemporaryDirectory() + "wingsuit-web-\(UUID().uuidString.prefix(6))"
            try FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)
            let port = Int.random(in: 9300...9900)
            let (pid, stop) = try await openBrowser("Chrome", page: "about:blank", profile: profile, background: background,
                                                    extra: ["--remote-debugging-port=\(port)", "--remote-allow-origins=*"])
            func fail(_ why: String) -> WingsuitError { stop(); try? FileManager.default.removeItem(atPath: profile); return WingsuitError(why) }
            var main: Real.Tab?
            for _ in 0..<40 where main == nil { main = Real.tabs(port).first; if main == nil { try await Task.sleep(nanoseconds: 250_000_000) } }
            guard let main else { throw fail("skipped: Chrome's debugging port did not answer") }
            // As the benchmark's SDK does: a second tab tells the site which
            // task this is, then looks at /finish once, before the task opens.
            guard let side = Real.newTab(port, "\(site)/config?run_id=local&task_id=\(id)&latency=0") else { throw fail("skipped: could not open the task's config page") }
            try await Task.sleep(nanoseconds: 3_000_000_000)
            _ = Real.command(side.socket, "Page.navigate", ["url": site + "/finish"])
            try await Task.sleep(nanoseconds: 1_500_000_000)
            _ = Real.command(main.socket, "Page.navigate", ["url": site])
            _ = Real.get("http://127.0.0.1:\(port)/json/activate/\(main.id)")
            // The benchmark's sites are hosted by its authors. One that is
            // down is not a task the agent failed.
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let body = Real.command(main.socket, "Runtime.evaluate", ["expression": "document.body ? document.body.innerText.slice(0, 400) : ''", "returnByValue": true])
            if let text = ((body?["result"] as? [String: Any])?["result"] as? [String: Any])?["value"] as? String,
               text.contains("DEPLOYMENT_NOT_FOUND") || text.contains("404: NOT_FOUND") {
                throw fail("skipped: the benchmark's \(name) site is not deployed (404)")
            }
            return Arena(pid: pid) { _, _ in
                let state = Real.finishState(side, site: site)
                stop()
                try? FileManager.default.removeItem(atPath: profile)
                guard let state else { return (false, "the site's final state could not be read") }
                let path = NSTemporaryDirectory() + "real-\(UUID().uuidString.prefix(6)).json"
                try? state.write(toFile: path, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(atPath: path) }
                let python = Process(), pipe = Pipe()
                python.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                python.arguments = [root + "/eval_scripts/" + script, path]
                python.standardOutput = pipe
                python.standardError = FileHandle.nullDevice
                guard (try? python.run()) != nil else { return (false, "the grading script could not be started") }
                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return output.uppercased().contains("SUCCESS") ? (true, "") : (false, "the benchmark's script graded the final state as wrong")
            }
        }
    }
}
