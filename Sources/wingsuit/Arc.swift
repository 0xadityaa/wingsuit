import AppKit
import WingsuitCore
import WingsuitModels

// ARC-AGI-3 as an environment.
//
// ARC-AGI-3 is a set of small grid games with no instructions. The agent has
// to work out what each game wants by acting, and is scored on how few
// actions it needs compared with people playing for the first time.
//
// It is not a computer-use test: there are no apps, and time does not count,
// only actions. What it shares with the rest of wingsuit is the loop. The
// same Pilot that presses buttons in Safari plays these games; only the
// body (this file) and the instructions differ. The games and the scoring
// come from the official toolkit, through bench/arc/bridge.py.

final class ArcBridge {
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private var buffer = Data()

    init(directory: URL) throws {
        let python = directory.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            throw WingsuitError("""
                the ARC-AGI toolkit is not installed. Run:
                  cd bench/arc && uv venv .venv --python 3.12 && uv pip install --python .venv/bin/python arc-agi
                """)
        }
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = python
        process.arguments = [directory.appendingPathComponent("bridge.py").path]
        process.currentDirectoryURL = directory
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    deinit { process.terminate() }

    func send(_ message: [String: Any]) throws -> [String: Any] {
        input.write(try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                guard line.hasPrefix("@@") else { continue }
                let object = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(2).utf8)) as? [String: Any]) ?? [:]
                if let error = object["error"] as? String { throw WingsuitError(error) }
                return object
            }
            let chunk = output.availableData
            if chunk.isEmpty { throw WingsuitError("the ARC bridge stopped") }
            buffer.append(chunk)
        }
    }
}

struct ArcFrame {
    var grid: [[UInt8]]
    var state: String
    var levels: Int
    var winLevels: Int
    var available: [Int]

    init(_ object: [String: Any]) {
        let rows = object["grid"] as? [String] ?? []
        grid = rows.map { $0.utf8.map { UInt8(String(UnicodeScalar($0)), radix: 16) ?? 0 } }
        state = object["state"] as? String ?? ""
        levels = object["levels"] as? Int ?? 0
        winLevels = object["win_levels"] as? Int ?? 0
        available = object["available"] as? [Int] ?? []
    }

