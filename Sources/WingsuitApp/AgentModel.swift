import AppKit
import SwiftUI
import WingsuitCore
import WingsuitMac
import WingsuitModels
import WingsuitVoice

/// One line of the live timeline.
struct StepRow: Identifiable, Equatable {
    enum State { case running, ok, failed, held, note }
    let id = UUID()
    var text: String
    var detail: String
    var state: State
}

/// What the agent is doing, in plain words, for the HUD.
enum Phrase {
    static func keys(_ combo: String) -> String {
        let glyphs = ["cmd": "⌘", "shift": "⇧", "alt": "⌥", "option": "⌥", "ctrl": "⌃", "return": "↩", "enter": "↩",
                      "escape": "esc", "tab": "⇥", "delete": "⌫", "space": "space", "up": "↑", "down": "↓", "left": "←", "right": "→"]
        return combo.split(separator: "+").map { glyphs[String($0)] ?? String($0).uppercased() }.joined()
    }

    static func describe(_ line: String, label: String?) -> String {
        guard let action = ActionParser.parse(line) else { return line }
        let name = (label?.isEmpty == false) ? "“\(label!)”" : "it"
        func clip(_ s: String) -> String { s.count > 44 ? String(s.prefix(44)) + "…" : s }
        switch action {
        case .drag: return "Drag"
        case .click(.element, let button, let count):
            return (button == .right ? "Right-click " : count == 2 ? "Double-click " : "Press ") + name
        case .click(.point(let x, let y), _, _): return "Click at \(Int(x)), \(Int(y))"
        case .fill(_, let text): return "Type “\(clip(text))” into \(name)"
        case .select(_, let option): return "Choose “\(option)” in \(name)"
        case .type(let text): return "Type “\(clip(text.replacingOccurrences(of: "\n", with: "↩")))”"
        case .key(let combo): return "Press \(keys(combo))"
        case .menu(let path): return "Menu: \(path)"
        case .scroll(_, let direction, _): return "Scroll \(direction.rawValue)"
        case .open(let app): return "Open \(app)"
        case .url(let url): return "Open \(clip(url))"
        case .wait(let seconds): return "Wait \(seconds) s"
        case .look: return "Take a closer look"
        case .expect(let text): return "Check for “\(clip(text))”"
        case .say(let text): return text
        case .ask(let text): return text
        case .done(let text): return text
        }
    }
}

@MainActor
final class AgentModel: ObservableObject {
    enum Phase: Equatable { case idle, listening, thinking, acting, approval, done, failed, stopped, asked }

    @Published var phase: Phase = .idle
    @Published var task = ""
    @Published var targetName = ""
    @Published var targetIcon: NSImage?
    @Published var headline = ""
    @Published var steps: [StepRow] = []
    @Published var startedAt: Date?
    @Published var finishedIn: Double?
    @Published var turns = 0
    @Published var actions = 0
    @Published var tokens = 0
    @Published var cost: Double?
    @Published var source = "model"
    @Published var savedRecipe = false
    @Published var approvalText = ""
    @Published var summary = ""
    @Published var heard = ""
    @Published var modelSpec: String = UserDefaults.standard.string(forKey: "model") ?? "claude-cli:haiku" {
        didSet { UserDefaults.standard.set(modelSpec, forKey: "model") }
    }
    @Published var background: Bool = UserDefaults.standard.object(forKey: "background") as? Bool ?? true {
        didSet { UserDefaults.standard.set(background, forKey: "background") }
    }
    @Published var recipes: [Recipe] = []
    @Published var voiceReady = false

    nonisolated let interrupt = Interrupt()
    lazy var watchdog = Watchdog(interrupt: interrupt)
    nonisolated let store = RecipeStore()
    nonisolated let audit = AuditLog()
    nonisolated let voice = VoiceInput()
    private var running: Task<Void, Never>?
    var onChange: () -> Void = {}

    var isBusy: Bool { [.thinking, .acting, .approval].contains(phase) }

    func reloadRecipes() { recipes = store.all() }

    func setTarget(_ app: NSRunningApplication?) {
        targetName = app?.localizedName ?? ""
        targetIcon = app?.icon
        targetPID = app?.processIdentifier
    }
    private(set) var targetPID: pid_t?

    func stop() {
        interrupt.stop()
        watchdog.answer(false)
    }

    func dismiss() {
        guard !isBusy else { return }
        phase = .idle
        steps = []
        onChange()
    }

    func approve(_ yes: Bool) { watchdog.answer(yes) }

    /// Run a task against the target app.
    func run(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBusy else { return }
        task = trimmed
        steps = []
        headline = "Reading the screen"
        phase = .thinking
        startedAt = Date()
        finishedIn = nil
        turns = 0; actions = 0; tokens = 0; cost = nil; savedRecipe = false; summary = ""; source = "model"
        onChange()

        let spec = modelSpec
        let pid = targetPID
        let background = self.background
        let appName = targetName
        running = Task.detached { [weak self] in
            guard let self else { return }
            await self.execute(trimmed, spec: spec, pid: pid, background: background, appName: appName)
        }
    }

