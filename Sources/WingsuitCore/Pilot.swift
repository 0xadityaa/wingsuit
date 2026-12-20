import Foundation

public struct PilotConfig: Sendable {
    public var maxTurns = 30
    /// Nobody is there to answer a question (a scheduled or benchmark run).
    /// The model is told so, and an `ask` is answered with "decide yourself".
    public var unattended = false
    /// How many actions one model reply may run before the agent looks again.
    /// 1 reproduces the classic "one action per screenshot" loop.
    public var maxActionsPerTurn = 12
    public var imagePolicy: ImagePolicy = .auto
    public var settleTimeout = 1.5
    /// How long the person must be idle before the agent resumes.
    public var humanQuietSeconds = 1.0
    public var useFastPath = true
    /// Send only what changed after the first turn. Off = the whole tree every turn.
    public var useDiffs = true
    /// Run each line as it arrives. Off = wait for the whole reply first.
    public var streamExecution = true
    /// Sleep this long after every action instead of watching the screen settle.
    public var fixedSleep: Double?
    /// Off = the model gets a screenshot and no element list (the classic loop).
    public var showTree = true
    /// Tell the model it may finish in the same reply by writing an
    /// `expect` the agent checks locally, instead of spending a turn to look.
    public var useExpect = true
    /// Replace the Mac-operating instructions, for environments that are
    /// not a Mac (see `wingsuit arc`).
    public var systemPrompt: String?
    /// When a saved recipe stops fitting the screen, let the model finish the job.
    public var recipeFallback = true
    public init() {}
}

public enum RunOutcome: Equatable, Sendable {
    case done(String)
    case asked(String)
    case stopped
    case failed(String)
}

public enum PilotEvent: Sendable {
    case turn(Int)
    case observed(elements: Int, image: Bool, ms: Double)
    case note(String)
    case action(Action)
    case result(String)
    case confirm(Action, String)
    case blocked(Action, String)
    case paused
    case resumed
    case said(String)
}

public struct RunResult: Sendable {
    public var outcome: RunOutcome
    public var turns: Int
    public var actions: Int
    public var wallMs: Double
    /// "model", "recipe", "recipe+model" or "rule".
    public var source = "model"
}

/// One line of the flight recorder: what the agent did, to what, whether the
/// gate let it, and how it went. The audit log and saved recipes are both
/// built from these.
public struct JournalEntry: Codable, Sendable {
    public var turn: Int
    public var line: String
    public var role: String?
    public var label: String?
    public var key: String?
    public var app: String
    /// "allow", "confirm: reason" or "block: reason".
    public var verdict: String
    public var approved: Bool?
    public var result: String
    public var ok: Bool
    public var atMs: Double
    public var ms: Double
    public var source: String
    /// The action carried text for a password field; the line is redacted.
    public var secret: Bool? = nil
}

/// The loop. One turn is:
///
///     observe -> model starts streaming -> for each finished line:
///         check it still makes sense -> gate -> act -> wait for the screen to settle
///
/// The three ideas that make it fast all live in this file:
///   1. Lines run as they arrive, so acting overlaps with the model writing.
///   2. One reply can carry many actions, so most model round trips disappear.
///   3. Between actions the screen is re-read locally (no model) to check the
///      next line still has its target. Only a real surprise costs a new turn.
public final class Pilot {
    public let env: Environment
    public let planner: Planner
    public var gate: Gate
    public let trace: Trace
    public let interrupt: Interrupt
    public var config: PilotConfig
    public var onEvent: (PilotEvent) -> Void = { _ in }
    /// Called for actions the gate wants approved. Return true to proceed.
    public var confirm: (Action, String) async -> Bool = { _, _ in false }
    public private(set) var journal: [JournalEntry] = []
    public var onJournal: (JournalEntry) -> Void = { _ in }

    public init(
        env: Environment, planner: Planner, gate: Gate = Gate(), trace: Trace = Trace(),
        interrupt: Interrupt = Interrupt(), config: PilotConfig = PilotConfig()
    ) {
        self.env = env; self.planner = planner; self.gate = gate; self.trace = trace
        self.interrupt = interrupt; self.config = config
    }

    private var asksAnswered = 0

