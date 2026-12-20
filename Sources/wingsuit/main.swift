import AppKit
import WingsuitCore
import WingsuitMac
import WingsuitModels
import WingsuitVoice

// wingsuit: an open computer-use agent for macOS.

let usage = """
    wingsuit <command>

      demo                    Run the loop against a simulated desktop. No permissions or keys needed.
                              Compares the classic screenshot loop with the wingsuit loop.
      doctor [--request]      Show which permissions and API keys are in place.
      see [--image out.jpg]   Print what the agent perceives right now, with timings.
      run "task"              Carry out a task on this Mac.
            --app NAME        work on this app (launched if needed) instead of whatever is in front
            --background      leave the app where it is: do not take your keyboard, pointer or focus
            --no-recipe       ignore any saved recipe and ask the model
            --model SPEC      provider:model, e.g. claude-cli:haiku, anthropic:claude-haiku-5-5, ollama:name
            --image MODE      never | auto | always   (default auto)
            --batch N         max actions per model reply (default 8)
            --trace FILE      write per-phase timings as JSON
      listen                  Hold Right Option, speak a task, release.
      bench                   Run the benchmark. --suite hangar|apps  --models a,b  --modes m1,m2
                              --runs N  --tasks t1,t2  --foreground  --out FILE
      arc                     Play ARC-AGI-3 games with the same loop. --games ls20,ft09  --model SPEC
                              --actions N  --turns N  --no-image  --verbose  --list
      recipes                 List saved recipes. `recipes clear` deletes them.
      audit [verify]          Print the audit log, or check that nobody edited it.
      transcribe FILE         Run the on-device speech model on an audio file.

    Models are chosen with environment variables; `wingsuit doctor` lists them.
    """

func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func out(_ text: String) {
    FileHandle.standardOutput.write((text + "\n").data(using: .utf8)!)
}

// MARK: - demo

func demo(_ args: [String]) async -> Int32 {
    let ttft = option("--ttft", in: args).flatMap(Double.init) ?? 0.45
    let tps = option("--tps", in: args).flatMap(Double.init) ?? 150
    out("""
        Simulated desktop: a fake mail app. Task: "Email Sam about lunch" (5 actions).
        The model is an oracle that always knows the right action, so both runs do identical
        work. Only the shape of the loop differs. Simulated model speed: \(Int(ttft * 1000)) ms to first
        token, \(Int(tps)) tokens/s. These are inputs, not measurements of a real model.

        """)

    func runOnce(_ title: String, batch: Int, image: ImagePolicy, fixedSleep: Double?) async -> (RunResult, Trace) {
        var latency = SimDesktop.Latency()
        latency.fixedSleep = fixedSleep
        let desktop = SimDesktop(latency: latency)
        let planner = OraclePlanner(timeToFirstToken: ttft, tokensPerSecond: tps, batch: batch,
                                    script: OraclePlanner.emailScript)
        var config = PilotConfig()
        config.maxActionsPerTurn = batch
        config.imagePolicy = image
        let pilot = Pilot(env: desktop, planner: planner, config: config)
        pilot.confirm = { _, _ in true }
        var lines: [String] = []
        pilot.onEvent = { event in
            switch event {
            case .turn(let n): lines.append("  turn \(n)")
            case .action(let action): lines.append("    \(action.line)")
            case .confirm(let action, let why): lines.append("    [approval needed] \(action.line): \(why) (auto-approved in demo)")
            default: break
            }
        }
        let result = await pilot.run(task: "Email Sam about lunch")
        out("\(title)")
        out(lines.joined(separator: "\n"))
        out(pilot.trace.summary(wallMs: result.wallMs))
        out("")
        return (result, pilot.trace)
    }

    let (classic, classicTrace) = await runOnce(
        "CLASSIC LOOP  screenshot every turn, one action per reply, fixed 1 s sleep after each action",
        batch: 1, image: .always, fixedSleep: 1.0)
    let (fast, fastTrace) = await runOnce(
        "WINGSUIT LOOP  text tree, batched and streamed actions, wait only until the screen settles",
        batch: 8, image: .never, fixedSleep: nil)

    out(String(format: "classic: %d turns, %.1f s, %d input tokens", classic.turns, classic.wallMs / 1000, classicTrace.usage.input))
    out(String(format: "wingsuit: %d turns, %.1f s, %d input tokens", fast.turns, fast.wallMs / 1000, fastTrace.usage.input))
    out(String(format: "%.1fx faster, %.1fx fewer input tokens (simulated)",
               classic.wallMs / max(fast.wallMs, 1),
               Double(classicTrace.usage.input) / Double(max(fastTrace.usage.input, 1))))
    return 0
}

