import AppKit
import SwiftUI
import WingsuitCore

enum Palette {
    static let air = Color(red: 0.26, green: 0.76, blue: 0.87)
    static let ok = Color(red: 0.31, green: 0.77, blue: 0.55)
    static let hold = Color(red: 0.88, green: 0.73, blue: 0.27)
    static let stop = Color(red: 0.94, green: 0.44, blue: 0.52)
    static let ink = Color.white.opacity(0.92)
    static let ink2 = Color.white.opacity(0.62)
    static let ink3 = Color.white.opacity(0.4)
    static let rule = Color.white.opacity(0.09)
}

struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .vibrantDark)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct Surface<Content: View>: View {
    var radius: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .background(Glass())
            .background(Color.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .environment(\.colorScheme, .dark)
    }
}

struct Keycap: View {
    let text: String
    var dark = false
    init(_ text: String, dark: Bool = false) { self.text = text; self.dark = dark }
    var body: some View {
        Text(text).font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(dark ? Color.black.opacity(0.7) : Palette.ink2)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(dark ? Color.black.opacity(0.14) : Color.white.opacity(0.09)))
    }
}

/// The state of the run as one glyph: shape as well as colour, so it reads
/// at a glance and without colour vision.
struct StatusGlyph: View {
    let phase: AgentModel.Phase
    @State private var spin = false
    var body: some View {
        Group {
            switch phase {
            case .thinking:
                Circle().trim(from: 0.15, to: 1).stroke(Palette.air, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
                    .padding(2)
            case .acting: Image(systemName: "cursorarrow.rays").foregroundStyle(Palette.air)
            case .approval: Image(systemName: "hand.raised.fill").foregroundStyle(Palette.hold)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ok)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.stop)
            case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(Palette.ink2)
            case .asked: Image(systemName: "questionmark.bubble.fill").foregroundStyle(Palette.hold)
            case .listening: Image(systemName: "waveform").foregroundStyle(Palette.air).symbolEffect(.variableColor.iterative)
            case .idle: Image(systemName: "circle").foregroundStyle(Palette.ink3)
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .frame(width: 18, height: 18)
    }
}

struct Elapsed: View {
    let start: Date?
    let final: Double?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let seconds = final ?? start.map { context.date.timeIntervalSince($0) } ?? 0
            Text(String(format: "%.1f s", seconds))
                .font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(Palette.ink2)
        }
    }
}

struct HUDView: View {
    @ObservedObject var model: AgentModel

    var finished: Bool { [.done, .failed, .stopped, .asked].contains(model.phase) }

    var body: some View {
        Surface {
            VStack(alignment: .leading, spacing: 0) {
                header
                if !model.steps.isEmpty {
                    Rectangle().fill(Palette.rule).frame(height: 1)
                    timeline
                }
                if model.phase == .approval { approval }
                if model.phase != .listening {
                    Rectangle().fill(Palette.rule).frame(height: 1)
                    footer
                }
            }
            .frame(width: 500)
        }
        .padding(18)
    }

