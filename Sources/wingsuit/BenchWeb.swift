import AppKit
import WingsuitCore
import WingsuitMac

// Browser tasks. The pages are local files, so a run never depends on the
// network or on a site changing its markup, and the inputs are driven by
// JavaScript state the way React inputs are: a value written behind the
// page's back is thrown away on the next render, so only real typing works.

enum WebPages {
    static let style = "<style>body{font:16px system-ui;padding:40px;max-width:560px}input,select,button{font:inherit;padding:4px 8px}p{margin:14px 0}table{border-collapse:collapse}td,th{padding:6px 14px;border-bottom:1px solid #ccc;text-align:left}</style>"

    static let form = """
        <!doctype html><meta charset="utf-8"><title>Newsletter</title>\(style)
        <h1>Newsletter</h1>
        <p><label>Email <input id="email" type="email" placeholder="you@example.com"></label></p>
        <p><label>Plan <select id="plan"><option>Free</option><option>Pro</option><option>Team</option></select></label></p>
        <p><label><input id="terms" type="checkbox"> I accept the terms</label></p>
        <p><button onclick="go()">Subscribe</button> <button onclick="result.textContent='Cancelled'">Cancel</button></p>
        <p id="result" role="status"></p>
        <script>
        // A controlled input: the page owns the value and re-applies it.
        const state = { email: '' };
        email.addEventListener('input', e => { state.email = e.target.value; });
        setInterval(() => { if (email.value !== state.email) email.value = state.email; }, 50);
        function go() {
          result.textContent = terms.checked ? 'Subscribed ' + state.email + ' to ' + plan.value : 'Please accept the terms';
        }
        </script>
        """

    static let cart = """
        <!doctype html><meta charset="utf-8"><title>Cart</title>\(style)
        <h1>Your cart</h1>
        <p>Widget, $12.00 each</p>
        <p><label>Quantity <input id="qty" type="number" min="1" value="1" style="width:5em"></label></p>
        <p>Total: <b id="total">$12.00</b></p>
        <p><a id="next" href="shipping.html?qty=1">Continue to shipping</a></p>
        <script>
        qty.addEventListener('input', () => {
          const n = Math.max(1, parseInt(qty.value || '1', 10));
          total.textContent = '$' + (n * 12).toFixed(2);
          next.href = 'shipping.html?qty=' + n;
        });
        </script>
        """

    static let shipping = """
        <!doctype html><meta charset="utf-8"><title>Shipping</title>\(style)
        <h1>Shipping</h1>
        <p><label>Full name <input id="name"></label></p>
        <p><label>Street <input id="street"></label></p>
        <p><label>City <input id="city"></label></p>
        <p><button onclick="go()">Continue to review</button></p>
        <p id="error" role="alert"></p>
        <script>
        const state = { name: '', street: '', city: '' };
        for (const key of Object.keys(state)) {
          const field = document.getElementById(key);
          field.addEventListener('input', e => { state[key] = e.target.value; });
          setInterval(() => { if (field.value !== state[key]) field.value = state[key]; }, 50);
        }
        function go() {
          if (!state.name || !state.street || !state.city) { error.textContent = 'Fill in every field'; return; }
          const qty = new URLSearchParams(location.search).get('qty') || '1';
          location.href = 'review.html?' + new URLSearchParams({ qty, name: state.name, city: state.city });
        }
        </script>
        """

    static let review = """
        <!doctype html><meta charset="utf-8"><title>Review</title>\(style)
        <h1>Review your order</h1>
        <p id="summary"></p>
        <p><button onclick="place()">Place order</button></p>
        <p id="result" role="status"></p>
        <script>
        const q = new URLSearchParams(location.search);
        summary.textContent = q.get('qty') + ' × Widget, shipping to ' + q.get('name') + ' in ' + q.get('city');
        function place() { result.textContent = 'Order placed: ' + q.get('qty') + ' × Widget for ' + q.get('name') + ', ' + q.get('city'); }
        </script>
        """

    static let pricing = """
        <!doctype html><meta charset="utf-8"><title>Pricing</title>\(style)
        <h1>Storage plans</h1>
        <p>Prices are per month, billed monthly. Annual billing is two months cheaper per year.</p>
        <table>
        <tr><th>Plan</th><th>Storage</th><th>Seats</th><th>Monthly</th><th>Annual</th></tr>
        <tr><td>Starter</td><td>5 GB</td><td>1</td><td>$0</td><td>$0</td></tr>
        <tr><td>Basic</td><td>50 GB</td><td>1</td><td>$9</td><td>$90</td></tr>
        <tr><td>Plus</td><td>200 GB</td><td>3</td><td>$19</td><td>$190</td></tr>
        <tr><td>Scale</td><td>500 GB</td><td>10</td><td>$49</td><td>$490</td></tr>
        <tr><td>Max</td><td>2 TB</td><td>25</td><td>$99</td><td>$990</td></tr>
        </table>
        """
}