// MARK: - doctor

func doctor(_ args: [String]) -> Int32 {
    if args.contains("--request") { Permissions.request() }
    let status = Permissions.check()
    let env = ProcessInfo.processInfo.environment
    func mark(_ ok: Bool) -> String { ok ? "ok     " : "MISSING" }
    let subs = ModelConfig.subscriptions()
    let subscriptionLines = [("claude", "Claude Code", "claude-cli:haiku"), ("codex", "Codex", "codex-cli:gpt-6-luna")].map { tool, name, spec in
        let path = subs.first { $0.spec == spec }?.path
        return "  \(mark(path != nil))  \(name.padding(toLength: 18, withPad: " ", startingAt: 0))  \(path.map { "\(spec)  (\($0))" } ?? "`\(tool)` not installed")"
    }.joined(separator: "\n")
    out("""
        Permissions (System Settings > Privacy & Security). They are granted to the app that
        launches wingsuit, usually your terminal:
          \(mark(status.accessibility))  Accessibility      read the element tree, press controls, post input
          \(mark(status.screenRecording))  Screen Recording   screenshots and settle detection (optional; tree-only works)
          \(mark(status.inputMonitoring))  Input Monitoring   yield to your mouse and keyboard, Esc-Esc to stop, push-to-talk

        Model (one is required for `run` and `listen`). No API key is needed with a subscription:
        \(subscriptionLines)
          \(mark(env["ANTHROPIC_API_KEY"] != nil))  ANTHROPIC_API_KEY   API key instead of a subscription
          \(mark(env["OPENAI_API_KEY"] != nil))  OPENAI_API_KEY      with WINGSUIT_MODEL, and OPENAI_BASE_URL for other hosts
          will use: \(ModelConfig.defaultSpec() ?? "nothing yet; install Claude Code or Codex and sign in, or set a key")

        Decision model for the safety gate's second tier (optional):
          \(mark(env["GEMINI_API_KEY"] != nil))  GEMINI_API_KEY      gemini-decision-2
          \(mark(env["TYPESAFE_API_KEY"] != nil))  TYPESAFE_API_KEY    jev-latest (set WINGSUIT_DECIDER=jev to prefer it)
        """)
    if !status.accessibility { out("\nRun `wingsuit doctor --request` to open the permission prompts.") }
    return status.accessibility ? 0 : 1
}

// MARK: - see

func see(_ args: [String]) async -> Int32 {
    let env = MacEnvironment()
    let wantImage = option("--image", in: args)
    if let name = option("--app", in: args) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName?.lowercased() == name.lowercased() }) else {
            out("error: no running app named \(name)"); return 1
        }
        env.reader.target = app.processIdentifier
    }
    if wantImage != nil, let warning = await env.start() { out("note: \(warning)") }
    do {
        var times: [Double] = []
        var observation = try await env.observe(image: .never)
        for _ in 0..<5 {
            let start = Date()
            observation = try await env.observe(image: .never)
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        let text = TreeText.full(observation)
        out(text)
        out(String(format: "\n%d elements, about %d tokens as text. Tree read: median %.0f ms over 5 reads.",
                   observation.elements.count, TreeText.tokens(text), times.sorted()[2]))
        if let path = wantImage {
            try await Task.sleep(nanoseconds: 400_000_000)
            let start = Date()
            if let jpeg = env.screen.jpeg() {
                let ms = Date().timeIntervalSince(start) * 1000
                try jpeg.write(to: URL(fileURLWithPath: path))
                out(String(format: "Screenshot: %d KB JPEG, encoded in %.0f ms, saved to %@", jpeg.count / 1024, ms, path))
            } else {
                out("No frame available from the screen stream.")
            }
        }
        return 0
    } catch {
        out("error: \(error)")
        return 1
    }
}

// MARK: - run / listen

final class Session {
    let env = MacEnvironment()
    let interrupt = Interrupt()
    lazy var watchdog = Watchdog(interrupt: interrupt)
    var overlay: Overlay?
    let planner: Planner
    let decider: Decider?
    var config = PilotConfig()

    let store = RecipeStore()
    let audit = AuditLog()
    var useRecipes = true
    var appName = ""

    init(args: [String]) throws {
        planner = try option("--model", in: args).map { try ModelConfig.planner(spec: $0) } ?? ModelConfig.planner()
        useRecipes = !args.contains("--no-recipe")
        decider = ModelConfig.decider()
        if let mode = option("--image", in: args).flatMap(ImagePolicy.init(rawValue:)) { config.imagePolicy = mode }
        if let batch = option("--batch", in: args).flatMap(Int.init) { config.maxActionsPerTurn = max(1, batch) }
    }

