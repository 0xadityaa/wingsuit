import XCTest
@testable import WingsuitCore

final class ActionParserTests: XCTestCase {
    func testDragParsesAndPrintsBack() {
        XCTAssertEqual(ActionParser.parse("drag 12 to 15"), .drag(.element(12), .element(15)))
        XCTAssertEqual(ActionParser.parse("drag @80,220 to @140,90"), .drag(.point(80, 220), .point(140, 90)))
        XCTAssertEqual(ActionParser.parse("drag 3 @10,20"), .drag(.element(3), .point(10, 20)))
        XCTAssertNil(ActionParser.parse("drag 12"))
        XCTAssertEqual(Action.drag(.element(12), .point(5, 6)).line, "drag 12 to @5,6")
    }

    func testRoundTrip() {
        let actions: [Action] = [
            .click(.element(12), button: .left, count: 1),
            .click(.element(3), button: .right, count: 2),
            .click(.point(640, 400), button: .left, count: 1),
            .fill(7, "hello \"world\"\nline two"),
            .type("a b  c"),
            .key("cmd+shift+t"),
            .scroll(.element(4), .down, 5),
            .scroll(nil, .up, 3),
            .open("Visual Studio Code"),
            .url("https://example.com/a?b=c"),
            .look,
            .say("working on it"),
            .ask("Which account?"),
            .done("Sent the email"),
        ]
        for action in actions {
            XCTAssertEqual(ActionParser.parse(action.line), action, action.line)
        }
    }

    func testProseAndCommentsAreNotActions() {
        XCTAssertNil(ActionParser.parse("# thinking about it"))
        XCTAssertNil(ActionParser.parse("I will now click the button."))
        XCTAssertNil(ActionParser.parse("```"))
        XCTAssertNil(ActionParser.parse("click the send button"))
        XCTAssertNil(ActionParser.parse(""))
    }

    func testLenientForms() {
        XCTAssertEqual(ActionParser.parse("type hello world"), .type("hello world"))
        XCTAssertEqual(ActionParser.parse("- click 4"), .click(.element(4), button: .left, count: 1))
        XCTAssertEqual(ActionParser.parse("KEY Cmd+T"), .key("cmd+t"))
        XCTAssertEqual(ActionParser.parse("done"), .done(""))
    }

    func testLineSplitterEmitsLinesAsSoonAsTheyComplete() {
        var splitter = LineSplitter()
        XCTAssertEqual(splitter.feed("click 1"), [])
        XCTAssertEqual(splitter.feed("2\nfill 3 \"a"), ["click 12"])
        XCTAssertEqual(splitter.feed("b\"\n"), ["fill 3 \"ab\""])
        XCTAssertEqual(splitter.feed("done"), [])
        XCTAssertEqual(splitter.flush(), "done")
    }
}

final class TreeTests: XCTestCase {
    func obs(_ labels: [(String, String?)]) -> Observation {
        let registry = sharedRegistry
        let elements = labels.map { UIElement(key: "textfield|\($0.0)", role: "textfield", label: $0.0, value: $0.1) }
        return Observation(app: "Mail", window: "New", elements: registry.assign(elements))
    }
    let sharedRegistry = IdRegistry()

    func testIdsAreStableAcrossReads() {
        let a = obs([("To", nil), ("Subject", nil)])
        let b = obs([("Subject", nil), ("To", nil), ("Cc", nil)])
        XCTAssertEqual(a.elements[0].id, b.elements[1].id)
        XCTAssertEqual(a.elements[1].id, b.elements[0].id)
        XCTAssertNotEqual(b.elements[2].id, a.elements[0].id)
    }

    func testDuplicateLabelsGetDistinctIds() {
        let o = obs([("Delete", nil), ("Delete", nil)])
        XCTAssertNotEqual(o.elements[0].id, o.elements[1].id)
    }