    /// Cells that differ from another frame, and the box around them.
    func changes(from other: ArcFrame) -> (count: Int, box: String) {
        var count = 0, minX = 99, minY = 99, maxX = -1, maxY = -1
        for (y, row) in grid.enumerated() where y < other.grid.count {
            for (x, value) in row.enumerated() where x < other.grid[y].count && value != other.grid[y][x] {
                count += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return (count, count == 0 ? "" : "x \(minX)–\(maxX), y \(minY)–\(maxY)")
    }

    /// Connected shapes of one colour, which is how a person would describe
    /// the board: "a 4×4 orange block at x 20, y 32".
    func objects(limit: Int = 45) -> [String] {
        guard !grid.isEmpty else { return [] }
        let height = grid.count, width = grid[0].count
        var counts = [Int](repeating: 0, count: 16)
        for row in grid { for value in row { counts[Int(value)] += 1 } }
        let background = UInt8(counts.firstIndex(of: counts.max() ?? 0) ?? 0)
        var seen = [[Bool]](repeating: [Bool](repeating: false, count: width), count: height)
        var found: [(size: Int, text: String)] = []
        for y in 0..<height {
            for x in 0..<width where !seen[y][x] && grid[y][x] != background {
                let colour = grid[y][x]
                var stack = [(x, y)], size = 0, minX = x, maxX = x, minY = y, maxY = y
                seen[y][x] = true
                while let (cx, cy) = stack.popLast() {
                    size += 1; minX = min(minX, cx); maxX = max(maxX, cx); minY = min(minY, cy); maxY = max(maxY, cy)
                    for (nx, ny) in [(cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)]
                    where nx >= 0 && ny >= 0 && nx < width && ny < height && !seen[ny][nx] && grid[ny][nx] == colour {
                        seen[ny][nx] = true
                        stack.append((nx, ny))
                    }
                }
                let w = maxX - minX + 1, h = maxY - minY + 1
                let shape = size == w * h ? "\(w)×\(h) block" : "\(size)-cell shape in a \(w)×\(h) box"
                found.append((size, "colour \(String(colour, radix: 16)): \(shape) at x \(minX)–\(maxX), y \(minY)–\(maxY)"))
            }
        }
        let shown = found.sorted { $0.size > $1.size }.prefix(limit).map(\.text)
        return ["background is colour \(String(background, radix: 16))"] + shown
            + (found.count > limit ? ["(\(found.count - limit) smaller shapes not listed)"] : [])
    }

    static let palette: [(CGFloat, CGFloat, CGFloat)] = [
        (1, 1, 1), (0.8, 0.8, 0.8), (0.6, 0.6, 0.6), (0.4, 0.4, 0.4), (0.2, 0.2, 0.2), (0, 0, 0), (0.9, 0.23, 0.64), (1, 0.48, 0.8),
        (0.98, 0.24, 0.19), (0.12, 0.58, 1), (0.53, 0.85, 0.95), (1, 0.86, 0), (1, 0.52, 0.11), (0.57, 0.07, 0.19), (0.31, 0.8, 0.19),
        (0.64, 0.34, 0.84),
    ]

    /// The board as a picture, 8 pixels per cell, for models that see.
    func jpeg(scale: Int = 8) -> Data? {
        guard !grid.isEmpty else { return nil }
        let height = grid.count, width = grid[0].count
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale, bitsPerSample: 8,
                                         samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: width * scale * 3, bitsPerPixel: 24), let data = rep.bitmapData else { return nil }
        for y in 0..<height * scale {
            for x in 0..<width * scale {
                let (r, g, b) = Self.palette[Int(grid[y / scale][x / scale]) % 16]
                let offset = (y * width * scale + x) * 3
                data[offset] = UInt8(r * 255); data[offset + 1] = UInt8(g * 255); data[offset + 2] = UInt8(b * 255)
            }
        }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }
}

final class ArcEnvironment: Environment {
    let bridge: ArcBridge
    let game: String
    private(set) var frame: ArcFrame
    private var previous: ArcFrame?
    private(set) var actions = 0
    private var changedLast = false
    let budget: Int
    let sendImage: Bool

    init(bridge: ArcBridge, game: String, budget: Int, sendImage: Bool) throws {
        self.bridge = bridge; self.game = game; self.budget = budget; self.sendImage = sendImage
        frame = ArcFrame(try bridge.send(["cmd": "open", "game": game]))
    }

    var finished: Bool { frame.state == "WIN" || actions >= budget }

    static let names = [1: "up", 2: "down", 3: "left", 4: "right", 5: "space", 6: "click @x,y", 7: "undo"]

    func observe(image: ImagePolicy) async throws -> Observation {
        var lines: [String] = []
        lines.append("state: \(frame.state) | levels completed: \(frame.levels) of \(frame.winLevels) | actions used: \(actions) of \(budget)")
        lines.append("available now: " + frame.available.compactMap { Self.names[$0] }.joined(separator: ", "))
        if frame.state == "GAME_OVER" { lines.append("The game is over for this level. `key r` restarts the level.") }
        if finished { lines.append("Nothing more can be done in this game. Write `done`.") }
        lines.append("Shapes on the board:")
        lines += frame.objects().map { "  " + $0 }
        lines.append("The board, one character per cell (64 columns x, 64 rows y, top-left is x 0, y 0):")
        lines += frame.grid.map { row in String(row.map { Character(String($0, radix: 16)) }) }
        var observation = Observation(app: "ARC-AGI-3", window: game, elements: [],
                                      image: image == .never || !sendImage ? nil : frame.jpeg(), imageScale: 1.0 / 8.0)
        observation.raw = lines.joined(separator: "\n")
        return observation
    }