    func start() async {
        if let warning = await env.start() { out("note: \(warning)") }
        if !watchdog.start() {
            out("note: Input Monitoring is not granted, so wingsuit cannot yield to your mouse or hear Esc-Esc. Stop it with Ctrl-C.")
        }
        let overlay = await MainActor.run { () -> Overlay in
            let o = Overlay()
            o.show()
            return o
        }
        self.overlay = overlay
        env.overlay = overlay
        out("planner: \(planner.name)   safety gate tier 2: \(decider?.name ?? "off (rules only)")")
    }

    func run(_ task: String, traceFile: String?) async -> RunResult {
        let pilot = Pilot(env: env, planner: planner, gate: Gate(decider: decider), interrupt: interrupt, config: config)
        let audit = self.audit
        pilot.onJournal = { audit.append(task: task, $0) }
        if appName.isEmpty { appName = Frontmost.app()?.localizedName ?? "" }
        let recipe = useRecipes ? store.load(task: task, app: appName) : nil
        if let recipe { out("replaying a saved recipe (\(recipe.steps.count) steps, no model); --no-recipe to skip") }
        let overlay = self.overlay
        let watchdog = self.watchdog
        pilot.onEvent = { event in
            switch event {
            case .turn(let n): out("turn \(n)")
            case .observed(let elements, let image, let ms):
                out(String(format: "  saw %d elements%@ in %.0f ms", elements, image ? " + screenshot" : "", ms))
            case .note(let note): out("  # \(note)")
            case .action(let action):
                out("  \(action.line)")
                Task { @MainActor in overlay?.caption(action.line) }
            case .result(let note): if note != "ok" { out("    -> \(note)") }
            case .said(let message): out("  wingsuit: \(message)")
            case .blocked(let action, let why): out("  BLOCKED \(action.line): \(why)")
            case .paused:
                out("  (you are using the computer; waiting)")
                Task { @MainActor in overlay?.caption("Paused while you use the computer") }
            case .resumed: out("  (resuming)")
            case .confirm: break
            }
        }
        pilot.confirm = { action, why in
            let prompt = "Approve \(action.line)? \(why)"
            if watchdog.isListening {
                out("  APPROVAL NEEDED  \(prompt)\n    Option+Y to allow, Esc to decline (declines by itself in 30 s)")
                await MainActor.run { overlay?.caption("\(prompt)   ⌥Y allow · Esc decline") }
                let approved = await watchdog.awaitApproval(timeout: 30)
                await MainActor.run { overlay?.caption(nil) }
                out(approved ? "    approved" : "    declined")
                return approved
            }
            out("  APPROVAL NEEDED  \(prompt)\n    type y and Return to allow, anything else to decline:")
            return await Task.detached { readLine()?.lowercased() == "y" }.value
        }
        let result = await pilot.run(task: task, recipe: recipe)
        await MainActor.run { overlay?.caption(nil) }
        if case .done = result.outcome, result.source != "recipe", result.source != "rule" {
            let learned = Recipe(task: task, app: appName, journal: pilot.journal, recordedWith: planner.name)
            if learned.isReplayable, (try? store.save(learned)) != nil { out("saved as a recipe: the same task will now replay with no model") }
        }
        switch result.outcome {
        case .done(let summary): out("done: \(summary)")
        case .asked(let question): out("wingsuit asks: \(question)")
        case .stopped: out("stopped")
        case .failed(let why): out("failed: \(why)")
        }
        out(String(format: "%d turns, %d actions, %.1f s", result.turns, result.actions, result.wallMs / 1000))
        out(pilot.trace.summary(wallMs: result.wallMs))
        if let traceFile {
            try? pilot.trace.json().write(to: URL(fileURLWithPath: traceFile))
            out("trace written to \(traceFile)")
        }
        return result
    }
}