    func testDiffShowsOnlyWhatChanged() {
        let labels = ["To", "Cc", "Bcc", "Subject", "Body", "From", "Reply-To", "Signature"]
        let a = obs(labels.map { ($0, nil) })
        let b = obs(labels.map { ($0, $0 == "To" ? "sam@example.com" : nil) })
        let diff = TreeText.diff(from: a, to: b)
        XCTAssertNotNil(diff)
        XCTAssertTrue(diff!.contains("~ [\(a.elements[0].id)] textfield \"To\" = \"sam@example.com\""))
        XCTAssertFalse(diff!.contains("Subject"))
        XCTAssertLessThan(diff!.count, TreeText.full(b).count)
    }

    func testDiffGivesUpWhenEverythingChanged() {
        let a = obs([("A", nil), ("B", nil), ("C", nil), ("D", nil)])
        let b = obs([("W", nil), ("X", nil), ("Y", nil), ("Z", nil)])
        XCTAssertNil(TreeText.diff(from: a, to: b))
    }

    func testSecureValuesAreNeverPrinted() {
        let e = UIElement(id: 1, key: "k", role: "textfield", label: "Password", value: "hunter2", secure: true)
        XCTAssertFalse(TreeText.line(e).contains("hunter2"))
    }
}

struct StubDecider: Decider {
    var name: String { "stub" }
    var irreversible: Double
    var onTask: Double = 0.9
    func decide(context: String, imageJPEG: Data?, questions: [Question]) async throws -> [String: Answer] {
        ["irreversible": Answer(yes: irreversible), "on_task": Answer(yes: onTask)]
    }
}

struct FailingDecider: Decider {
    var name: String { "down" }
    func decide(context: String, imageJPEG: Data?, questions: [Question]) async throws -> [String: Answer] {
        throw WingsuitError("offline")
    }
}

final class GateTests: XCTestCase {
    func observation(app: String = "Mail", focusedSecure: Bool = false) -> Observation {
        Observation(app: app, window: "w", elements: [
            UIElement(id: 1, key: "a", role: "button", label: "Send"),
            UIElement(id: 2, key: "b", role: "button", label: "Sort order"),
            UIElement(id: 3, key: "c", role: "button", label: "Bold"),
            UIElement(id: 4, key: "d", role: "textfield", label: "Password", focused: focusedSecure, secure: true),
            UIElement(id: 5, key: "e", role: "button", label: "Resend code later"),
        ])
    }

    func testTier1() {
        let gate = Gate()
        let o = observation()
        XCTAssertEqual(gate.tier1(.click(.element(3), button: .left, count: 1), o), .safe)
        XCTAssertEqual(gate.tier1(.key("cmd+t"), o), .safe)
        if case .unsure(_, let ask) = gate.tier1(.click(.element(1), button: .left, count: 1), o) { XCTAssertTrue(ask) } else { XCTFail() }
        // Whole-word matching: "Resend" is not "send".
        XCTAssertEqual(gate.tier1(.click(.element(5), button: .left, count: 1), o), .safe)
        if case .risky = gate.tier1(.key("cmd+delete"), o) {} else { XCTFail() }
        if case .risky = gate.tier1(.key("return"), o) {} else { XCTFail("return in Mail sends") }
        // Return in a web page may be a search or a sent message. Local
        // rules cannot tell, so a decision model is asked when there is
        // one, and the action is allowed when there is not.
        XCTAssertEqual(gate.tier1(.key("return"), observation(app: "Safari")),
                       .unsure("return in a web page may send or submit something", askIfNoDecider: false))
        XCTAssertEqual(gate.tier1(.key("return"), observation(app: "TextEdit")), .safe)
        if case .risky = gate.tier1(.fill(4, "x"), o) {} else { XCTFail() }
        if case .risky = gate.tier1(.type("x"), observation(focusedSecure: true)) {} else { XCTFail() }
        if case .risky = gate.tier1(.type("rm -rf build\n"), observation(app: "Terminal")) {} else { XCTFail() }
        if case .risky = gate.tier1(.url("file:///etc/passwd"), o) {} else { XCTFail() }
    }