    struct TurnState {
        var task: String
        /// The freshest local view of the screen. Starts as what the model saw.
        var current: Observation
        var modalAtStart: Bool
        /// The screen changed since `current` was read.
        var dirty = false
        var consumed = ""
        var ran = 0
        var results: [String] = []
        var outcome: RunOutcome?
        var wantImage = false
        var sawAction = false
        var planStart: Double
        var cap = Int.max
        var source = "model"
        /// The last line did not run, or ran and failed.
        var failed = false
        /// The previous action changed the screen.
        var typeAfterChange = false
        /// Text that was on screen when the turn began. An `expect` only
        /// counts text that was not already there.
        var baseline: Set<String> = []
        /// The last action has not been followed by a full settle yet.
        var needsFullSettle = false
        var lastNote = ""
    }

    /// What may be shown or stored for an action: text going into a
    /// password field is never written to the screen, the log or a recipe.
    static func shown(_ action: Action, in observation: Observation) -> Action {
        switch action {
        case .fill(let id, _) where observation.element(id)?.secure == true: return .fill(id, "•••")
        case .type where observation.focused?.secure == true: return .type("•••")
        default: return action
        }
    }

    private func log(_ s: TurnState, _ action: Action, verdict: String, approved: Bool?, result: String, ok: Bool, from start: Double) {
        // Typing and keys have no target of their own: remember what had
        // focus, so a replay can refuse to type anywhere else.
        let element = action.elementID.flatMap { s.current.element($0) } ?? (action.isBlind ? s.current.focused : nil)
        let shown = Self.shown(action, in: s.current)
        let entry = JournalEntry(
            turn: trace.turn, line: shown.line, role: element?.role, label: element?.label, key: element?.key,
            app: s.current.app, verdict: verdict, approved: approved, result: result, ok: ok,
            atMs: start, ms: trace.now() - start, source: s.source, secret: shown != action)
        journal.append(entry)
        onJournal(entry)
    }

