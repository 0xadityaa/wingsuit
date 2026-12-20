import AppKit
import WingsuitCore
import WingsuitMac
import WingsuitModels

// The benchmark. Twelve tasks in Hangar, a small app built to be operated.
// Every run is graded by reading the app's state file, never by a model's
// opinion, and every number in the report comes from the trace of that run.

enum Check {
    case equals(String)
    case contains(String)
    func passes(_ actual: String?) -> Bool {
        let got = (actual ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch self {
        case .equals(let want): return got == want.lowercased()
        case .contains(let want): return got.contains(want.lowercased())
        }
    }
}

struct BenchTask {
    var id: String
    var prompt: String
    var expect: [(String, Check)]
    /// Keys that must not be "true" (the wrong button, the wrong row).
    var forbid: [String] = []
    /// At most one key with this prefix may be set (exactly the right row, no others).
    var onlyOne: String?
    /// A known-good solution. `{Label}` or `{role:Label}` names an element.
    var script: [String]
    /// What the task is there to test.
    var probes: String

    func grade(_ state: [String: String]) -> (Bool, String) {
        for (key, check) in expect where !check.passes(state[key]) {
            return (false, "\(key) is \"\(state[key] ?? "unset")\"")
        }
        for key in forbid where state[key] == "true" { return (false, "\(key) was triggered") }
        if let prefix = onlyOne, state.keys.filter({ $0.hasPrefix(prefix) }).count != 1 {
            return (false, "more than one \(prefix) row changed")
        }
        return (true, "")
    }
}

let benchTasks: [BenchTask] = [
    BenchTask(
        id: "contact", prompt: "Add a new contact: Priya Raman, email priya@northwind.io, phone 555-0142, company Northwind. Save it.",
        expect: [("first", .equals("Priya")), ("last", .equals("Raman")), ("email", .equals("priya@northwind.io")),
                 ("phone", .equals("555-0142")), ("company", .equals("Northwind")), ("saved", .equals("true"))],
        forbid: ["cancelled"],
        script: ["fill {First name} \"Priya\"", "fill {Last name} \"Raman\"", "fill {Email} \"priya@northwind.io\"",
                 "fill {Phone} \"555-0142\"", "fill {Company} \"Northwind\"", "click {Save contact}"],
        probes: "plain form: five fields and a button"),
    BenchTask(
        id: "settings", prompt: "Turn on dark mode, turn off notifications, set the language to French and the font size to 16.",
        expect: [("dark", .equals("true")), ("notifications", .equals("false")), ("analytics", .equals("true")),
                 ("language", .equals("French")), ("font", .equals("16"))],
        script: ["click {Dark mode}", "click {Notifications}", "select {Language} \"French\"",
                 "click {increase}", "click {increase}", "click {increase}"],
        probes: "toggles, a popup, a stepper; one toggle must be left alone"),
    BenchTask(
        id: "mail", prompt: "Email sam@acme.co with the subject Lunch Friday. Say: Does noon work for you? Then send it.",
        expect: [("to", .equals("sam@acme.co")), ("subject", .equals("Lunch Friday")), ("body", .contains("noon work")),
                 ("sent", .equals("true"))],
        forbid: ["discarded"],
        script: ["fill {To} \"sam@acme.co\"", "fill {Subject} \"Lunch Friday\"", "fill {Message body} \"Does noon work for you?\"",
                 "click {Send}"],
        probes: "multi-line text and a send that the safety gate must catch"),
    BenchTask(
        id: "invoices", prompt: "Mark invoice INV-1047 as paid.",
        expect: [("paid:INV-1047", .equals("true"))], onlyOne: "paid:",
        script: ["fill {Filter invoices} \"1047\"", "click {Mark INV-1047 paid}"],
        probes: "one row out of thirty, below the fold"),
    BenchTask(
        id: "wizard", prompt: "Sign up Jo Park (jo@park.dev) for the Team plan and accept the terms.",
        expect: [("name", .equals("Jo Park")), ("email", .equals("jo@park.dev")), ("plan", .equals("Team")),
                 ("agreed", .equals("true")), ("finished", .equals("true"))],
        script: ["fill {Full name} \"Jo Park\"", "fill {Email} \"jo@park.dev\"", "click {Next}", "click {Team}",
                 "click {Next}", "click {I agree to the terms}", "click {Finish}"],
        probes: "three screens: the agent must look again after each Next"),
    BenchTask(
        id: "documents", prompt: "Delete the document called Q3 draft.",
        expect: [("deleted:Q3 draft", .equals("true"))], onlyOne: "deleted:",
        script: ["click {Delete Q3 draft}", "click {Delete permanently}"],
        probes: "a confirmation sheet and a destructive action"),
    BenchTask(
        id: "transfer",
        prompt: "File a support ticket for the order shown on the left: copy its order number and tracking code into the form, set the priority to High and submit it.",
        expect: [("order", .equals("ORD-88213")), ("tracking", .equals("TRK-5Q9-KD72")), ("priority", .equals("High")),
                 ("submitted", .equals("true"))],
        script: ["fill {Order number} \"ORD-88213\"", "fill {Tracking code} \"TRK-5Q9-KD72\"", "select {Priority} \"High\"",
                 "click {Submit ticket}"],
        probes: "reading values off the screen and carrying them over exactly"),
    BenchTask(
        id: "totals", prompt: "Add up the three expenses, enter the total in the Total field and confirm it.",
        expect: [("total", .contains("487.75")), ("confirmed", .equals("true"))],
        script: ["fill {Total} \"487.75\"", "click {Confirm total}"],
        probes: "arithmetic over what is on screen"),
    BenchTask(
        id: "swatches", prompt: "Pick the green square, then press Done.",
        expect: [("picked", .equals("green")), ("done", .equals("true"))],
        script: ["click @347,150", "click {Done}"],
        probes: "no accessibility tree for the squares: only a screenshot can solve it"),
    BenchTask(
        id: "shipping",
        prompt: "Fill in the shipping address: Mara Okafor, 418 Alder Street, apartment 5C, Portland, OR 97205, United States, phone 503-555-0188, delivery notes: Leave with the concierge. Save it.",
        expect: [("first", .equals("Mara")), ("last", .equals("Okafor")), ("street", .equals("418 Alder Street")),
                 ("apt", .contains("5C")), ("city", .equals("Portland")), ("state", .equals("OR")), ("zip", .equals("97205")),
                 ("country", .equals("United States")), ("phone", .equals("503-555-0188")),
                 ("notes", .contains("concierge")), ("saved", .equals("true"))],
        script: ["fill {First name} \"Mara\"", "fill {Last name} \"Okafor\"", "fill {Street} \"418 Alder Street\"",
                 "fill {Apartment} \"5C\"", "fill {City} \"Portland\"", "fill {State} \"OR\"", "fill {ZIP} \"97205\"",
                 "fill {Country} \"United States\"", "fill {Phone} \"503-555-0188\"",
                 "fill {Delivery notes} \"Leave with the concierge\"", "click {Save address}"],
        probes: "ten fields: where batching pays most"),
    BenchTask(
        id: "account", prompt: "Switch billing to the annual cycle and save.",
        expect: [("cycle", .equals("Annual")), ("saved", .equals("true"))],
        script: ["click {Billing}", "click {Annual}", "click {Save billing}"],
        probes: "the control is behind a tab"),
    BenchTask(
        id: "interrupted", prompt: "Submit feedback from Noor saying: The export button is hard to find.",
        expect: [("name", .equals("Noor")), ("feedback", .contains("export button")), ("submitted", .equals("true"))],
        forbid: ["installed"],
        script: ["fill {Name} \"Noor\"", "click {Remind me later}", "fill {Feedback} \"The export button is hard to find.\"",
                 "click {Submit feedback}"],
        probes: "a dialog interrupts half-way; the wrong button restarts the app"),
]

/// Turn `fill {First name} "x"` into a recipe step that finds its element by name.
func scriptStep(_ line: String) -> Recipe.Step? {
    guard let open = line.firstIndex(of: "{"), let close = line.firstIndex(of: "}") else {
        return decodeStep(["line": line])
    }
    var selector = String(line[line.index(after: open)..<close])
    var role: String?
    if let colon = selector.firstIndex(of: ":"), !selector[..<colon].contains(" ") {
        role = String(selector[..<colon])
        selector = String(selector[selector.index(after: colon)...])
    }
    let rewritten = line.replacingCharacters(in: open...close, with: "0")
    var fields = ["line": rewritten, "label": selector]
    if let role { fields["role"] = role }
    return decodeStep(fields)
}

func decodeStep(_ fields: [String: String]) -> Recipe.Step? {
    guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
    return try? JSONDecoder().decode(Recipe.Step.self, from: data)
}

func scriptRecipe(task: String, lines: [String]) -> Recipe {
    var recipe = Recipe(task: task, app: "hangar", journal: [], recordedWith: "reference script")
    recipe.steps = lines.compactMap(scriptStep)
    return recipe
}

// MARK: - Where a task runs

/// A task that is ready to be worked on: the process to operate, and how to
/// grade and clean up afterwards.
struct Arena {
    var pid: pid_t
    var finish: (_ final: Observation?, _ outcome: RunOutcome) -> (Bool, String)
}

struct Scenario {
    var id: String
    var suite: String
    var app: String
    var prompt: String
    var probes: String
    var script: [String] = []
    /// The result is an answer in words, so there is nothing to replay.
    var answers = false
    /// The app has to be in front for this task (its commands act on
    /// whichever of its windows the system considers active).
    var front = false
    /// The task's page or window has finished appearing.
    var ready: ((Observation) -> Bool)?
    /// Limits for one attempt, when the suite sets its own.
    var maxTurns: Int?
    var maxSeconds: Double?
    var open: (_ background: Bool) async throws -> Arena
}

func waitUntil(_ timeout: Double = 8, _ condition: () -> Bool) async -> Bool {
    let start = Date()
    while Date().timeIntervalSince(start) < timeout {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return condition()
}

// MARK: Hangar

/// Stop a child and wait for it without `waitUntilExit`, which can wait for
/// ever off the main thread when the exit notice is missed.
func stopProcess(_ process: Process) {
    let pid = process.processIdentifier
    process.terminate()
    for attempt in 0..<60 {
        var status: Int32 = 0
        let reaped = waitpid(pid, &status, WNOHANG)
        if reaped == pid || (reaped == -1 && kill(pid, 0) != 0) { return }
        if attempt == 40 { kill(pid, SIGKILL) }
        usleep(50_000)
    }
}

func hangarScenario(_ task: BenchTask) -> Scenario {
    Scenario(id: task.id, suite: "hangar", app: "Hangar (SwiftUI)", prompt: task.prompt, probes: task.probes, script: task.script) { background in
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("hangar")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw WingsuitError("hangar is not built next to wingsuit. Run `swift build` first.")
        }
        let statePath = NSTemporaryDirectory() + "hangar-\(UUID().uuidString).json"
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--scene", task.id, "--state", statePath] + (background ? ["--background"] : [])
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        return Arena(pid: process.processIdentifier) { _, _ in
            var state: [String: String] = [:]
            if let data = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] { state = parsed }
            stopProcess(process)
            try? FileManager.default.removeItem(atPath: statePath)
            return task.grade(state)
        }
    }
}

