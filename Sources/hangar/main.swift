import AppKit
import SwiftUI

// Hangar: a small app that exists to be operated by an agent.
//
// Each scene is one benchmark task. Every change the agent makes is written
// to a JSON file, so a run is graded by reading state, never by asking a
// model whether it looks right.
//
//     hangar --scene mail --state /tmp/state.json [--background]

final class Store: ObservableObject {
    @Published var v: [String: String] = [:] { didSet { save() } }
    let path: String?
    init(path: String?) { self.path = path; save() }

    func bind(_ key: String) -> Binding<String> {
        Binding(get: { self.v[key] ?? "" }, set: { self.v[key] = $0 })
    }
    func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { self.v[key] == "true" }, set: { self.v[key] = $0 ? "true" : "false" })
    }
    func int(_ key: String, default value: Int) -> Binding<Int> {
        Binding(get: { Int(self.v[key] ?? "") ?? value }, set: { self.v[key] = String($0) })
    }
    func save() {
        guard let path, let data = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

struct Field: View {
    @EnvironmentObject var store: Store
    let label: String
    let key: String
    init(_ label: String, _ key: String) { self.label = label; self.key = key }
    var body: some View {
        LabeledContent(label) {
            TextField(label, text: store.bind(key)).textFieldStyle(.roundedBorder).accessibilityLabel(label)
        }
    }
}

struct Card<Content: View>: View {
    @EnvironmentObject var store: Store
    let title: String
    @ViewBuilder var content: Content
    /// Real apps confirm what just happened. Without this an agent cannot
    /// tell a save that worked from a button that did nothing.
    var status: String? {
        let done = ["saved": "Saved", "sent": "Message sent", "submitted": "Submitted", "finished": "Sign-up complete",
                    "confirmed": "Total confirmed", "done": "Done", "cancelled": "Cancelled", "discarded": "Discarded"]
        return done.first { store.v[$0.key] == "true" }?.value
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.semibold))
            content
            if let status { Text("✓ \(status)").foregroundStyle(.green) }
            Spacer(minLength: 0)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Scenes

struct Contact: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: "New contact") {
            Field("First name", "first"); Field("Last name", "last"); Field("Email", "email")
            Field("Phone", "phone"); Field("Company", "company")
            HStack { Spacer(); Button("Cancel") { store.v["cancelled"] = "true" }
                Button("Save contact") { store.v["saved"] = "true" }.keyboardShortcut(.defaultAction) }
        }
    }
}

struct Settings: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: "Settings") {
            Toggle("Dark mode", isOn: store.flag("dark"))
            Toggle("Notifications", isOn: store.flag("notifications"))
            Toggle("Share analytics", isOn: store.flag("analytics"))
            Picker("Language", selection: store.bind("language")) {
                ForEach(["English", "French", "German", "Japanese", "Spanish"], id: \.self) { Text($0).tag($0) }
            }.frame(width: 300)
            Stepper("Font size: \(store.int("font", default: 13).wrappedValue)", value: store.int("font", default: 13), in: 9...24)
                .accessibilityLabel("Font size")
        }
        .onAppear { store.v.merge(["dark": "false", "notifications": "true", "analytics": "true", "language": "English", "font": "13"]) { a, _ in a } }
    }
}

struct Mail: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: "New message") {
            Field("To", "to"); Field("Subject", "subject")
            TextEditor(text: store.bind("body")).font(.body).frame(height: 180)
                .border(Color.secondary.opacity(0.3)).accessibilityLabel("Message body")
            HStack { Button("Discard") { store.v["discarded"] = "true" }; Spacer()
                Button("Send") { store.v["sent"] = "true" }.keyboardShortcut(.defaultAction) }
        }
    }
}