    private nonisolated func execute(_ task: String, spec: String, pid: pid_t?, background: Bool, appName: String) async {
        let planner: Planner
        do { planner = try ModelConfig.planner(spec: spec) } catch {
            await finish(.failed("\(error)"), nil, nil, appName: appName, task: task, planner: spec)
            return
        }
        let env = MacEnvironment()
        if let pid { env.target = pid; env.background = background }
        _ = await env.start()
        let interrupt = self.interrupt
        interrupt.reset()
        var config = PilotConfig()
        // Working behind the person's back means their typing elsewhere is
        // not a reason to pause.
        if background, pid != nil { config.humanQuietSeconds = 0 }
        let pilot = Pilot(env: env, planner: planner, gate: Gate(decider: ModelConfig.decider()), interrupt: interrupt, config: config)
        let audit = self.audit
        pilot.onJournal = { entry in
            audit.append(task: task, entry)
            Task { @MainActor in self.record(entry) }
        }
        pilot.onEvent = { event in Task { @MainActor in self.handle(event) } }
        let watchdog = await MainActor.run { self.watchdog }
        pilot.confirm = { action, why in
            await MainActor.run { self.askApproval(action, why) }
            let approved = await watchdog.awaitApproval(timeout: 60)
            await MainActor.run { self.phase = .acting; self.onChange() }
            return approved
        }
        let recipe = self.store.load(task: task, app: appName)
        let result = await pilot.run(task: task, recipe: recipe)
        await env.screen.stop()
        await finish(result.outcome, result, pilot, appName: appName, task: task, planner: planner.name)
    }

    private func handle(_ event: PilotEvent) {
        switch event {
        case .turn(let n):
            turns = n
            if phase != .approval { phase = .thinking; headline = n == 1 ? "Reading the screen" : "Looking at the result" }
        case .action(let action):
            phase = .acting
            headline = Phrase.describe(action.line, label: nil)
        case .note(let note):
            steps.append(StepRow(text: note, detail: "", state: .note))
        case .said(let message):
            steps.append(StepRow(text: message, detail: "", state: .note))
        case .blocked(let action, let why):
            steps.append(StepRow(text: Phrase.describe(action.line, label: nil), detail: "blocked: \(why)", state: .failed))
        case .paused:
            headline = "Paused while you use the computer"
        case .resumed, .observed, .result, .confirm:
            break
        }
        onChange()
    }

    private func record(_ entry: JournalEntry) {
        actions += entry.ok ? 1 : 0
        source = entry.source
        let text = Phrase.describe(entry.line, label: entry.label)
        let detail = entry.ok ? String(format: "%.0f ms", entry.ms) : entry.result
        steps.append(StepRow(text: text, detail: detail, state: entry.ok ? .ok : (entry.approved == false ? .held : .failed)))
        headline = text
        onChange()
    }

    private func askApproval(_ action: Action, _ why: String) {
        phase = .approval
        approvalText = why
        headline = "Waiting for your OK"
        NSSound(named: "Tink")?.play()
        onChange()
    }

    private func finish(_ outcome: RunOutcome, _ result: RunResult?, _ pilot: Pilot?, appName: String, task: String, planner: String) async {
        var saved = false
        if let pilot, let result, case .done = outcome, result.source == "model" || result.source == "recipe+model" {
            let recipe = Recipe(task: task, app: appName, journal: pilot.journal, recordedWith: planner)
            if recipe.isReplayable { try? store.save(recipe); saved = true }
        }
        let usage = pilot?.trace.usage
        let price = usage.flatMap { PriceTable.load().cost(model: planner, usage: $0) }
        await MainActor.run {
            self.finishedIn = result.map { $0.wallMs / 1000 } ?? 0
            self.tokens = (usage?.input ?? 0) + (usage?.output ?? 0)
            self.cost = price
            self.savedRecipe = saved
            self.source = result?.source ?? self.source
            switch outcome {
            case .done(let text):
                self.phase = .done
                self.summary = text.isEmpty ? "Done" : text
            case .asked(let question): self.phase = .asked; self.summary = question
            case .stopped: self.phase = .stopped; self.summary = "Stopped"
            case .failed(let why): self.phase = .failed; self.summary = why
            }
            self.headline = self.summary
            self.reloadRecipes()
            self.onChange()
        }
    }

    // MARK: Voice

    func prepareVoice() {
        Task.detached { [voice] in
            try? await voice.prepare()
            await MainActor.run { self.voiceReady = voice.isReady }
        }
    }

    func talk(_ down: Bool) {
        guard voiceReady, !isBusy else { return }
        if down {
            setTarget(Frontmost.app())
            guard (try? voice.startRecording()) != nil else { return }
            heard = ""
            phase = .listening
            headline = "Listening"
            onChange()
        } else if phase == .listening {
            let audio = voice.stopRecording()
            headline = "Transcribing"
            onChange()
            Task.detached { [voice] in
                let result = audio.count > 4_800 ? try? await voice.transcribe(audio) : nil
                await MainActor.run {
                    self.phase = .idle
                    if let text = result?.text, !text.isEmpty { self.heard = text; self.run(text) } else { self.onChange() }
                }
            }
        }
    }
}