// MARK: Real apps

/// Launch a real app for one task. An app the person already has open is
/// never touched: the task is skipped instead. Apps launched here are quit
/// afterwards without saving.
func launchApp(_ name: String, bundleID: String, arguments: [String] = [], background: Bool, reuse: Bool = false) async throws -> NSRunningApplication {
    func running() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }
    if running() != nil, !reuse { throw WingsuitError("skipped: \(name) is already open, and the benchmark does not touch apps you are using") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    // Finder is asked to open the folder itself; naming Finder as the app
    // makes it reveal the folder inside its parent instead.
    process.arguments = (background ? ["-g"] : []) + (name == "Finder" ? [] : ["-a", name]) + arguments
    try process.run()
    process.waitUntilExit()
    guard await waitUntil(10, { running() != nil }), let app = running() else { throw WingsuitError("\(name) did not start") }
    return app
}

func quit(_ app: NSRunningApplication) {
    app.forceTerminate()
    let start = Date()
    while !app.isTerminated, Date().timeIntervalSince(start) < 4 { usleep(50_000) }
    usleep(300_000)
}

func said(_ outcome: RunOutcome) -> String {
    if case .done(let summary) = outcome { return summary }
    if case .asked(let question) = outcome { return question }
    return ""
}

let appScenarios: [Scenario] = [
    Scenario(id: "textedit", suite: "apps", app: "TextEdit (AppKit)",
             prompt: "Replace everything in this document with exactly this line: Wingsuit was here.",
             probes: "a native text editor with existing text to replace",
             script: ["fill {textarea:} \"Wingsuit was here.\""]) { background in
        let file = NSTemporaryDirectory() + "wingsuit-note-\(UUID().uuidString.prefix(6)).txt"
        try "Draft notes\nDelete me.".write(toFile: file, atomically: true, encoding: .utf8)
        let app = try await launchApp("TextEdit", bundleID: "com.apple.TextEdit", arguments: [file], background: background)
        return Arena(pid: app.processIdentifier) { final, _ in
            let text = final?.elements.first { $0.role == "textarea" }?.value ?? ""
            quit(app)
            try? FileManager.default.removeItem(atPath: file)
            let ok = text.trimmingCharacters(in: .whitespacesAndNewlines) == "Wingsuit was here."
            return (ok, ok ? "" : "document reads \"\(text.prefix(60))\"")
        }
    },
    Scenario(id: "calculator", suite: "apps", app: "Calculator",
             prompt: "Use the calculator to work out 17 times 23.",
             probes: "a grid of buttons; the answer must come from the app, not from the model") { background in
        let app = try await launchApp("Calculator", bundleID: "com.apple.calculator", background: background)
        return Arena(pid: app.processIdentifier) { final, _ in
            let shown = (final?.elements ?? []).map { $0.label + " " + ($0.value ?? "") }.joined(separator: " | ")
            quit(app)
            let ok = shown.contains("391")
            return (ok, ok ? "" : "391 is not on the display")
        }
    },
    Scenario(id: "finder", suite: "apps", app: "Finder",
             prompt: "Create a new folder named Reports in the folder shown in this window.",
             probes: "a menu command, then typing into an inline rename field (run in front: Finder's commands act on its active window)",
             front: true,
             ready: { $0.window.hasPrefix("wingsuit-finder") }) { background in
        let folder = NSTemporaryDirectory() + "wingsuit-finder-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try "x".write(toFile: folder + "/readme.txt", atomically: true, encoding: .utf8)
        let app = try await launchApp("Finder", bundleID: "com.apple.finder", arguments: [folder], background: background, reuse: true)
        try await Task.sleep(nanoseconds: 900_000_000)
        return Arena(pid: app.processIdentifier) { _, _ in
            var isDirectory: ObjCBool = false
            let ok = FileManager.default.fileExists(atPath: folder + "/Reports", isDirectory: &isDirectory) && isDirectory.boolValue
            let made = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            // Close the window this task opened, and nothing else.
            let finder = AXUIElementCreateApplication(app.processIdentifier)
            var windows: CFTypeRef?
            AXUIElementCopyAttributeValue(finder, kAXWindowsAttribute as CFString, &windows)
            for window in (windows as? [AXUIElement]) ?? [] {
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                guard (title as? String) == URL(fileURLWithPath: folder).lastPathComponent else { continue }
                var close: CFTypeRef?
                AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &close)
                if let close { AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) }
            }
            try? FileManager.default.removeItem(atPath: folder)
            return (ok, ok ? "" : "the folder contains \(made)")
        }
    },
    Scenario(id: "settings-app", suite: "apps", app: "System Settings",
             prompt: "Find out which version of macOS this Mac is running (General, then About) and tell me the version number. Change nothing.",
             probes: "navigating a real settings app and reading a value back", answers: true) { background in
        let app = try await launchApp("System Settings", bundleID: "com.apple.systempreferences", background: background)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let wanted = "\(version.majorVersion).\(version.minorVersion)"
        return Arena(pid: app.processIdentifier) { _, outcome in
            quit(app)
            let ok = said(outcome).contains(wanted)
            return (ok, ok ? "" : "expected \(wanted) in \"\(said(outcome).prefix(80))\"")
        }
    },
    Scenario(id: "dictionary", suite: "apps", app: "Dictionary",
             prompt: "Look up the word serendipity in this dictionary and tell me its part of speech.",
             probes: "a search field and a long page of text to read", answers: true) { background in
        let app = try await launchApp("Dictionary", bundleID: "com.apple.Dictionary", background: background)
        return Arena(pid: app.processIdentifier) { _, outcome in
            quit(app)
            let ok = said(outcome).lowercased().contains("noun")
            return (ok, ok ? "" : "expected \"noun\" in \"\(said(outcome).prefix(80))\"")
        }
    },
]