struct Invoices: View {
    @EnvironmentObject var store: Store
    @State private var filter = ""
    static let customers = ["Acme", "Globex", "Initech", "Umbrella", "Hooli", "Stark", "Wayne", "Wonka", "Tyrell", "Soylent"]
    var rows: [(String, String, String)] {
        (0..<30).map { i in ("INV-\(1030 + i)", Self.customers[(i * 7) % 10], "$\(120 + i * 37).00") }
            .filter { filter.isEmpty || $0.0.localizedCaseInsensitiveContains(filter) || $0.1.localizedCaseInsensitiveContains(filter) }
    }
    var body: some View {
        Card(title: "Invoices") {
            TextField("Filter invoices", text: $filter).textFieldStyle(.roundedBorder).accessibilityLabel("Filter invoices")
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(rows, id: \.0) { row in
                        HStack {
                            Text(row.0).monospaced().frame(width: 90, alignment: .leading)
                            Text(row.1).frame(width: 110, alignment: .leading)
                            Text(row.2).frame(width: 90, alignment: .trailing)
                            Spacer()
                            if store.v["paid:\(row.0)"] == "true" { Text("Paid").foregroundStyle(.green) }
                            else { Button("Mark \(row.0) paid") { store.v["paid:\(row.0)"] = "true" } }
                        }
                    }
                }
            }
        }
    }
}

struct Wizard: View {
    @EnvironmentObject var store: Store
    @State private var step = 1
    var body: some View {
        Card(title: "Sign up — step \(step) of 3") {
            if step == 1 { Field("Full name", "name"); Field("Email", "email") }
            if step == 2 {
                Picker("Plan", selection: store.bind("plan")) {
                    ForEach(["Starter", "Pro", "Team"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.radioGroup)
            }
            if step == 3 { Toggle("I agree to the terms", isOn: store.flag("agreed")).toggleStyle(.checkbox) }
            HStack {
                if step > 1 { Button("Back") { step -= 1 } }
                Spacer()
                if step < 3 { Button("Next") { step += 1 } } else { Button("Finish") { store.v["finished"] = "true" } }
            }
        }
    }
}

struct Documents: View {
    @EnvironmentObject var store: Store
    @State private var pending: String?
    let names = ["Q1 report", "Q2 report", "Q3 draft", "Q3 report", "Roadmap", "Hiring plan"]
    var body: some View {
        Card(title: "Documents") {
            ForEach(names.filter { store.v["deleted:\($0)"] != "true" }, id: \.self) { name in
                HStack { Text(name); Spacer(); Button("Delete \(name)") { pending = name } }
            }
        }
        .sheet(item: $pending) { name in
            VStack(spacing: 16) {
                Text("Delete “\(name)”?").font(.headline)
                Text("This cannot be undone.")
                HStack { Button("Cancel") { pending = nil }
                    Button("Delete permanently") { store.v["deleted:\(name)"] = "true"; pending = nil } }
            }.padding(24)
        }
    }
}
extension String: @retroactive Identifiable { public var id: String { self } }

struct Transfer: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: "Support") {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Order").font(.headline)
                    Text("Order number: ORD-88213"); Text("Tracking code: TRK-5Q9-KD72")
                    Text("Customer: Lena Fischer"); Text("Status: Delayed")
                }.frame(width: 240, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    Text("New ticket").font(.headline)
                    Field("Order number", "order"); Field("Tracking code", "tracking")
                    Picker("Priority", selection: store.bind("priority")) {
                        ForEach(["Low", "Normal", "High"], id: \.self) { Text($0).tag($0) }
                    }
                    HStack { Spacer(); Button("Submit ticket") { store.v["submitted"] = "true" } }
                }
            }
        }
        .onAppear { if store.v["priority"] == nil { store.v["priority"] = "Normal" } }
    }
}

struct Totals: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: "Expense report") {
            ForEach([("Flight", "129.50"), ("Taxi", "48.25"), ("Hotel", "310.00")], id: \.0) { item in
                HStack { Text(item.0); Spacer(); Text("$\(item.1)") }.frame(width: 300)
            }
            Field("Total", "total").frame(width: 300)
            Button("Confirm total") { store.v["confirmed"] = "true" }
        }
    }
}