    func perform(_ action: Action, in observation: Observation) async throws -> String {
        if finished { throw WingsuitError("this game is finished; write done") }
        var message: [String: Any] = ["cmd": "act"]
        switch action {
        case .key(let combo):
            switch combo {
            case "up", "w": message["id"] = 1
            case "down", "s": message["id"] = 2
            case "left", "a": message["id"] = 3
            case "right", "d": message["id"] = 4
            case "space", "return", "enter": message["id"] = 5
            case "cmd+z", "z", "undo": message["id"] = 7
            case "r", "reset": message = ["cmd": "reset"]
            default: throw WingsuitError("no such key in this game; use up, down, left, right, space, z (undo) or r (restart level)")
            }
        case .click(.point(let x, let y), _, _):
            // Points are given in board cells; the picture is 8 pixels per cell.
            message["id"] = 6; message["x"] = Int(x.rounded()); message["y"] = Int(y.rounded())
            guard (0...63).contains(message["x"] as! Int), (0...63).contains(message["y"] as! Int) else {
                throw WingsuitError("click coordinates are board cells, 0 to 63")
            }
        case .wait, .look, .say, .ask, .done, .expect:
            return "ok"
        default:
            throw WingsuitError("that action does not exist in this game")
        }
        if let id = message["id"] as? Int, !frame.available.contains(id) {
            throw WingsuitError("that action is not available right now; available: " + frame.available.compactMap { Self.names[$0] }.joined(separator: ", "))
        }
        let before = frame
        let next = ArcFrame(try bridge.send(message))
        if message["cmd"] as? String == "act" { actions += 1 }
        previous = before
        frame = next
        let (count, box) = next.changes(from: before)
        changedLast = count > 0
        if next.levels > before.levels { return "LEVEL COMPLETE: \(next.levels) of \(next.winLevels) done; a new level has started" }
        if next.state == "GAME_OVER" { return "GAME OVER on this level (\(count) cells changed)" }
        if next.state == "WIN" { return "YOU WON THE GAME" }
        return count == 0 ? "nothing changed" : "\(count) cells changed, within \(box)"
    }