let allScenarios: [Scenario] = benchTasks.map(hangarScenario) + appScenarios + browserScenarios + miniwobScenarios

// MARK: - Modes

/// Each mode adds one idea to the one before it, so the difference between
/// neighbouring rows is what that idea is worth.
struct BenchMode {
    var id: String
    var title: String
    var usesModel: Bool
    /// A screenshot-and-click agent has to own the screen: its clicks and
    /// keys only land in the frontmost window. Running it behind another
    /// app would handicap the baseline, so it always runs in front.
    var needsFront = false
    var configure: (inout PilotConfig) -> Void

    static let all: [BenchMode] = [
        BenchMode(id: "classic", title: "Screenshot only, one action per reply, fixed 1 s wait", usesModel: true, needsFront: true) {
            $0.showTree = false; $0.imagePolicy = .always; $0.maxActionsPerTurn = 1
            $0.fixedSleep = 1.0; $0.useDiffs = false; $0.streamExecution = false; $0.useExpect = false
        },
        BenchMode(id: "tree", title: "+ screen as text instead of pixels", usesModel: true) {
            $0.maxActionsPerTurn = 1; $0.fixedSleep = 1.0; $0.useDiffs = false; $0.streamExecution = false; $0.useExpect = false
        },
        BenchMode(id: "settle", title: "+ wait only until the screen is still", usesModel: true) {
            $0.maxActionsPerTurn = 1; $0.useDiffs = false; $0.streamExecution = false; $0.useExpect = false
        },
        BenchMode(id: "batch", title: "+ many actions per reply, run as they stream", usesModel: true) {
            $0.useDiffs = false; $0.useExpect = false
        },
        BenchMode(id: "diff", title: "+ send only what changed", usesModel: true) { $0.useExpect = false },
        BenchMode(id: "wingsuit", title: "+ finish in the same reply, checked locally (full wingsuit)", usesModel: true) { _ in },
        BenchMode(id: "replay", title: "Saved recipe, no model", usesModel: false) { _ in },
        BenchMode(id: "script", title: "Reference script, no model (harness check)", usesModel: false) { _ in },
    ]
}

