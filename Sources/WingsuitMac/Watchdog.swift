import AppKit
import ApplicationServices
import WingsuitCore

/// Listens to the person's real mouse and keyboard, system-wide, and turns
/// what it hears into the signals the loop obeys:
///
///   any real input        -> the agent yields ("the person always wins")
///   Escape twice          -> stop the run
///   Option+Y / Escape     -> approve or decline a step that is waiting
///   hold Right Option     -> push-to-talk
///
/// It only listens. It never changes or blocks the person's input.
public final class Watchdog: @unchecked Sendable {
    public let interrupt: Interrupt
    /// Push-to-talk key went down (true) or up (false).
    public var onTalkKey: ((Bool) -> Void)?
    private var tap: CFMachPort?
    private var lastEscape = Date.distantPast
    private let lock = NSLock()
    private var pending: CheckedContinuation<Bool, Never>?
    private var talkDown = false

    public init(interrupt: Interrupt) { self.interrupt = interrupt }

    /// Returns false when macOS has not granted permission to listen.
    @discardableResult
    public func start() -> Bool {
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown, .flagsChanged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if let refcon, Unmanaged<Watchdog>.fromOpaque(refcon).takeUnretainedValue().handle(type, event) {
                // An answer to the agent's question. It must not also be
                // typed into whatever app has focus.
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public var isListening: Bool { tap != nil }

    /// Returns true when the event should be swallowed.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        // The agent's own events are tagged. They are not the person.
        if event.getIntegerValueField(.eventSourceUserData) == Hands.tag { return false }

        if type == .flagsChanged {
            // 61 is Right Option.
            guard event.getIntegerValueField(.keyboardEventKeycode) == 61 else { return false }
            let down = event.flags.contains(.maskAlternate)
            if down != talkDown { talkDown = down; onTalkKey?(down) }
            return false
        }
        if type == .keyDown {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == 53 {
                // Count this press first: Esc twice must stop the run even
                // when the first press also declined an approval.
                let now = Date()
                if now.timeIntervalSince(lastEscape) < 0.6 { interrupt.stop() }
                lastEscape = now
                if resolve(false) { return true }
            } else if code == 16, event.flags.contains(.maskAlternate) {
                // Option+Y approves. It is the answer to a question the agent
                // asked, so it must not also count as "the person took over".
                if resolve(true) { return true }
            }
        }
        interrupt.noteHuman()
        return false
    }

    /// Answer a pending approval from a button instead of a key.
    public func answer(_ approved: Bool) { _ = resolve(approved) }

    private func resolve(_ approved: Bool) -> Bool {
        lock.lock()
        let waiting = pending
        pending = nil
        lock.unlock()
        waiting?.resume(returning: approved)
        return waiting != nil
    }

    /// Wait for Option+Y (approve) or Escape (decline). Anything else, or
    /// running out of time, is a decline: silence is never consent.
    public func awaitApproval(timeout: Double) async -> Bool {
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { _ = self?.resolve(false) }
        }
        let approved = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            lock.lock()
            pending = continuation
            lock.unlock()
        }
        timer.cancel()
        return approved
    }
}
