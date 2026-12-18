import AppKit
import Carbon.HIToolbox
import SwiftUI
import WingsuitCore
import WingsuitMac

// Wingsuit.app: the agent as a menu-bar app.
//
//   ⌃⌥Space        open the command bar over whatever app is in front
//   hold right ⌥   say the task instead of typing it
//   ⌥Y / esc       allow or decline a step that needs your OK
//   esc esc        stop
//
// The command bar and the HUD are panels that never take focus from the
// app being worked on.

final class FloatingPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    init<Content: View>(key: Bool, content: Content) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        allowsKey = key
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isMovableByWindowBackground = true
        contentView = NSHostingView(rootView: content)
    }

    /// Size to the content and sit under the menu bar, centred.
    func place(topInset: CGFloat) {
        guard let screen = NSScreen.main, let view = contentView else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        let frame = screen.visibleFrame
        if CommandLine.arguments.contains("--debug") { print("place", size, frame) }
        setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - topInset - size.height, width: size.width, height: size.height),
                 display: true)
    }
}

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            if let userData { Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue().action() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: OSType(0x57494E47), id: 1)
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AgentModel()
    var hud: FloatingPanel!
    var bar: FloatingPanel!
    var statusItem: NSStatusItem!
    var hotKey: HotKey?
    var autoClose: DispatchWorkItem?
    var backdrop: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        hud = FloatingPanel(key: false, content: HUDView(model: model))
        bar = FloatingPanel(key: true, content: CommandView(model: model) { [weak self] in self?.bar.orderOut(nil) })
        model.onChange = { [weak self] in self?.refresh() }
        model.reloadRecipes()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "wind", accessibilityDescription: "Wingsuit")
        let menu = NSMenu()
        menu.addItem(withTitle: "New Task…   ⌃⌥Space", action: #selector(newTask), keyEquivalent: "")
        menu.addItem(withTitle: "Stop", action: #selector(stopRun), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Audit Log", action: #selector(openAudit), keyEquivalent: "")
        menu.addItem(withTitle: "Open Recipes Folder", action: #selector(openRecipes), keyEquivalent: "")
        menu.addItem(withTitle: "Check Permissions…", action: #selector(permissions), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Wingsuit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) { [weak self] in
            Task { @MainActor in self?.newTask() }
        }
        if model.watchdog.start() {
            model.watchdog.onTalkKey = { [weak self] down in Task { @MainActor in self?.model.talk(down) } }
            model.prepareVoice()
        }

        // Launch arguments, for demos and tests:
        //   --app NAME --task "text"     run a task straight away
        //   --bar                        open the command bar
        let args = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        //   --backdrop                   a plain dark screen behind everything, for screenshots
        //   --delay SECONDS              wait before the above (to launch the target app first)
        if args.contains("--backdrop"), let screen = NSScreen.screens.first {
            let backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            backdrop.backgroundColor = NSColor(red: 0.05, green: 0.086, blue: 0.1, alpha: 1)
            backdrop.isOpaque = true
            backdrop.ignoresMouseEvents = true
            // Above ordinary windows, below the app being demonstrated,
            // which is raised to floating level by the demo script.
            backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
            backdrop.setFrame(screen.frame, display: true)
            backdrop.orderFrontRegardless()
            self.backdrop = backdrop
        }
        if let spec = option("--model") { model.modelSpec = spec }
        if args.contains("--foreground") { model.background = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + (option("--delay").flatMap(Double.init) ?? 0)) { [self] in
            if let name = option("--app") {
                model.setTarget(NSWorkspace.shared.runningApplications.first { $0.localizedName?.lowercased() == name.lowercased() })
            }
            if args.contains("--bar") { openBar(keepTarget: option("--app") != nil) }
            if let task = option("--task") { model.run(task) }
        }
    }

    func refresh() {
        autoClose?.cancel()
        if model.phase == .idle {
            hud.orderOut(nil)
            return
        }
        hud.place(topInset: -6)
        hud.orderFrontRegardless()
        // Layout settles a frame later; size once more so nothing clips.
        DispatchQueue.main.async { [weak self] in self?.hud.place(topInset: -6) }
        if model.phase == .done || model.phase == .stopped {
            let work = DispatchWorkItem { [weak self] in self?.model.dismiss() }
            autoClose = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: work)
        }
    }

    @objc func newTask() { openBar(keepTarget: false) }

    func openBar(keepTarget: Bool) {
        if bar.isVisible { bar.orderOut(nil); return }
        // Whatever is in front right now is what the task is about.
        if !keepTarget { model.setTarget(Frontmost.app()) }
        model.reloadRecipes()
        bar.place(topInset: 120)
        bar.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.bar.place(topInset: 120) }
    }

    @objc func stopRun() { model.stop() }
    @objc func openAudit() { NSWorkspace.shared.open(model.audit.url) }
    @objc func openRecipes() {
        try? FileManager.default.createDirectory(at: model.store.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(model.store.directory)
    }
    @objc func permissions() {
        Permissions.request()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