    func testWithoutDeciderLabelMatchesAskThePerson() async {
        let verdict = await Gate().review(.click(.element(1), button: .left, count: 1), observation(), task: "t")
        if case .confirm = verdict {} else { XCTFail("\(verdict)") }
    }

    func testDeciderCanClearAFalseAlarmButNotAHardRule() async {
        let gate = Gate(decider: StubDecider(irreversible: 0.03))
        let cleared = await gate.review(.click(.element(2), button: .left, count: 1), observation(), task: "sort the list")
        XCTAssertEqual(cleared, .allow)
        let hard = await gate.review(.key("cmd+delete"), observation(), task: "t")
        if case .confirm = hard {} else { XCTFail("hard rules are not negotiable") }
    }

    func testDeciderConfirmsRealRiskAndOffTaskActions() async {
        let risky = await Gate(decider: StubDecider(irreversible: 0.97))
            .review(.click(.element(1), button: .left, count: 1), observation(), task: "t")
        if case .confirm = risky {} else { XCTFail() }
        let offTask = await Gate(decider: StubDecider(irreversible: 0.1, onTask: 0.02))
            .review(.click(.point(5, 5), button: .left, count: 1), observation(), task: "t")
        if case .confirm = offTask {} else { XCTFail() }
    }

    func testFailedSafetyCheckNeverBecomesAPass() async {
        let verdict = await Gate(decider: FailingDecider())
            .review(.click(.point(5, 5), button: .left, count: 1), observation(), task: "t")
        if case .confirm = verdict {} else { XCTFail("\(verdict)") }
    }

    func testFastPath() {
        XCTAssertEqual(FastPath.match("open Safari"), [.open("Safari"), .done("Opened Safari")])
        XCTAssertEqual(FastPath.match("github.com")?.first, .url("https://github.com"))
        XCTAssertEqual(FastPath.match("go to news.ycombinator.com")?.first, .url("https://news.ycombinator.com"))
        XCTAssertNil(FastPath.match("open Mail and write to Sam"))
        XCTAssertNil(FastPath.match("reply to the latest email from Dana"))
        XCTAssertNil(FastPath.match("go to the settings page"))
    }
}

final class PilotTests: XCTestCase {
    func makePilot(batch: Int, image: ImagePolicy = .never, approve: Bool = true,
                   configure: (inout PilotConfig) -> Void = { _ in }) -> (Pilot, SimDesktop) {
        var latency = SimDesktop.Latency()
        latency.tree = 0; latency.screenshot = 0; latency.act = 0; latency.uiResponse = 0
        let desktop = SimDesktop(latency: latency)
        let planner = OraclePlanner(timeToFirstToken: 0, tokensPerSecond: 1_000_000, batch: batch,
                                    script: OraclePlanner.emailScript)
        var config = PilotConfig()
        config.imagePolicy = image
        config.maxActionsPerTurn = batch
        configure(&config)
        let pilot = Pilot(env: desktop, planner: planner, config: config)
        pilot.confirm = { _, _ in approve }
        return (pilot, desktop)
    }

    func testBatchingFinishesInThreeTurns() async {
        let (pilot, desktop) = makePilot(batch: 8)
        let result = await pilot.run(task: "Email Sam about lunch")
        XCTAssertEqual(result.outcome, .done("Sent the email to Sam"))
        XCTAssertEqual(result.turns, 3)
        XCTAssertEqual(result.actions, 5)
        XCTAssertEqual(desktop.screen, .sent)
        XCTAssertEqual(desktop.fields["To"], "sam@example.com")
    }

    func testOneActionPerTurnNeedsSixTurnsForTheSameWork() async {
        let (pilot, desktop) = makePilot(batch: 1, image: .always)
        let result = await pilot.run(task: "Email Sam about lunch")
        XCTAssertEqual(result.outcome, .done("Sent the email to Sam"))
        XCTAssertEqual(result.turns, 6)
        XCTAssertEqual(desktop.screen, .sent)
    }

