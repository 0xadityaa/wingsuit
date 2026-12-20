import AppKit
import WingsuitCore
import WingsuitMac

// MiniWoB++ (Farama Foundation, MIT): small web tasks whose pages score
// themselves. The 125 tasks are the set BrowserGym registers, and the
// episode settings follow BrowserGym: a seeded problem and no practical
// time limit (the pages' own 10 s limit suits scripted agents, not ones
// that wait on a model). Differences from BrowserGym, stated wherever the
// results are shown: the agent drives a real Safari or Chrome from outside
// through accessibility, and reads the instruction off the page as a
// person would, rather than being handed it.
//
// The pages are not bundled. The first run clones them into
// ~/.wingsuit/bench, or set WINGSUIT_MINIWOB to an existing checkout.

let miniwobTasks: [String] = """
    ascending-numbers bisect-angle book-flight book-flight-nodelay buy-ticket choose-date choose-date-easy choose-date-medium
    choose-date-nodelay choose-list circle-center click-button click-button-sequence click-checkboxes click-checkboxes-large click-checkboxes-soft
    click-checkboxes-transfer click-collapsible click-collapsible-2 click-collapsible-2-nodelay click-collapsible-nodelay click-color click-dialog click-dialog-2
    click-link click-menu click-menu-2 click-option click-pie click-pie-nodelay click-scroll-list click-shades
    click-shape click-tab click-tab-2 click-tab-2-easy click-tab-2-hard click-tab-2-medium click-test click-test-2
    click-test-transfer click-widget copy-paste copy-paste-2 count-shape count-sides daily-calendar drag-box
    drag-circle drag-cube drag-items drag-items-grid drag-shapes drag-shapes-2 drag-single-shape drag-sort-numbers
    draw-circle draw-line email-inbox email-inbox-delete email-inbox-forward email-inbox-forward-nl email-inbox-forward-nl-turk email-inbox-important
    email-inbox-nl-turk email-inbox-noscroll email-inbox-reply email-inbox-star-reply enter-date enter-password enter-text enter-text-2
    enter-text-dynamic enter-time find-greatest find-midpoint find-word focus-text focus-text-2 form-sequence
    form-sequence-2 form-sequence-3 generate-number grid-coordinate guess-number highlight-text highlight-text-2 hot-cold
    identify-shape login-user login-user-popup multi-layouts multi-orderings navigate-tree number-checkboxes odd-or-even
    order-food phone-book read-table read-table-2 resize-textarea right-angle scroll-text scroll-text-2
    search-engine sign-agreement simple-algebra simple-arithmetic social-media social-media-all social-media-some stock-market
    terminal text-editor text-transform tic-tac-toe unicode-test use-autocomplete use-autocomplete-nodelay use-colorwheel
    use-colorwheel-2 use-slider use-slider-2 use-spinner visual-addition
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)

enum Miniwob {
    static let repository = "https://github.com/Farama-Foundation/miniwob-plusplus"
    nonisolated(unsafe) static var seeds: [String: Int] = [:]
    nonisolated(unsafe) static var prepared: String?

    /// The folder holding the task pages, copied once per
    /// process so the checkout itself is never modified.
    static func html() throws -> String {
        if let prepared { return prepared }
        var checkout = ProcessInfo.processInfo.environment["WINGSUIT_MINIWOB"] ?? NSHomeDirectory() + "/.wingsuit/bench/miniwob-plusplus"
        if !FileManager.default.fileExists(atPath: checkout + "/miniwob/html/core/core.js") {
            checkout = NSHomeDirectory() + "/.wingsuit/bench/miniwob-plusplus"
            try FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/.wingsuit/bench", withIntermediateDirectories: true)
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["clone", "--quiet", "--depth", "1", repository, checkout]
            try git.run()
            while git.isRunning { usleep(100_000) }
            guard FileManager.default.fileExists(atPath: checkout + "/miniwob/html/core/core.js") else {
                throw WingsuitError("skipped: could not fetch MiniWoB++ from \(repository)")
            }
        }
        let copy = NSTemporaryDirectory() + "wingsuit-miniwob-\(UUID().uuidString.prefix(6))"
        try FileManager.default.copyItem(atPath: checkout + "/miniwob/html", toPath: copy)
        prepared = copy
        return copy
    }

    /// Added to a task page: start the seeded episode at once, keep the first
    /// result, and stop the page from starting another problem. The result
    /// goes into the window title as one of two random words, so the model
    /// reading the title cannot tell a pass from a fail.
    static func harness(seed: Int, pass: String, fail: String) -> String {
        """
        <script>
        window.addEventListener('load', function () {
          var finished = false, end = core.endEpisode;
          core.endEpisode = function (reward, proportional, reason) {
            if (finished) return;
            end.call(core, reward, proportional, reason);
            if (!WOB_DONE_GLOBAL) return;
            finished = true;
            document.title = 'Episode finished ' + (WOB_RAW_REWARD_GLOBAL > 0 ? '\(pass)' : '\(fail)');
            core.cover_div.innerHTML = 'Episode finished';
            core.cover_div.onclick = null;
            core.cover_div.style.display = 'block';
            core.startEpisode = function () {};
          };
          Math.seedrandom(\(seed));
          core.EPISODE_MAX_TIME = 1000000;
          core.startEpisodeReal();
        });
        </script>
        """
    }
}

func miniwobScenario(_ task: String, browser: String) -> Scenario {
    let isChrome = browser == "Chrome"
    return Scenario(
        id: (isChrome ? "" : "safari-") + task, suite: isChrome ? "miniwob" : "miniwob-safari", app: "MiniWoB++ in \(browser)",
        prompt: "This page shows a small task. The instruction is the first line of text on the page. Carry it out. "
            + "When the page says \"Episode finished\", stop: the attempt is over and cannot be retried.",
        probes: "MiniWoB++ task \(task)",
        front: isChrome,
        ready: { observation in observation.elements.count > 1 && !observation.elements.contains { $0.label == "START" } },
        // These are tasks of a few actions. An attempt that has not finished
        // in 12 model turns or 90 seconds is counted as failed.
        maxTurns: 12, maxSeconds: 90
    ) { background in
        let html = try Miniwob.html()
        let seed = Miniwob.seeds[browser + task, default: 0]
        Miniwob.seeds[browser + task] = seed + 1
        let pass = UUID().uuidString.prefix(8).lowercased(), fail = UUID().uuidString.prefix(8).lowercased()
        let source = try String(contentsOfFile: "\(html)/miniwob/\(task).html", encoding: .utf8)
        guard let head = source.range(of: "</head>") else { throw WingsuitError("skipped: \(task).html has no head") }
        let page = "\(html)/miniwob/\(task).run.html"
        try source.replacingCharacters(in: head, with: Miniwob.harness(seed: seed, pass: String(pass), fail: String(fail)) + "</head>")
            .write(toFile: page, atomically: true, encoding: .utf8)
        let profile = NSTemporaryDirectory() + "wingsuit-web-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)
        let (pid, stop) = try await openBrowser(browser, page: "file://" + page, profile: profile, background: background)
        return Arena(pid: pid) { final, _ in
            let title = final?.window ?? ""
            stop()
            try? FileManager.default.removeItem(atPath: profile)
            try? FileManager.default.removeItem(atPath: page)
            if title.contains(pass) { return (true, "") }
            return (false, title.contains(fail) ? "the page scored the attempt as wrong (seed \(seed))" : "the episode did not finish (seed \(seed))")
        }
    }
}

let miniwobScenarios: [Scenario] = ["Chrome", "Safari"].flatMap { browser in miniwobTasks.map { miniwobScenario($0, browser: browser) } }