    /// Run a task. With a recipe, its recorded steps are replayed first with
    /// no model at all; the model takes over only if a step no longer fits.
    public func run(task: String, recipe: Recipe? = nil) async -> RunResult {
        asksAnswered = 0
        let start = trace.now()
        var actionsRun = 0
        var turns = 0
        var source = "model"
        func finish(_ outcome: RunOutcome) -> RunResult {
            RunResult(outcome: outcome, turns: turns, actions: actionsRun, wallMs: trace.now() - start, source: source)
        }
        var preface = ""

        if let recipe, !recipe.steps.isEmpty {
            source = "recipe"
            trace.turn = 0
            guard var current = try? await env.observe(image: .never) else {
                return finish(.failed("could not read the screen"))
            }
            var state = TurnState(task: task, current: current, modalAtStart: current.hasModal, planStart: trace.now())
            state.source = "recipe"
            state.baseline = Self.texts(current)
            var completed: [String] = []
            var broke: String?
            for recorded in recipe.steps {
                await waitForHuman()
                if interrupt.isStopped { return finish(.stopped) }
                guard var action = ActionParser.parse(recorded.line) else { continue }
                if action.elementID != nil {
                    if state.dirty {
                        let recheck = trace.now()
                        if let fresh = try? await env.observe(image: .never) { state.current = fresh }
                        trace.record("recheck", from: recheck)
                        state.dirty = false
                    }
                    // Wait for the element the way a person would: it may
                    // still be sliding in.
                    var waited = 0
                    while recorded.resolve(in: state.current) == nil, waited < 10 {
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        if let fresh = try? await env.observe(image: .never) { state.current = fresh }
                        waited += 1
                    }
                    if waited > 0 { trace.recordDuration("wait-for", ms: Double(waited) * 120) }
                    current = state.current
                    guard let match = recorded.resolve(in: current) else {
                        broke = "\"\(recorded.label ?? recorded.line)\" was not on screen"
                        break
                    }
                    action = action.retargeted(to: match.id)
                } else if action.isBlind, let wanted = recorded.key {
                    // The recording typed into a particular field. Type
                    // only if that same field has focus now.
                    var waited = 0
                    while waited < 10 {
                        if state.dirty || waited > 0, let fresh = try? await env.observe(image: .never) { state.current = fresh; state.dirty = false }
                        if state.current.focused?.key == wanted { break }
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        waited += 1
                    }
                    guard state.current.focused?.key == wanted else {
                        broke = "the field the recording typed into does not have focus"
                        break
                    }
                }
                state.modalAtStart = state.current.hasModal
                state.failed = false
                _ = await step(action.line, &state)
                if let outcome = state.outcome { actionsRun += state.ran; return finish(outcome) }
                if state.failed { broke = state.results.last ?? "a step failed"; break }
                completed.append(recorded.line)
            }
            actionsRun += state.ran
            guard let broke else { return finish(.done("Replayed \(completed.count) saved steps")) }
            guard config.recipeFallback else { return finish(.failed("recipe stopped fitting: \(broke)")) }
            // The screen no longer matches the recording. Hand over to the model.
            source = "recipe+model"
            onEvent(.note("saved recipe stopped fitting (\(broke)); switching to the model"))
            preface = completed.isEmpty ? "" :
                "\n\nSome steps were already carried out before you took over. Check the screen below and do only what is still missing."
        }

        // Fast path: no model at all for commands a rule can settle.
        if config.useFastPath, let actions = FastPath.match(task) {
            let blank = Observation(app: "", window: "", elements: [])
            var failed = false
            for action in actions {
                if case .done(let summary) = action {
                    return finish(.done(summary))
                }
                do {
                    if interrupt.isStopped { return finish(.stopped) }
                    onEvent(.action(action))
                    let began = trace.now()
                    _ = try await trace.measure("act", note: action.line) { try await env.perform(action, in: blank) }
                    actionsRun += 1
                    // Rule-driven actions are logged like any other.
                    let entry = JournalEntry(turn: 0, line: action.line, role: nil, label: nil, key: nil, app: "", verdict: "allow",
                                             approved: nil, result: "opened", ok: true, atMs: began, ms: trace.now() - began, source: "rule")
                    journal.append(entry)
                    onJournal(entry)
                } catch {
                    failed = true
                    break
                }
            }
            if !failed { source = "rule"; return finish(.done("")) }
            // The rule guessed wrong ("open the pod bay doors"). Let the model handle it.
        }

        var messages: [ChatMessage] = []
        var previous: Observation?
        var results: [String] = []
        var wantImage = false
        var emptyTurns = 0

        for turn in 1...max(config.maxTurns, 1) {
            turns = turn
            trace.turn = turn
            onEvent(.turn(turn))
            if interrupt.isStopped { return finish(.stopped) }
            await waitForHuman()
            if interrupt.isStopped { return finish(.stopped) }

            // 1. Observe.
            let policy: ImagePolicy = wantImage || !config.showTree ? .always : config.imagePolicy
            wantImage = false
            let observeStart = trace.now()
            let obs: Observation
            do {
                obs = try await env.observe(image: policy)
            } catch {
                return finish(.failed("could not read the screen: \(error)"))
            }
            trace.record("observe", from: observeStart, note: obs.image == nil ? "tree" : "tree+image")
            onEvent(.observed(elements: obs.elements.count, image: obs.image != nil, ms: trace.now() - observeStart))

            let text = previous.map {
                Prompt.nextTurn(results: results, previous: $0, observation: obs, diffs: config.useDiffs, tree: config.showTree)
            } ?? Prompt.firstTurn(task: task + preface + (config.unattended ? Prompt.unattended : ""), observation: obs, tree: config.showTree, expect: config.useExpect)
            // Only the newest screenshot is worth its tokens.
            if obs.image != nil { for i in messages.indices { messages[i].imageJPEG = nil } }
            messages.append(ChatMessage(role: .user, text: text, imageJPEG: obs.image))
            previous = obs

            // 2. Plan and act, interleaved.
            var state = TurnState(task: task, current: obs, modalAtStart: obs.hasModal, planStart: trace.now())
            state.cap = config.maxActionsPerTurn
            state.baseline = Self.texts(obs)
            var held: [String] = []
            var splitter = LineSplitter()
            var modelWait = 0.0
            do {
                var iterator = planner.stream(system: config.systemPrompt ?? Prompt.system, messages: messages).makeAsyncIterator()
                var stop = false
                while !stop {
                    let waitStart = trace.now()
                    guard let chunk = try await iterator.next() else { break }
                    modelWait += trace.now() - waitStart
                    switch chunk {
                    case .usage(let usage):
                        trace.add(usage)
                    case .text(let piece):
                        for line in splitter.feed(piece) {
                            if !config.streamExecution { held.append(line); continue }
                            if await step(line, &state) { stop = true; break }
                        }
                    }
                }
                // Leaving this scope drops the iterator, which cancels the
                // request: tokens the agent will not use are never generated.
                if let rest = splitter.flush(), !stop {
                    if config.streamExecution { _ = await step(rest, &state) } else { held.append(rest) }
                }
                for line in held { if await step(line, &state) { break } }
            } catch {
                return finish(.failed("model error: \(error)"))
            }
            trace.recordDuration("model", ms: modelWait)
            actionsRun += state.ran
            messages.append(ChatMessage(role: .assistant, text: state.consumed.isEmpty ? "# (nothing)" : state.consumed))

            if let outcome = state.outcome { return finish(outcome) }
            // The model is about to look. Make sure the screen has finished
            // reacting to the last action, or it will plan against a view
            // that is already out of date.
            if state.needsFullSettle, config.fixedSleep == nil {
                let start = trace.now()
                _ = await env.settle(timeout: config.settleTimeout, quick: false)
                trace.record("settle", from: start)
            }
            results = state.results
            wantImage = state.wantImage
            if state.ran == 0 && state.results.isEmpty {
                emptyTurns += 1
                if emptyTurns >= 2 { return finish(.failed("the model produced no usable actions twice in a row")) }
                results = ["No action lines were found in your reply. Reply with action lines only."]
            } else {
                emptyTurns = 0
            }
        }
        return finish(.failed("ran out of turns (\(config.maxTurns))"))
    }