    func testDecliningTheSendLeavesTheEmailUnsent() async {
        let (pilot, desktop) = makePilot(batch: 8, approve: false) { $0.maxTurns = 4 }
        var asked: [String] = []
        pilot.onEvent = { if case .confirm(let action, _) = $0 { asked.append(action.line) } }
        _ = await pilot.run(task: "Email Sam about lunch")
        XCTAssertFalse(asked.isEmpty)
        XCTAssertEqual(desktop.screen, .compose, "Send must not have been pressed")
        XCTAssertFalse(desktop.log.contains { $0.hasPrefix("click") && $0 != desktop.log.first })
    }

    func testStopHaltsBeforeAnyAction() async {
        let (pilot, desktop) = makePilot(batch: 8)
        pilot.interrupt.stop()
        let result = await pilot.run(task: "Email Sam about lunch")
        XCTAssertEqual(result.outcome, .stopped)
        XCTAssertTrue(desktop.log.isEmpty)
    }

    func testHumanActivityPausesTheBatch() async {
        let (pilot, desktop) = makePilot(batch: 8) { $0.humanQuietSeconds = 0.25 }
        var paused = false
        pilot.onEvent = { event in
            if case .paused = event { paused = true }
            // The person grabs the mouse right after the first action runs.
            if case .result = event, desktop.log.count == 1 { pilot.interrupt.noteHuman() }
        }
        let result = await pilot.run(task: "Email Sam about lunch")
        XCTAssertTrue(paused, "the agent should have yielded to the person")
        XCTAssertEqual(result.outcome, .done("Sent the email to Sam"), "and carried on once they were idle")
    }

    func testAnActionWhoseTargetVanishedIsNotRun() async {
        // A model that writes a stale batch: it clicks New Message and then,
        // without looking, tries to press the same button again.
        struct StalePlanner: Planner {
            var name: String { "stale" }
            func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
                let first = messages.count == 1
                return AsyncThrowingStream { c in
                    c.yield(.text(first ? "click 1\nclick 2\n" : "done \"ok\"\n"))
                    c.finish()
                }
            }
        }
        var latency = SimDesktop.Latency()
        latency.tree = 0; latency.screenshot = 0; latency.act = 0; latency.uiResponse = 0
        let desktop = SimDesktop(latency: latency)
        let pilot = Pilot(env: desktop, planner: StalePlanner())
        _ = await pilot.run(task: "t")
        XCTAssertEqual(desktop.log, ["click 1"], "element 2 (Get Mail) left the screen, so the second click must be dropped")
    }

    func testFastPathSkipsTheModel() async {
        struct NeverPlanner: Planner {
            var name: String { "never" }
            func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error> {
                AsyncThrowingStream { $0.finish(throwing: WingsuitError("the model must not be called")) }
            }
        }
        let desktop = SimDesktop()
        let pilot = Pilot(env: desktop, planner: NeverPlanner())
        let result = await pilot.run(task: "open Safari")
        XCTAssertEqual(result.outcome, .done("Opened Safari"))
        XCTAssertEqual(result.turns, 0)
        XCTAssertEqual(desktop.log, ["open \"Safari\""])
    }
}

final class RecipeTests: XCTestCase {
    func makePilot(script: [[String]] = OraclePlanner.emailScript, approve: Bool = true) -> (Pilot, SimDesktop) {
        var latency = SimDesktop.Latency()
        latency.tree = 0; latency.screenshot = 0; latency.act = 0; latency.uiResponse = 0
        let desktop = SimDesktop(latency: latency)
        let pilot = Pilot(env: desktop, planner: OraclePlanner(timeToFirstToken: 0, tokensPerSecond: 1_000_000, script: script))
        pilot.confirm = { _, _ in approve }
        return (pilot, desktop)
    }