    func settle(timeout: Double, quick: Bool) async -> SettleResult { SettleResult(changed: changedLast, waited: 0) }
}

let arcSystemPrompt = """
    You are playing a game you have never seen. There are no instructions: you find out what the \
    game wants by trying things and watching what changes. The game has several levels. You are \
    scored on how FEW actions you need, compared with people playing for the first time, so \
    explore deliberately and do not repeat an action that did nothing.

    Each turn you are shown the board: a 64 by 64 grid, one character per cell, where each \
    character 0 to f is a colour. Above it is a list of the shapes on the board, and the result \
    of each action you took ("12 cells changed, within x 20–24, y 30–34"). x counts columns from \
    the left, y counts rows from the top.

    You act by writing lines, one action per line. They run in order as you write them:
      key up | key down | key left | key right     the four directional actions
      key space                                    the "interact" action
      click @x,y                                   click the cell in column x, row y
      key z                                        undo the last action
      key r                                        restart the current level (use sparingly)
      done "…"                                     stop playing (only when told nothing more can be done)
    Only the actions listed as "available now" exist in this game.

    A line starting with # is a note to yourself. Notes stay in the conversation, so use them: \
    write down what each action seems to do, what you think the goal is, and what you will try \
    next. Keep them short. Work like a scientist: one hypothesis, the cheapest action that tests \
    it, then look. Once you understand a mechanic, write several actions in one reply. When a \
    level completes, the next one usually uses the same rules with a harder layout.
    """

func arc(_ args: [String]) async -> Int32 {
    let directory = URL(fileURLWithPath: option("--toolkit", in: args) ?? "bench/arc")
    let spec = option("--model", in: args) ?? ProcessInfo.processInfo.environment["WINGSUIT_MODEL"] ?? "claude-cli:haiku"
    let budget = option("--actions", in: args).flatMap(Int.init) ?? 120
    let maxTurns = option("--turns", in: args).flatMap(Int.init) ?? 40
    let sendImage = !args.contains("--no-image")
    do {
        let lister = try ArcBridge(directory: directory)
        let all = (try lister.send(["cmd": "games"])["games"] as? [String] ?? []).sorted()
        let wanted = option("--games", in: args)?.split(separator: ",").map(String.init)
        let games = wanted.map { names in all.filter { id in names.contains { id.hasPrefix($0) } } } ?? all
        if args.contains("--list") { out(all.joined(separator: "\n")); return 0 }
        out("ARC-AGI-3 public games, model \(spec), at most \(budget) actions and \(maxTurns) model turns per game")
        out("game            levels   actions   turns   score     time     cost")
        var results: [[String: Any]] = []
        for game in games {
            // One bridge per game, so each game gets its own scorecard.
            let bridge = try ArcBridge(directory: directory)
            let env = try ArcEnvironment(bridge: bridge, game: game, budget: budget, sendImage: sendImage)
            let planner = try ModelConfig.planner(spec: spec)
            planner.warm(system: arcSystemPrompt)
            var config = PilotConfig()
            config.systemPrompt = arcSystemPrompt
            config.useFastPath = false
            config.useExpect = false
            config.useDiffs = false
            config.maxTurns = maxTurns
            config.maxActionsPerTurn = 10
            config.imagePolicy = sendImage ? .always : .never
            config.humanQuietSeconds = 0
            let pilot = Pilot(env: env, planner: planner, config: config)
            pilot.confirm = { _, _ in true }
            if args.contains("--verbose") {
                pilot.onEvent = { event in
                    switch event {
                    case .turn(let n): out("  turn \(n)")
                    case .note(let note): out("    # \(note)")
                    case .action(let action): out("    \(action.line)")
                    case .result(let note): out("      -> \(note)")
                    default: break
                    }
                }
            }
            let result = await pilot.run(task: "Play this game. Complete as many levels as you can in as few actions as possible.")
            let card = (try? bridge.send(["cmd": "score"])["scorecard"] as? [String: Any]) ?? [:]
            let environment = (card["environments"] as? [[String: Any]])?.first ?? [:]
            let score = (environment["score"] as? Double) ?? (card["score"] as? Double) ?? 0
            let cost = PriceTable.load().cost(model: planner.name, usage: pilot.trace.usage)
            out(String(format: "%@ %d/%d      %4d     %3d    %5.1f%%   %5.0fs   %@",
                       game.padding(toLength: 15, withPad: " ", startingAt: 0), env.frame.levels, env.frame.winLevels,
                       env.actions, result.turns, score, result.wallMs / 1000, cost.map { String(format: "$%.3f", $0) } ?? "n/a"))
            results.append(["game": game, "levels": env.frame.levels, "win_levels": env.frame.winLevels, "actions": env.actions,
                            "turns": result.turns, "score": score, "seconds": result.wallMs / 1000, "cost": cost ?? 0,
                            "state": env.frame.state, "input_tokens": pilot.trace.usage.input, "output_tokens": pilot.trace.usage.output,
                            "scorecard": environment])
            let summary: [String: Any] = ["model": planner.name, "action_budget": budget, "turn_budget": maxTurns, "image": sendImage,
                                          "games": results, "note": "Public games, official toolkit running locally. Not verified by ARC Prize."]
            let path = option("--out", in: args) ?? "bench/results/arc-agi-3.json"
            if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
                try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
        let scores = results.compactMap { $0["score"] as? Double }
        let levels = results.compactMap { $0["levels"] as? Int }.reduce(0, +)
        let total = results.compactMap { $0["win_levels"] as? Int }.reduce(0, +)
        out(String(format: "\n%d games: mean score %.2f%%, %d of %d levels completed. Unverified; public games only.",
                   results.count, scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count), levels, total))
        return 0
    } catch {
        out("error: \(error)")
        return 1
    }
}