    /// Handle one line from the model. Returns true when the turn should end.
    private func step(_ line: String, _ s: inout TurnState) async -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return false }
        s.consumed += trimmed + "\n"
        if trimmed.hasPrefix("#") {
            onEvent(.note(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            return false
        }
        guard let action = ActionParser.parse(trimmed) else { return false }
        if !s.sawAction {
            s.sawAction = true
            trace.record("first-action", from: s.planStart)
        }

        // The person always outranks the agent.
        if interrupt.isStopped { s.outcome = .stopped; return true }
        if interrupt.humanActive(within: config.humanQuietSeconds) {
            s.results.append("\(action.line) -> not run: the person took control of the computer")
            s.failed = true
            return true
        }

        switch action {
        case .done(let summary):
            onEvent(.action(action)); s.outcome = .done(summary); return true
        case .ask(let question):
            if config.unattended, asksAnswered < 2 {
                asksAnswered += 1
                s.results.append("\(action.line) -> nobody is available to answer. Make the most reasonable choice yourself, carry the task through to the end, and say what you assumed in `done`.")
                return true
            }
            onEvent(.action(action)); s.outcome = .asked(question); return true
        case .say(let message):
            onEvent(.said(message)); return false
        case .expect(let wanted):
            // Any of several phrasings may be given: "Saved|Sent".
            let options = wanted.lowercased().split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let start = trace.now()
            var seen = false
            for attempt in 0..<10 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
                if attempt > 0 || s.dirty, let fresh = try? await env.observe(image: .never) { s.current = fresh; s.dirty = false }
                seen = s.current.elements.contains { element in
                    // What the agent typed into a field is not evidence of
                    // anything: only text the app itself shows counts.
                    let editable = ["textfield", "textarea", "combobox"].contains(element.role)
                    return (editable ? [element.label] : [element.label, element.value ?? ""]).contains { text in
                        let lowered = text.lowercased()
                        return !lowered.isEmpty && !s.baseline.contains(lowered) && options.contains { lowered.contains($0) }
                    }
                }
                if seen { break }
            }
            trace.record("expect", from: start)
            log(s, action, verdict: "allow", approved: nil, result: seen ? "seen" : "not seen", ok: seen, from: start)
            if seen { s.results.append("\(action.line) -> seen"); return false }
            s.results.append("\(action.line) -> not on screen after 1 s; look at the screen below before going on")
            s.failed = true
            return true
        case .look:
            s.wantImage = true
            s.results.append("look -> screenshot attached below")
            return true
        default:
            break
        }

        // Re-read the screen locally if an earlier action in this batch changed it.
        if s.dirty, action.elementID != nil || action.isBlind {
            let start = trace.now()
            if let fresh = try? await env.observe(image: .never) { s.current = fresh }
            trace.record("recheck", from: start)
            s.dirty = false
        }
        // Typing right after something changed the screen (a new row being
        // named, a dialog opening): wait for a text field to take focus, or
        // the first characters land nowhere.
        if case .type = action, s.typeAfterChange {
            let start = trace.now()
            var tries = 0
            while !["textfield", "textarea", "combobox"].contains(s.current.focused?.role ?? ""), tries < 8 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                if let fresh = try? await env.observe(image: .never) { s.current = fresh }
                tries += 1
            }
            if tries > 0 { trace.record("wait-for", from: start) }
        }
        s.typeAfterChange = false
        if let id = action.elementID, s.current.element(id) == nil {
            // One more look before giving up: the tree may be mid-update.
            try? await Task.sleep(nanoseconds: 150_000_000)
            if let fresh = try? await env.observe(image: .never) { s.current = fresh }
        }
        if let id = action.elementID, s.current.element(id) == nil {
            s.results.append("\(action.line) -> not run: element \(id) is no longer on screen")
            s.failed = true
            return true
        }
        if action.isBlind, s.current.hasModal, !s.modalAtStart {
            s.results.append("\(action.line) -> not run: a dialog appeared")
            s.failed = true
            return true
        }

        let gateStart = trace.now()
        let verdict = await gate.review(action, s.current, task: s.task, meaning: env.meaning(of: action))
        trace.record("gate", from: gateStart)
        var verdictText = "allow"
        var approval: Bool?
        switch verdict {
        case .allow:
            break
        case .block(let reason):
            onEvent(.blocked(action, reason))
            s.results.append("\(action.line) -> blocked: \(reason)")
            log(s, action, verdict: "block: \(reason)", approved: nil, result: "blocked", ok: false, from: gateStart)
            s.failed = true
            return true
        case .confirm(let reason):
            onEvent(.confirm(Self.shown(action, in: s.current), reason))
            verdictText = "confirm: \(reason)"
            let start = trace.now()
            let approved = await confirm(action, reason)
            trace.record("approval", from: start)
            approval = approved
            if !approved {
                s.results.append("\(action.line) -> not run: the person declined this step")
                log(s, action, verdict: verdictText, approved: false, result: "declined", ok: false, from: gateStart)
                s.failed = true
                return true
            }
        }

        // The person may have stopped the run while the gate or the
        // approval was pending.
        if interrupt.isStopped { s.outcome = .stopped; return true }
        onEvent(.action(Self.shown(action, in: s.current)))
        let actStart = trace.now()
        do {
            let note = try await env.perform(action, in: s.current)
            trace.record("act", from: actStart, note: action.line)
            s.results.append("\(action.line) -> \(note)")
            s.lastNote = note
            onEvent(.result(note))
            log(s, action, verdict: verdictText, approved: approval, result: note, ok: true, from: actStart)
            s.ran += 1
        } catch {
            trace.record("act", from: actStart, note: action.line)
            s.results.append("\(action.line) -> failed: \(error)")
            onEvent(.result("failed: \(error)"))
            log(s, action, verdict: verdictText, approved: approval, result: "failed: \(error)", ok: false, from: actStart)
            s.failed = true
            return true
        }

        if case .wait = action { return s.ran >= s.cap }
        // Menu commands and shortcuts often finish after they return.
        switch action {
        case .menu, .key: s.typeAfterChange = true; s.dirty = true
        default: break
        }
        let settleStart = trace.now()
        if let fixed = config.fixedSleep {
            try? await Task.sleep(nanoseconds: UInt64(fixed * 1_000_000_000))
            s.dirty = true
        } else if s.lastNote == "typed" {
            // The field was read back and shows the text: there is nothing
            // left to wait for.
            s.needsFullSettle = false
        } else {
            let settled = await env.settle(timeout: config.settleTimeout, quick: true)
            if settled.changed { s.dirty = true; s.typeAfterChange = true }
            s.needsFullSettle = true
        }
        trace.record("settle", from: settleStart)
        return s.ran >= s.cap
    }

    static func texts(_ observation: Observation) -> Set<String> {
        var all: Set<String> = []
        for element in observation.elements {
            if !element.label.isEmpty { all.insert(element.label.lowercased()) }
            if let value = element.value, !value.isEmpty { all.insert(value.lowercased()) }
        }
        return all
    }

    private func waitForHuman() async {
        var paused = false
        while interrupt.humanActive(within: config.humanQuietSeconds), !interrupt.isStopped {
            if !paused { onEvent(.paused); paused = true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if paused { onEvent(.resumed) }
    }
}

extension Trace {
    /// Record time that was accumulated in pieces (waiting on the model
    /// between lines) rather than in one continuous stretch.
    public func recordDuration(_ name: String, ms: Double) {
        record(name, from: now() - ms)
    }
}