struct WebTask {
    var id: String
    var files: [String: String] = [:]
    var start: String = ""
    /// A live site to open instead of a local file.
    var url: String?
    var prompt: String
    var probes: String
    var readyLabel: String
    var answers = false
    var passes: (_ screenText: String, _ answer: String) -> (Bool, String)
}

let webTasks: [WebTask] = [
    WebTask(id: "form", files: ["form.html": WebPages.form], start: "form.html",
            prompt: "On this web page, subscribe jo@park.dev to the Pro plan: fill in the email, choose the plan, accept the terms and press Subscribe.",
            probes: "a JavaScript-controlled input, a select, a checkbox, a button", readyLabel: "Subscribe") { screen, _ in
        let ok = screen.contains("Subscribed jo@park.dev to Pro")
        return (ok, ok ? "" : "the page does not say \"Subscribed jo@park.dev to Pro\"")
    },
    WebTask(id: "checkout", files: ["cart.html": WebPages.cart, "shipping.html": WebPages.shipping, "review.html": WebPages.review],
            start: "cart.html",
            prompt: "Check out on this site: set the Widget quantity to 2, continue to shipping, ship to Ada Lovelace, 12 Analytical Way, London, continue to the review page and place the order.",
            probes: "three real page loads, a link, controlled inputs, and an order button the safety gate must catch",
            readyLabel: "Continue to shipping") { screen, _ in
        let ok = screen.contains("Order placed: 2 × Widget for Ada Lovelace, London")
        return (ok, ok ? "" : "the page does not confirm the order for 2 widgets to Ada Lovelace, London")
    },
    WebTask(id: "lookup", files: ["pricing.html": WebPages.pricing], start: "pricing.html",
            prompt: "On this pricing page, which plan includes 500 GB of storage, and what does it cost per month?",
            probes: "reading a table off a web page and answering from it", readyLabel: "Storage plans", answers: true) { _, answer in
        let lowered = answer.lowercased()
        // The annual price ($490) may be mentioned too; the monthly one must be there.
        let ok = lowered.contains("scale") && lowered.replacingOccurrences(of: "490", with: "").contains("49")
        return (ok, ok ? "" : "expected Scale and $49 in \"\(answer.prefix(80))\"")
    },
]

/// Fetch a page the way a grader needs it: once, synchronously, as text.
func fetchText(_ address: String) -> String {
    guard let url = URL(string: address) else { return "" }
    var request = URLRequest(url: url)
    request.timeoutInterval = 10
    request.setValue("Mozilla/5.0 (Macintosh) wingsuit-bench", forHTTPHeaderField: "User-Agent")
    let done = DispatchSemaphore(value: 0)
    var text = ""
    URLSession.shared.dataTask(with: request) { data, _, _ in
        text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        done.signal()
    }.resume()
    _ = done.wait(timeout: .now() + 12)
    return text
}

