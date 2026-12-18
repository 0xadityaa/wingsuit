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
        script: [],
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

// MARK: - Running Hangar

final class HangarRun {
    let process = Process()
    let statePath: String
    var pid: pid_t { process.processIdentifier }

    init(scene: String, background: Bool) throws {
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("hangar")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw WingsuitError("hangar is not built next to wingsuit. Run `swift build` first.")
        }
        statePath = NSTemporaryDirectory() + "hangar-\(UUID().uuidString).json"
        process.executableURL = binary
        process.arguments = ["--scene", scene, "--state", statePath] + (background ? ["--background"] : [])
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
    }

    /// Wait until the window is readable through accessibility.
    func ready(_ env: MacEnvironment) async -> Bool {
        for _ in 0..<60 {
            if let seen = try? await env.observe(image: .never), !seen.elements.isEmpty, !seen.window.isEmpty { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func state() -> [String: String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return parsed
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
        try? FileManager.default.removeItem(atPath: statePath)
    }
}

// MARK: - Modes

/// Each mode adds one idea to the one before it, so the difference between
/// neighbouring rows is what that idea is worth.
struct BenchMode {
    var id: String
    var title: String
    var usesModel: Bool
    var configure: (inout PilotConfig) -> Void

    static let all: [BenchMode] = [
        BenchMode(id: "classic", title: "Screenshot only, one action per reply, fixed 1 s wait", usesModel: true) {
            $0.showTree = false; $0.imagePolicy = .always; $0.maxActionsPerTurn = 1
            $0.fixedSleep = 1.0; $0.useDiffs = false; $0.streamExecution = false
        },
        BenchMode(id: "tree", title: "+ screen as text instead of pixels", usesModel: true) {
            $0.maxActionsPerTurn = 1; $0.fixedSleep = 1.0; $0.useDiffs = false; $0.streamExecution = false
        },
        BenchMode(id: "settle", title: "+ wait only until the screen is still", usesModel: true) {
            $0.maxActionsPerTurn = 1; $0.useDiffs = false; $0.streamExecution = false
        },
        BenchMode(id: "batch", title: "+ many actions per reply, run as they stream", usesModel: true) {
            $0.useDiffs = false
        },
        BenchMode(id: "wingsuit", title: "+ send only what changed (full wingsuit)", usesModel: true) { _ in },
        BenchMode(id: "replay", title: "Saved recipe, no model", usesModel: false) { _ in },
        BenchMode(id: "script", title: "Reference script, no model (harness check)", usesModel: false) { _ in },
    ]
}

struct BenchRecord: Codable {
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
    task: BenchTask, mode: BenchMode, planner: Planner?, decider: Decider?, recipe: Recipe?,
    background: Bool, run: Int, prices: PriceTable
) async throws -> (BenchRecord, Recipe?) {
    let hangar = try HangarRun(scene: task.id, background: background)
    defer { hangar.stop() }
    let env = MacEnvironment(target: hangar.pid, background: background)
    guard await hangar.ready(env) else { throw WingsuitError("hangar did not show a window") }
    _ = await env.start()
    try await Task.sleep(nanoseconds: 300_000_000)

    var config = PilotConfig()
    config.useFastPath = false
    config.maxTurns = 25
    mode.configure(&config)
    config.recipeFallback = false
    let pilot = Pilot(env: env, planner: planner ?? OraclePlanner(script: []), gate: Gate(decider: decider), config: config)
    var approvals = 0
    pilot.confirm = { _, _ in approvals += 1; return true }
    let result = await pilot.run(task: task.prompt, recipe: recipe)
    if let dump = ProcessInfo.processInfo.environment["WINGSUIT_DUMP_FRAME"] {
        env.screen.focus = nil
        try? env.screen.jpeg()?.write(to: URL(fileURLWithPath: dump))
    }
    await env.screen.stop()
    try await Task.sleep(nanoseconds: 200_000_000)

    let (ok, why) = task.grade(hangar.state())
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
        task: task.id, mode: mode.id, model: name, run: run, success: ok, why: why, outcome: outcome,
        source: result.source, wallMs: result.wallMs, turns: result.turns, actions: result.actions,
        approvals: approvals, input: usage.input, cachedInput: usage.cachedInput, output: usage.output,
        costUSD: mode.usesModel ? prices.cost(model: name, usage: usage) : 0,
        firstActionMs: pilot.trace.spans.first { $0.name == "first-action" }?.ms,
        phases: phases, steps: pilot.journal.map { "\($0.line)  ->  \($0.result)" })
    var learned: Recipe?
    if ok, mode.usesModel {
        let candidate = Recipe(task: task.prompt, app: "hangar", journal: pilot.journal, recordedWith: name)
        if candidate.isReplayable { learned = candidate }
    }
    return (record, learned)
}

func bench(_ args: [String]) async -> Int32 {
    let background = !args.contains("--foreground")
    let runs = option("--runs", in: args).flatMap(Int.init) ?? 1
    let wantedTasks = option("--tasks", in: args)?.split(separator: ",").map(String.init)
    let tasks = benchTasks.filter { wantedTasks?.contains($0.id) ?? true }
    let modelSpecs = option("--models", in: args)?.split(separator: ",").map(String.init) ?? []
    var planners: [Planner] = []
    do {
        for spec in modelSpecs { planners.append(try ModelConfig.planner(spec: spec)) }
        if planners.isEmpty, let fallback = try? ModelConfig.planner() { planners = [fallback] }
    } catch {
        out("error: \(error)"); return 1
    }
    let defaultModes = planners.isEmpty ? "script" : "classic,tree,settle,batch,wingsuit,replay"
    let wantedModes = (option("--modes", in: args) ?? defaultModes).split(separator: ",").map(String.init)
    let modes = BenchMode.all.filter { wantedModes.contains($0.id) }
    let prices = PriceTable.load()
    let decider = ModelConfig.decider()
    if planners.isEmpty, modes.contains(where: \.usesModel) {
        out("error: these modes need a model. Set a key (see `wingsuit doctor`) or pass --modes script."); return 1
    }

    var records: [BenchRecord] = []
    var recipes: [String: Recipe] = [:]
    let modelRuns: [Planner?] = planners.isEmpty ? [nil] : planners
    out("task          mode       model                     ok   time    turns  in-tok  out-tok  cost")
    for task in tasks {
        for mode in modes {
            for planner in (mode.usesModel ? modelRuns : [nil]) {
                for run in 1...runs {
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
                        let (record, learned) = try await runOne(
                            task: task, mode: mode, planner: planner, decider: decider, recipe: recipe,
                            background: background, run: run, prices: prices)
                        records.append(record)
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

    let file = BenchFile(
        startedAt: ISO8601DateFormatter().string(from: Date()), machine: machineName(),
        os: ProcessInfo.processInfo.operatingSystemVersionString, background: background,
        models: planners.map(\.name), prices: prices.models,
        tasks: tasks.map { ["id": $0.id, "prompt": $0.prompt, "probes": $0.probes] },
        modes: modes.map { ["id": $0.id, "title": $0.title] }, records: records)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let path = option("--out", in: args) ?? "bench/results/latest.json"
    do {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(file).write(to: url)
        out("\nwrote \(path)")
    } catch {
        out("could not write \(path): \(error)")
    }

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