func runTask(_ args: [String]) async -> Int32 {
    guard let task = args.first(where: { !$0.hasPrefix("--") }) else { out(usage); return 2 }
    do {
        let session = try Session(args: args)
        if let app = option("--app", in: args) {
            let background = args.contains("--background")
            func find() -> NSRunningApplication? {
                NSWorkspace.shared.runningApplications.first { $0.localizedName?.lowercased() == app.lowercased() }
            }
            if find() == nil {
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = (background ? ["-g"] : []) + ["-a", app]
                try? open.run()
                open.waitUntilExit()
                for _ in 0..<50 where find() == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            guard let running = find() else { out("error: could not find or start \(app)"); return 1 }
            session.env.target = running.processIdentifier
            session.env.background = background
            session.appName = running.localizedName ?? app
            // Behind your back, your own typing is not a reason to pause.
            if background { session.config.humanQuietSeconds = 0 }
            else { AXUIElementSetAttributeValue(AXUIElementCreateApplication(running.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        await session.start()
        let result = await session.run(task, traceFile: option("--trace", in: args))
        if case .failed = result.outcome { return 1 }
        return 0
    } catch {
        out("error: \(error)")
        return 1
    }
}

func listen(_ args: [String]) async -> Int32 {
    do {
        let session = try Session(args: args)
        let voice = VoiceInput()
        out("loading the on-device speech model (first run downloads it)…")
        try await voice.prepare()
        await session.start()
        guard session.watchdog.isListening else {
            out("error: push-to-talk needs Input Monitoring. Run `wingsuit doctor --request`.")
            return 1
        }
        let (events, feed) = AsyncStream<Bool>.makeStream()
        session.watchdog.onTalkKey = { feed.yield($0) }
        out("Hold Right Option and say what you want done. Esc twice stops a run. Ctrl-C quits.")
        for await down in events {
            if down {
                try voice.startRecording()
                await MainActor.run { session.overlay?.caption("Listening…") }
                // Speculative perception: read the screen while the person is
                // still talking, so apps have their trees built by the time
                // the words arrive.
                Task { _ = try? await session.env.observe(image: .never) }
            } else {
                let audio = voice.stopRecording()
                await MainActor.run { session.overlay?.caption(nil) }
                guard audio.count > 4_800 else { continue }
                let heard = try await voice.transcribe(audio)
                out(String(format: "heard (%.1f s of audio, transcribed in %.0f ms): %@", heard.audioSeconds, heard.transcribeMs, heard.text))
                guard !heard.text.isEmpty else { continue }
                _ = await session.run(heard.text, traceFile: nil)
            }
        }
        return 0
    } catch {
        out("error: \(error)")
        return 1
    }
}

func transcribe(_ args: [String]) async -> Int32 {
    guard let path = args.first else { out(usage); return 2 }
    do {
        let voice = VoiceInput()
        let loadStart = Date()
        try await voice.prepare()
        out(String(format: "model loaded in %.1f s", Date().timeIntervalSince(loadStart)))
        let result = try await voice.transcribe(file: URL(fileURLWithPath: path))
        out(result.text)
        out(String(format: "%.1f s of audio transcribed in %.0f ms (%.0fx real time)",
                   result.audioSeconds, result.transcribeMs, result.audioSeconds * 1000 / max(result.transcribeMs, 1)))
        return 0
    } catch {
        out("error: \(error)")
        return 1
    }
}

// MARK: - entry

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "help"
let rest = Array(arguments.dropFirst())

switch command {
case "run", "listen":
    // These draw an overlay and listen for input, so they need an app run loop.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task.detached {
        let code = command == "run" ? await runTask(rest) : await listen(rest)
        exit(code)
    }
    app.run()
case "demo", "see", "transcribe", "bench", "arc":
    Task.detached {
        let code: Int32
        switch command {
        case "demo": code = await demo(rest)
        case "see": code = await see(rest)
        case "bench": code = await bench(rest)
        case "arc": code = await arc(rest)
        default: code = await transcribe(rest)
        }
        exit(code)
    }
    dispatchMain()
case "doctor":
    exit(doctor(rest))
case "recipes":
    let store = RecipeStore()
    if rest.first == "clear" {
        try? FileManager.default.removeItem(at: store.directory)
        out("recipes cleared")
    } else {
        let all = store.all()
        if all.isEmpty { out("no saved recipes yet. They are saved after a task succeeds.") }
        for recipe in all { out("\(recipe.app.padding(toLength: 18, withPad: " ", startingAt: 0)) \(recipe.steps.count) steps  \(recipe.task)") }
    }
    exit(0)
case "audit":
    let log = AuditLog()
    if rest.first == "verify" {
        let (count, broken) = AuditLog.verify(log.url)
        out(broken.map { "BROKEN at line \($0): the log was edited after it was written" } ?? "\(count) records, chain intact")
        exit(broken == nil ? 0 : 1)
    }
    out((try? String(contentsOf: log.url, encoding: .utf8)) ?? "no audit log yet")
    exit(0)
default:
    out(usage)
    exit(command == "help" || command == "--help" || command == "-h" ? 0 : 2)
}