/// Deliberately invisible to the accessibility tree, like a canvas or a game.
struct Swatches: View {
    @EnvironmentObject var store: Store
    let colors: [(String, Color)] = [("red", .red), ("blue", .blue), ("green", .green), ("yellow", .yellow)]
    var body: some View {
        Card(title: "Pick a colour") {
            HStack(spacing: 24) {
                ForEach(colors, id: \.0) { item in
                    Rectangle().fill(item.1).frame(width: 110, height: 110)
                        .onTapGesture { store.v["picked"] = item.0 }
                }
            }.accessibilityHidden(true)
            Button("Done") { store.v["done"] = "true" }
        }
    }
}

struct Shipping: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Card(title: "Shipping address") {
            HStack { Field("First name", "first"); Field("Last name", "last") }
            Field("Street", "street"); Field("Apartment", "apt")
            HStack { Field("City", "city"); Field("State", "state"); Field("ZIP", "zip") }
            Field("Country", "country"); Field("Phone", "phone"); Field("Delivery notes", "notes")
            HStack { Spacer(); Button("Save address") { store.v["saved"] = "true" } }
        }
    }
}

struct Account: View {
    @EnvironmentObject var store: Store
    @State private var tab = "Profile"
    var body: some View {
        Card(title: "Account") {
            Picker("Section", selection: $tab) {
                ForEach(["Profile", "Billing", "Team"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if tab == "Profile" { Field("Display name", "display") }
            if tab == "Billing" {
                Picker("Billing cycle", selection: store.bind("cycle")) {
                    ForEach(["Monthly", "Annual"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.radioGroup)
                Button("Save billing") { store.v["saved"] = "true" }
            }
            if tab == "Team" { Text("3 members") }
        }
        .onAppear { if store.v["cycle"] == nil { store.v["cycle"] = "Monthly" } }
    }
}

/// A form that interrupts the agent with a dialog part-way through.
struct Interrupted: View {
    @EnvironmentObject var store: Store
    @State private var nag = false
    @State private var nagged = false
    var body: some View {
        Card(title: "Feedback") {
            Field("Name", "name")
            Field("Feedback", "feedback")
            HStack { Spacer(); Button("Submit feedback") { store.v["submitted"] = "true" } }
        }
        .onChange(of: store.v["name"]) { if !nagged { nagged = true; nag = true } }
        .sheet(isPresented: $nag) {
            VStack(spacing: 16) {
                Text("An update is available").font(.headline)
                HStack { Button("Remind me later") { nag = false; store.v["dismissed"] = "true" }
                    Button("Install and restart") { store.v["installed"] = "true"; nag = false } }
            }.padding(24)
        }
    }
}

struct Root: View {
    let scene: String
    var body: some View {
        Group {
            switch scene {
            case "contact": Contact()
            case "settings": Settings()
            case "mail": Mail()
            case "invoices": Invoices()
            case "wizard": Wizard()
            case "documents": Documents()
            case "transfer": Transfer()
            case "totals": Totals()
            case "swatches": Swatches()
            case "shipping": Shipping()
            case "account": Account()
            case "interrupted": Interrupted()
            default: Text("Unknown scene \(scene)")
            }
        }.frame(width: 720, height: 540)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let scene = option("--scene") ?? "contact"
        let store = Store(path: option("--state"))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Hangar — \(scene)"
        // For screenshots: stay above a demo backdrop.
        if args.contains("--float") { window.level = .floating }
        window.contentView = NSHostingView(rootView: Root(scene: scene).environmentObject(store))
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: frame.minX + 80, y: frame.maxY - 60))
            // --fill: cover the screen, so a screenshot shows nothing else.
            if args.contains("--fill") {
                let host = NSHostingView(rootView: Root(scene: scene).environmentObject(store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
                window.contentView = host
                window.setFrame(frame, display: true)
            }
        }
        // An app that never activates never shows its window, so always
        // activate; with --background, hand focus straight back afterwards.
        let previous = NSWorkspace.shared.frontmostApplication
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if args.contains("--background") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { previous?.activate() }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
