import AppKit

/// A transparent, click-through window over the whole screen. The agent
/// draws on it to show where it is about to act and what it is waiting for.
/// The screen watcher leaves this window out, so the agent never sees it.
@MainActor
public final class Overlay {
    private var panel: NSPanel?
    private let canvas = OverlayCanvas()

    public init() {}

    public func show() {
        guard panel == nil, let screen = NSScreen.main else { return }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        canvas.frame = NSRect(origin: .zero, size: screen.frame.size)
        panel.contentView = canvas
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// Ring a point. `point` uses the top-left origin that input events use.
    public func ping(at point: CGPoint, label: String) {
        guard let screen = NSScreen.main else { return }
        canvas.ring = CGPoint(x: point.x, y: screen.frame.height - point.y)
        canvas.ringLabel = label
        canvas.needsDisplay = true
        let stamp = Date()
        canvas.ringStamp = stamp
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if self.canvas.ringStamp == stamp {
                self.canvas.ring = nil
                self.canvas.needsDisplay = true
            }
        }
    }

    /// A status line at the bottom of the screen. nil clears it.
    public func caption(_ text: String?) {
        canvas.caption = text
        canvas.needsDisplay = true
    }
}

final class OverlayCanvas: NSView {
    var ring: CGPoint?
    var ringLabel = ""
    var ringStamp = Date()
    var caption: String?

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor(calibratedRed: 0.13, green: 0.72, blue: 0.86, alpha: 1)
        if let ring {
            let path = NSBezierPath(ovalIn: NSRect(x: ring.x - 18, y: ring.y - 18, width: 36, height: 36))
            path.lineWidth = 3
            accent.setStroke()
            path.stroke()
            accent.withAlphaComponent(0.18).setFill()
            path.fill()
            if !ringLabel.isEmpty {
                pill(String(ringLabel.prefix(40)), at: CGPoint(x: ring.x + 26, y: ring.y - 10), size: 12)
            }
        }
        if let caption {
            let width = min(bounds.width - 80, CGFloat(caption.count) * 8.4 + 40)
            pill(caption, at: CGPoint(x: (bounds.width - width) / 2, y: 64), size: 14)
        }
    }

    private func pill(_ text: String, at origin: CGPoint, size: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        let rect = NSRect(x: origin.x, y: origin.y, width: textSize.width + 20, height: textSize.height + 10)
        NSColor(calibratedWhite: 0.08, alpha: 0.88).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        string.draw(at: CGPoint(x: rect.minX + 10, y: rect.minY + 5))
    }
}