    var header: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusGlyph(phase: model.phase).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.headline).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.ink)
                    .lineLimit(finished ? 4 : 1).fixedSize(horizontal: false, vertical: true)
                if !model.task.isEmpty, model.phase != .listening {
                    Text(model.task).font(.system(size: 11.5)).foregroundStyle(Palette.ink3).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if model.phase != .listening { Elapsed(start: model.startedAt, final: model.finishedIn).padding(.top, 2) }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    var timeline: some View {
        VStack(alignment: .leading, spacing: 5) {
            let shown = model.steps.suffix(7)
            if model.steps.count > shown.count {
                Text("\(model.steps.count - shown.count) earlier steps").font(.system(size: 11)).foregroundStyle(Palette.ink3)
            }
            ForEach(shown) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon(step.state)).font(.system(size: 9, weight: .bold)).foregroundStyle(color(step.state)).frame(width: 12)
                    Text(step.text).font(.system(size: 12.5)).foregroundStyle(step.state == .note ? Palette.ink3 : Palette.ink2).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(step.detail).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(step.state == .failed ? Palette.stop : Palette.ink3).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    func icon(_ state: StepRow.State) -> String {
        switch state {
        case .ok: return "checkmark"
        case .failed: return "xmark"
        case .held: return "hand.raised.fill"
        case .running: return "circle.dotted"
        case .note: return "text.bubble"
        }
    }
    func color(_ state: StepRow.State) -> Color {
        switch state {
        case .ok: return Palette.ok
        case .failed: return Palette.stop
        case .held: return Palette.hold
        default: return Palette.ink3
        }
    }

    var approval: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Needs your OK").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.hold).textCase(.uppercase).kerning(0.6)
            Text(model.approvalText).font(.system(size: 12.5)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { model.approve(false) } label: { HStack(spacing: 6) { Text("Don't"); Keycap("esc") } }
                    .buttonStyle(Pill(fill: Color.white.opacity(0.1)))
                Button { model.approve(true) } label: { HStack(spacing: 6) { Text("Allow"); Keycap("⌥Y", dark: true) } }
                    .buttonStyle(Pill(fill: Palette.hold.opacity(0.9), ink: .black))
                Spacer()
                Text("Declines by itself in 60 s").font(.system(size: 11)).foregroundStyle(Palette.ink3)
            }
        }
        .padding(14)
        .background(Palette.hold.opacity(0.1))
        .overlay(Rectangle().fill(Palette.hold).frame(width: 3), alignment: .leading)
    }

    var footer: some View {
        HStack(spacing: 10) {
            if let icon = model.targetIcon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            Text(metrics).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.ink3).lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            if finished {
                if model.savedRecipe {
                    Label("Recipe saved", systemImage: "bolt.fill").labelStyle(.titleAndIcon).lineLimit(1).fixedSize().font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.air)
                }
                Button("Close") { model.dismiss() }.buttonStyle(Pill(fill: Color.white.opacity(0.1))).fixedSize()
            } else {
                Button { model.stop() } label: { HStack(spacing: 6) { Text("Stop"); Keycap("esc esc") } }
                    .buttonStyle(Pill(fill: Color.white.opacity(0.1))).fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    var metrics: String {
        var parts: [String] = []
        if model.source.hasPrefix("recipe") { parts.append(model.source == "recipe" ? "recipe · no model" : "recipe, then model") }
        else if model.turns > 0 { parts.append("\(model.turns) turn\(model.turns == 1 ? "" : "s")") }
        if model.actions > 0 { parts.append("\(model.actions) action\(model.actions == 1 ? "" : "s")") }
        if model.tokens > 0 { parts.append(model.tokens >= 1000 ? String(format: "%.1fk tokens", Double(model.tokens) / 1000) : "\(model.tokens) tokens") }
        if let cost = model.cost, cost > 0 { parts.append(String(format: "$%.4f", cost)) }
        return parts.isEmpty ? model.targetName : parts.joined(separator: " · ")
    }
}

struct Pill: ButtonStyle {
    var fill: Color
    var ink: Color = Palette.ink
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium)).foregroundStyle(ink)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(fill).opacity(configuration.isPressed ? 0.7 : 1))
            .contentShape(Capsule())
    }
}

struct CommandView: View {
    @ObservedObject var model: AgentModel
    @State private var text = ""
    @FocusState private var focused: Bool
    var onClose: () -> Void

    static let models = ["claude-cli:haiku", "claude-cli:sonnet", "codex-cli:gpt-6-luna",
                         "anthropic:claude-haiku-5-5", "ollama:your-local-model"]

    var matches: [Recipe] {
        let query = text.lowercased()
        return model.recipes.filter { query.isEmpty || $0.task.lowercased().contains(query) }.prefix(5).map { $0 }
    }

    var body: some View {
        Surface(radius: 18) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "wind").font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.air)
                    TextField(model.targetName.isEmpty ? "What should I do?" : "What should I do in \(model.targetName)?", text: $text)
                        .textFieldStyle(.plain).font(.system(size: 21, weight: .regular)).foregroundStyle(Palette.ink)
                        .focused($focused)
                        .onSubmit { submit(text) }
                }
                .padding(.horizontal, 18).padding(.vertical, 16)

                if !matches.isEmpty {
                    Rectangle().fill(Palette.rule).frame(height: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recipes · replay with no model").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Palette.ink3)
                            .textCase(.uppercase).kerning(0.6).padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
                        ForEach(matches, id: \.task) { recipe in
                            Button { submit(recipe.task) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "bolt.fill").font(.system(size: 11)).foregroundStyle(Palette.air).frame(width: 14)
                                    Text(recipe.task).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(1)
                                    Spacer()
                                    Text("\(recipe.app) · \(recipe.steps.count) steps").font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.ink3)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(8)
                }

                Rectangle().fill(Palette.rule).frame(height: 1)
                HStack(spacing: 12) {
                    if let icon = model.targetIcon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                    Text(model.targetName.isEmpty ? "No app in front" : model.targetName).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                    Menu {
                        ForEach(Self.models, id: \.self) { spec in Button(spec) { model.modelSpec = spec } }
                    } label: {
                        Text(model.modelSpec).font(.system(size: 11.5, design: .monospaced))
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    Toggle(isOn: $model.background) { Text("Work in the background").font(.system(size: 12)) }
                        .toggleStyle(.checkbox).foregroundStyle(Palette.ink2)
                    Spacer()
                    HStack(spacing: 5) { Keycap("↩"); Text("run").foregroundStyle(Palette.ink3) }
                    HStack(spacing: 5) { Keycap("hold right ⌥"); Text("talk").foregroundStyle(Palette.ink3) }
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .frame(width: 660)
        }
        .padding(24)
        .onAppear { focused = true }
        .onExitCommand { onClose() }
    }

    func submit(_ task: String) {
        guard !task.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        text = ""
        onClose()
        model.run(task)
    }
}