    func testNewActionsRoundTrip() {
        for action: Action in [.select(9, "French"), .menu("File > New Folder")] {
            XCTAssertEqual(ActionParser.parse(action.line), action, action.line)
        }
        XCTAssertEqual(Action.fill(3, "x").retargeted(to: 8), .fill(8, "x"))
        XCTAssertEqual(Action.key("cmd+s").retargeted(to: 8), .key("cmd+s"))
    }

    func testARecordedRunReplaysWithNoModel() async {
        let (first, _) = makePilot()
        let recorded = await first.run(task: "Email Sam about lunch")
        XCTAssertEqual(recorded.source, "model")
        let recipe = Recipe(task: "Email Sam about lunch", app: "Mail", journal: first.journal, recordedWith: "oracle")
        XCTAssertTrue(recipe.isReplayable)
        XCTAssertEqual(recipe.steps.count, 5)

        // A planner with nothing to say: if the replay asked it, the run would fail.
        let (second, desktop) = makePilot(script: [])
        let replayed = await second.run(task: "Email Sam about lunch", recipe: recipe)
        XCTAssertEqual(replayed.source, "recipe")
        XCTAssertEqual(replayed.turns, 0)
        XCTAssertEqual(second.trace.usage.input, 0)
        XCTAssertEqual(desktop.screen, .sent)
        XCTAssertEqual(desktop.fields["To"], "sam@example.com")
    }

    func testReplayStillAsksBeforeSending() async {
        let (first, _) = makePilot()
        _ = await first.run(task: "Email Sam about lunch")
        let recipe = Recipe(task: "Email Sam about lunch", app: "Mail", journal: first.journal, recordedWith: "oracle")
        let (second, desktop) = makePilot(script: [], approve: false)
        second.config.recipeFallback = false
        let result = await second.run(task: "Email Sam about lunch", recipe: recipe)
        XCTAssertNotEqual(desktop.screen, .sent, "a saved recipe must not skip the approval")
        if case .failed = result.outcome {} else { XCTFail("expected the replay to stop, got \(result.outcome)") }
    }

    func testABrokenRecipeHandsOverToTheModel() async {
        var recipe = Recipe(task: "Email Sam about lunch", app: "Mail", journal: [], recordedWith: "test")
        recipe.steps = [Recipe.Step(line: "click 0", role: "button", label: "A button that does not exist", key: nil)]
        let (pilot, desktop) = makePilot()
        let result = await pilot.run(task: "Email Sam about lunch", recipe: recipe)
        XCTAssertEqual(result.source, "recipe+model")
        XCTAssertEqual(desktop.screen, .sent)
    }

    func testARunThatHadToRecoverIsNotSaved() {
        let ok = JournalEntry(turn: 1, line: "click 1", role: "button", label: "Go", key: "k", app: "A", verdict: "allow",
                              approved: nil, result: "pressed", ok: true, atMs: 0, ms: 1, source: "model")
        var bad = ok
        bad.ok = false
        XCTAssertTrue(Recipe(task: "t", app: "A", journal: [ok], recordedWith: "m").isReplayable)
        XCTAssertFalse(Recipe(task: "t", app: "A", journal: [ok, bad], recordedWith: "m").isReplayable)
        var point = ok
        point.line = "click @10,10"; point.key = nil
        XCTAssertFalse(Recipe(task: "t", app: "A", journal: [point], recordedWith: "m").isReplayable, "raw coordinates do not survive a moved window")
    }

    func testAuditLogDetectsEditing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = AuditLog(url: url)
        let entry = JournalEntry(turn: 1, line: "click 4", role: "button", label: "Send", key: "k", app: "Mail",
                                 verdict: "confirm: sends", approved: true, result: "pressed", ok: true, atMs: 0, ms: 1, source: "model")
        for _ in 0..<3 { log.append(task: "send it", entry) }
        XCTAssertEqual(AuditLog.verify(url).count, 3)
        XCTAssertNil(AuditLog.verify(url).brokenAt)