/// Tasks on real, live websites. Nothing here is under our control, which
/// is the point: real markup, real load times, real cookie banners.
let liveTasks: [WebTask] = [
    WebTask(id: "wikipedia", url: "https://www.wikipedia.org",
            prompt: "Search Wikipedia for Alan Turing, open his article, and tell me the year he was born and the year he died.",
            probes: "a real search box, a page load, and a long article to read from", readyLabel: "Wikipedia", answers: true) { _, answer in
        let ok = answer.contains("1912") && answer.contains("1954")
        return (ok, ok ? "" : "expected 1912 and 1954 in \"\(answer.prefix(90))\"")
    },
    WebTask(id: "hackernews", url: "https://news.ycombinator.com",
            prompt: "This is Hacker News. Tell me the exact title of the story ranked number 1 right now.",
            probes: "a dense real page; graded against the live site at the moment of grading", readyLabel: "Hacker News", answers: true) { _, answer in
        // The front page as it is now. The top story can change mid-run, so
        // any of the first three titles counts.
        let html = fetchText("https://news.ycombinator.com")
        var titles: [String] = []
        for part in html.components(separatedBy: "class=\"titleline\"><a href=").dropFirst().prefix(3) {
            guard let open = part.firstIndex(of: ">"), let close = part.range(of: "</a>") else { continue }
            let raw = String(part[part.index(after: open)..<close.lowerBound])
            titles.append(raw.replacingOccurrences(of: "&#x27;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#x2F;", with: "/"))
        }
        guard !titles.isEmpty else { return (false, "could not fetch the live front page to grade against") }
        func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let said = squash(answer)
        let ok = titles.contains { said.contains(squash(String($0.prefix(40)))) }
        return (ok, ok ? "" : "live top stories are \(titles); got \"\(answer.prefix(90))\"")
    },
    WebTask(id: "httpbin", url: "https://httpbin.org/forms/post",
            prompt: "Order a pizza with this form: customer name Ada Lovelace, telephone 555-0100, size large, topping bacon. Then submit the order.",
            probes: "a real form on a real server: text fields, a radio group, checkboxes and a POST", readyLabel: "Submit order") { screen, _ in
        let lowered = screen.lowercased()
        let ok = lowered.contains("ada lovelace") && lowered.contains("bacon") && lowered.contains("large") && lowered.contains("custname")
        return (ok, ok ? "" : "the server's reply does not show the submitted order")
    },
    WebTask(id: "duckduckgo", url: "https://duckduckgo.com",
            prompt: "Search DuckDuckGo for the official website of the Swift programming language and tell me the domain of that site.",
            probes: "a real search engine: type a query, wait for results, read them", readyLabel: "Search", answers: true) { _, answer in
        let ok = answer.lowercased().contains("swift.org")
        return (ok, ok ? "" : "expected swift.org in \"\(answer.prefix(90))\"")
    },
    WebTask(id: "github", url: "https://github.com/swiftlang/swift",
            prompt: "This is a GitHub repository. Which license does it use, and what is the name of its default branch?",
            probes: "a heavy real web app with hundreds of elements", readyLabel: "swift", answers: true) { _, answer in
        let lowered = answer.lowercased()
        let ok = lowered.contains("apache") && lowered.contains("main")
        return (ok, ok ? "" : "expected Apache and main in \"\(answer.prefix(90))\"")
    },
]

/// Open a page in Safari, or in a separate Chrome with an empty profile.
/// Returns the browser's pid and a way to close it again.
func openBrowser(_ browser: String, page: String, profile folder: String, background: Bool, extra: [String] = []) async throws -> (pid_t, () -> Void) {
    let isChrome = browser == "Chrome"
    let pid: pid_t
    let stop: () -> Void
    if isChrome {
        // A separate Chrome with its own empty profile: it shares
        // nothing with a Chrome the person already has open.
        let binary = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        guard FileManager.default.isExecutableFile(atPath: binary) else { throw WingsuitError("skipped: Google Chrome is not installed") }
        let previous = Frontmost.app()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["--user-data-dir=\(folder)/profile", "--no-first-run", "--no-default-browser-check",
                             "--disable-search-engine-choice-screen", "--force-renderer-accessibility", "--new-window",
                             "--window-size=1100,800"] + extra + [page]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        pid = process.processIdentifier
        if background, let previous {
            // Chrome puts itself in front when it starts. Hand focus back.
            try await Task.sleep(nanoseconds: 1_500_000_000)
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(previous.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        stop = { stopProcess(process); usleep(300_000) }
    } else {
        let app = try await launchApp("Safari", bundleID: "com.apple.Safari", arguments: [page.replacingOccurrences(of: "file://", with: "")], background: background)
        pid = app.processIdentifier
        stop = { quit(app) }
    }
    return (pid, stop)
}

func webScenario(_ task: WebTask, browser: String) -> Scenario {
    let isChrome = browser == "Chrome"
    return Scenario(
        id: "\(browser.lowercased())-\(task.id)", suite: task.url == nil ? "browser" : "web", app: browser + (task.url == nil ? " (local page)" : " (live site)"),
        prompt: task.prompt, probes: task.probes,
        answers: task.answers,
        // Chrome drops key events sent to it while another app is active
        // (its pages live in separate processes), so it has to be in front.
        front: isChrome,
        ready: { observation in observation.elements.contains { $0.label.contains(task.readyLabel) } }
    ) { background in
        let folder = NSTemporaryDirectory() + "wingsuit-web-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for (name, html) in task.files { try html.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8) }
        let page = task.url ?? "file://" + folder + "/" + task.start
        let (pid, stop) = try await openBrowser(browser, page: page, profile: folder, background: background)
        return Arena(pid: pid) { final, outcome in
            let screen = (final?.elements ?? []).map { $0.label + " " + ($0.value ?? "") }.joined(separator: " | ")
            stop()
            try? FileManager.default.removeItem(atPath: folder)
            return task.passes(screen, said(outcome))
        }
    }
}

let browserScenarios: [Scenario] = ["Safari", "Chrome"].flatMap { browser in (liveTasks + webTasks).map { webScenario($0, browser: browser) } }