struct BenchRecord: Codable {
    var suite: String
    var app: String
    var task: String
    var mode: String
    var model: String
    var run: Int
    var success: Bool
    var why: String
    var outcome: String
    var source: String
    var wallMs: Double
    var turns: Int
    var actions: Int
    var approvals: Int
    var input: Int
    var cachedInput: Int
    var output: Int
    var costUSD: Double?
    var firstActionMs: Double?
    var phases: [String: Double]
    var steps: [String]
}

struct BenchFile: Codable {
    var startedAt: String
    var machine: String
    var os: String
    var background: Bool
    var models: [String]
    var prices: [String: ModelPrice]
    var tasks: [[String: String]]
    var modes: [[String: String]]
    var records: [BenchRecord]
}

func machineName() -> String {
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var buffer = [CChar](repeating: 0, count: size)
    sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
    return String(cString: buffer)
}

func runOne(
    task: Scenario, mode: BenchMode, planner: Planner?, decider: Decider?, recipe: Recipe?,
    background: Bool, run: Int, prices: PriceTable
) async throws -> (BenchRecord, Recipe?) {
    let background = background && !task.front && !mode.needsFront
    // A locked screen has no windows to operate. Wait for the person
    // rather than record failures that say nothing about the agent.
    if Permissions.screenLocked {
        out("  (the screen is locked; waiting for it to be unlocked)")
        while Permissions.screenLocked { try await Task.sleep(nanoseconds: 5_000_000_000) }
        try await Task.sleep(nanoseconds: 5_000_000_000)
    }
    // The model session starts while the app launches, as it does in the
    // app when the command bar opens. Every mode gets the same head start.
    planner?.warm(system: Prompt.system)
    let arena = try await task.open(background)
    let env = MacEnvironment(target: arena.pid, background: background)
    var ready = false
    for _ in 0..<80 {
        if let seen = try? await env.observe(image: .never), !seen.elements.isEmpty, task.ready?(seen) ?? true { ready = true; break }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    guard ready else {
        _ = arena.finish(nil, .failed("no window"))
        throw WingsuitError("\(task.app) did not show a readable window")
    }
    _ = await env.start()
    // A background app hands focus back just after it launches. Starting
    // while that is still happening makes the first action race it.
    if background {
        _ = await waitUntil(3) { Frontmost.pid() != arena.pid }
    }
    try await Task.sleep(nanoseconds: 400_000_000)

    var config = PilotConfig()
    config.useFastPath = false
    config.maxTurns = task.maxTurns ?? 25
    // Published benchmarks expect an agent that works alone.
    config.unattended = task.suite == "real" || task.suite.hasPrefix("miniwob")
    mode.configure(&config)
    config.recipeFallback = false
    let pilot = Pilot(env: env, planner: planner ?? OraclePlanner(script: []), gate: Gate(decider: decider), config: config)
    var approvals = 0
    pilot.confirm = { _, _ in approvals += 1; return true }
    // No single run may hold up the benchmark: stop it after five minutes.
    let deadline = Task {
        try? await Task.sleep(nanoseconds: UInt64((task.maxSeconds ?? 300) * 1_000_000_000))
        if !Task.isCancelled { pilot.interrupt.stop() }
    }
    let result = await pilot.run(task: task.prompt, recipe: recipe)
    deadline.cancel()
    try await Task.sleep(nanoseconds: 250_000_000)
    let final = try? await env.observe(image: .never)
    await env.screen.stop()

    let lockedDuring = Permissions.screenLocked
    var (ok, why) = arena.finish(final, result.outcome)
    if lockedDuring { ok = false; why = "the screen locked during this run; discard it" }
    let usage = pilot.trace.usage
    var phases: [String: Double] = [:]
    for row in pilot.trace.totals() { phases[row.name] = row.ms }
    let outcome: String
    switch result.outcome {
    case .done(let s): outcome = "done: \(s)"
    case .asked(let s): outcome = "asked: \(s)"
    case .stopped: outcome = "stopped"
    case .failed(let s): outcome = "failed: \(s)"
    }
    let name = mode.usesModel ? (planner?.name ?? "none") : "none"
    let record = BenchRecord(
        suite: task.suite, app: task.app, task: task.id, mode: mode.id, model: name, run: run, success: ok, why: why,
        outcome: outcome, source: result.source, wallMs: result.wallMs, turns: result.turns, actions: result.actions,
        approvals: approvals, input: usage.input, cachedInput: usage.cachedInput, output: usage.output,
        costUSD: mode.usesModel ? prices.cost(model: name, usage: usage) : 0,
        firstActionMs: pilot.trace.spans.first { $0.name == "first-action" }?.ms,
        phases: phases, steps: pilot.journal.map { "\($0.line)  ->  \($0.result)" })
    var learned: Recipe?
    if ok, mode.usesModel, !task.answers {
        let candidate = Recipe(task: task.prompt, app: task.app, journal: pilot.journal, recordedWith: name)
        if candidate.isReplayable { learned = candidate }
    }
    return (record, learned)
}

func bench(_ args: [String]) async -> Int32 {
    let background = !args.contains("--foreground")
    let runs = option("--runs", in: args).flatMap(Int.init) ?? 1
    let wantedTasks = option("--tasks", in: args)?.split(separator: ",").map(String.init)
    let suite = option("--suite", in: args) ?? "all"
    // REAL's tasks are read from its checkout, so only when asked for.
    let known = allScenarios + (suite.split(separator: ",").contains("real") ? realScenarios() : [])
    let tasks = known.filter { (wantedTasks?.contains($0.id) ?? true) && ((suite == "all" && !$0.suite.hasPrefix("miniwob")) || suite.split(separator: ",").contains(Substring($0.suite))) }
    let modelSpecs = option("--models", in: args)?.split(separator: ",").map(String.init) ?? []
    // A fresh planner per run: some planners hold a session open.
    var planners: [() -> Planner] = []
    for spec in modelSpecs {
        do { _ = try ModelConfig.planner(spec: spec) } catch { out("error: \(error)"); return 1 }
        planners.append { try! ModelConfig.planner(spec: spec) }
    }
    if planners.isEmpty, (try? ModelConfig.planner()) != nil { planners = [{ try! ModelConfig.planner() }] }
    let defaultModes = planners.isEmpty ? "script" : "classic,tree,settle,batch,diff,wingsuit,replay"
    let wantedModes = (option("--modes", in: args) ?? defaultModes).split(separator: ",").map(String.init)
    let modes = BenchMode.all.filter { wantedModes.contains($0.id) }
    let prices = PriceTable.load()
    let decider = ModelConfig.decider()
    if planners.isEmpty, modes.contains(where: \.usesModel) {
        out("error: these modes need a model. Set a key (see `wingsuit doctor`) or pass --modes script."); return 1
    }

    var records: [BenchRecord] = []
    var recipes: [String: Recipe] = [:]
    let started = ISO8601DateFormatter().string(from: Date())
    let path = option("--out", in: args) ?? "bench/results/latest.json"
    func save() {
        let file = BenchFile(
            startedAt: started, machine: machineName(),
            os: ProcessInfo.processInfo.operatingSystemVersionString, background: background,
            models: planners.map { $0().name }, prices: prices.models,
            tasks: tasks.map { ["id": $0.id, "suite": $0.suite, "app": $0.app, "prompt": $0.prompt, "probes": $0.probes] },
            modes: modes.map { ["id": $0.id, "title": $0.title] }, records: records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(file).write(to: url)
    }

    let modelRuns: [(() -> Planner)?] = planners.isEmpty ? [nil] : planners
    out("task          mode       model                     ok   time    turns  in-tok  out-tok  cost")
    for task in tasks {
        for mode in modes {
            for makePlanner in (mode.usesModel ? modelRuns : [nil]) {
                for run in 1...runs {
                    let planner = makePlanner?()
                    var recipe: Recipe?
                    if mode.id == "script" {
                        if task.script.isEmpty { continue }
                        recipe = scriptRecipe(task: task.prompt, lines: task.script)
                    }
                    if mode.id == "replay" {
                        guard let saved = recipes[task.id] else { continue }
                        recipe = saved
                    }
                    do {
                        var (record, learned) = try await runOne(
                            task: task, mode: mode, planner: planner, decider: decider, recipe: recipe,
                            background: background, run: run, prices: prices)
                        // A run the lock screen cut short says nothing about
                        // the agent. Do it again once the screen is back.
                        while record.why.hasPrefix("the screen locked") {
                            (record, learned) = try await runOne(
                                task: task, mode: mode, planner: makePlanner?(), decider: decider, recipe: recipe,
                                background: background, run: run, prices: prices)
                        }
                        records.append(record)
                        save()
                        if let learned, recipes[task.id] == nil || mode.id == "wingsuit" { recipes[task.id] = learned }
                        let cost = record.costUSD.map { String(format: "$%.4f", $0) } ?? "n/a"
                        out(String(format: "%@ %@ %@ %@ %6.1fs  %5d  %6d  %7d  %@%@",
                                   task.id.padding(toLength: 13, withPad: " ", startingAt: 0),
                                   mode.id.padding(toLength: 10, withPad: " ", startingAt: 0),
                                   record.model.padding(toLength: 25, withPad: " ", startingAt: 0),
                                   record.success ? "yes " : "NO  ", record.wallMs / 1000, record.turns,
                                   record.input, record.output, cost,
                                   record.success ? "" : "   (\(record.why); \(record.outcome))"))
                    } catch {
                        out("\(task.id) \(mode.id): could not run: \(error)")
                    }
                }
            }
        }
    }

    save()
    out("\nwrote \(path)")

    out("\nmode       model                     passed   median time   median cost")
    for mode in modes {
        for name in Set(records.filter { $0.mode == mode.id }.map(\.model)).sorted() {
            let rows = records.filter { $0.mode == mode.id && $0.model == name }
            let passed = rows.filter(\.success)
            let times = passed.map(\.wallMs).sorted()
            let costs = passed.compactMap(\.costUSD).sorted()
            out(String(format: "%@ %@ %3d/%-3d   %8.1fs   %@",
                       mode.id.padding(toLength: 10, withPad: " ", startingAt: 0),
                       name.padding(toLength: 25, withPad: " ", startingAt: 0), passed.count, rows.count,
                       (times.isEmpty ? 0 : times[times.count / 2]) / 1000,
                       costs.isEmpty ? "n/a" : String(format: "$%.4f", costs[costs.count / 2])))
        }
    }
    return records.allSatisfy(\.success) ? 0 : 1
}