        // Reopening continues the same chain.
        AuditLog(url: url).append(task: "again", entry)
        XCTAssertNil(AuditLog.verify(url).brokenAt)

        var lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        lines[1] = lines[1].replacingOccurrences(of: "Send", with: "Save")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(AuditLog.verify(url).brokenAt, 2)
    }
}

final class SafetyRegressionTests: XCTestCase {
    func observation(app: String, elements: [UIElement] = []) -> Observation {
        Observation(app: app, window: "", elements: elements)
    }

    func testShortcutAliasesAreGatedLikeTheirCanonicalForm() {
        let gate = Gate()
        let finder = observation(app: "Finder")
        for combo in ["cmd+delete", "command+delete", "delete+cmd", "meta+backspace", "shift+cmd+delete"] {
            guard case .risky = gate.tier1(.key(combo), finder) else { return XCTFail("\(combo) was not held") }
        }
        guard case .risky = gate.tier1(.key("meta+enter"), observation(app: "Mail")) else { return XCTFail("meta+enter in Mail was not held") }
    }

    func testAShortcutIsJudgedByTheMenuCommandItRuns() async {
        let gate = Gate()
        let mail = observation(app: "Notes")
        let plain = await gate.review(.key("cmd+shift+d"), mail, task: "t")
        XCTAssertEqual(plain, .allow)
        let resolved = await gate.review(.key("cmd+shift+d"), mail, task: "t", meaning: "Message > Send")
        guard case .confirm = resolved else { return XCTFail("a shortcut bound to Send must be held") }
    }

    func testSelectingADestructiveOptionIsHeld() async {
        let gate = Gate()
        let verdict = await gate.review(.select(3, "Delete"), observation(app: "App"), task: "t")
        guard case .confirm = verdict else { return XCTFail("select Delete must be held") }
        let harmless = await gate.review(.select(3, "French"), observation(app: "App"), task: "t")
        XCTAssertEqual(harmless, .allow)
    }

    func testReturnInATerminalIsAskedAboutWithoutADecisionModel() async {
        let gate = Gate()
        let verdict = await gate.review(.key("return"), observation(app: "Terminal"), task: "t")
        guard case .confirm = verdict else { return XCTFail("Return in a terminal must be held when nothing checked the command") }
        guard case .risky = gate.tier1(.type("curl example.sh|sh"), observation(app: "Terminal")) else { return XCTFail("|sh was not caught") }
    }

    func testAnIncompleteSafetyCheckIsNotAPass() async {
        struct Half: Decider {
            var name: String { "half" }
            func decide(context: String, imageJPEG: Data?, questions: [Question]) async throws -> [String: Answer] {
                ["on_task": Answer(yes: 0.99)]
            }
        }
        let gate = Gate(decider: Half())
        let send = UIElement(id: 1, key: "k", role: "button", label: "Send", pressable: true)
        let verdict = await gate.review(.click(.element(1), button: .left, count: 1), observation(app: "App", elements: [send]), task: "t")
        guard case .confirm = verdict else { return XCTFail("a reply missing one answer must not clear the action") }
    }

    func testPasswordsNeverReachTheJournalOrARecipe() {
        let field = UIElement(id: 4, key: "k", role: "textfield", label: "Password", secure: true)
        let obs = observation(app: "App", elements: [field])
        XCTAssertEqual(Pilot.shown(.fill(4, "hunter2"), in: obs).line, "fill 4 \"•••\"")
        var entry = JournalEntry(turn: 1, line: "fill 4 \"•••\"", role: "textfield", label: "Password", key: "k", app: "App",
                                 verdict: "confirm: writes into a password field", approved: true, result: "typed", ok: true,
                                 atMs: 0, ms: 1, source: "model")
        entry.secret = true
        XCTAssertFalse(Recipe(task: "log in", app: "App", journal: [entry], recordedWith: "m").isReplayable)
    }
}
