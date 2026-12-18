import AppKit
import ApplicationServices
import WingsuitCore

/// Reads the frontmost window as a list of elements through the macOS
/// accessibility API. This is the agent's main sense: it returns names,
/// roles, values and exact positions in tens of milliseconds, as text,
/// without a vision model having to find a button in a picture.
public final class AXReader {
    public struct Snapshot {
        public var app: String
        public var pid: pid_t
        public var window: String
        public var elements: [UIElement]
        public var handles: [AXUIElement]
        public var hasModal: Bool
        public var windowFrame: CGRect?
    }

    public var maxElements = 220
    public var maxDepth = 45
    /// Read this process instead of whichever app is frontmost. Lets the agent
    /// work on an app that is not in front.
    public var target: pid_t?
    private var prepared: Set<pid_t> = []

    public init() {}

    static let attributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXPositionAttribute,
        kAXSizeAttribute, kAXChildrenAttribute, kAXPlaceholderValueAttribute,
    ]

    /// Roles worth showing to the model, mapped to short names. Containers
    /// (groups, scroll areas, split views) are walked but never listed.
    static let roles: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "textfield", "AXTextArea": "textarea",
        "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "popup",
        "AXComboBox": "combobox", "AXMenuItem": "menuitem", "AXMenuButton": "menubutton",
        "AXSlider": "slider", "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper",
        "AXStaticText": "text", "AXHeading": "heading", "AXImage": "image", "AXTab": "tab",
        "AXSwitch": "switch", "AXToggle": "switch", "AXCell": "cell", "AXSearchField": "textfield",
    ]
    static let pressableRoles: Set<String> = [
        "button", "link", "checkbox", "radio", "popup", "menuitem", "menubutton", "disclosure", "tab", "switch",
    ]
    static let modalSubroles: Set<String> = ["AXDialog", "AXSystemDialog", "AXSheet"]
    /// Controls that carry no label of their own but whose subrole says what they do.
    static let subroleLabels: [String: String] = [
        "AXCloseButton": "close window", "AXMinimizeButton": "minimize window", "AXZoomButton": "zoom window",
        "AXFullScreenButton": "full screen", "AXIncrementArrow": "increase", "AXDecrementArrow": "decrease",
    ]
    /// Controls that usually get their name from the text sitting just before them.
    static let borrowsLabel: Set<String> = ["textfield", "textarea", "popup", "combobox", "slider", "stepper", "menubutton"]

    public func snapshot() throws -> Snapshot {
        guard AXIsProcessTrusted() else {
            throw WingsuitError("Accessibility permission is not granted. Run `wingsuit doctor`.")
        }
        let running = target.flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? (target == nil ? Frontmost.app() : nil)
        guard let front = running else {
            throw WingsuitError(target == nil ? "no frontmost application" : "the target app is no longer running")
        }
        let pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        // A hung app must not hang the agent.
        AXUIElementSetMessagingTimeout(app, 0.4)
        if !prepared.contains(pid) {
            prepared.insert(pid)
            // Chromium and Electron apps build their accessibility tree only
            // when something asks for it. These two attributes are the ask.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }

        var root: AXUIElement = app
        var windowTitle = ""
        var windowFrame: CGRect?
        var modal = false
        let firstWindow: CFTypeRef? = (Self.copy(app, kAXWindowsAttribute) as? [AXUIElement])?.first
        if let window = Self.copy(app, kAXFocusedWindowAttribute) ?? Self.copy(app, kAXMainWindowAttribute) ?? firstWindow {
            let element = window as! AXUIElement
            root = element
            windowTitle = (Self.copy(element, kAXTitleAttribute) as? String) ?? ""
            if let subrole = Self.copy(element, kAXSubroleAttribute) as? String { modal = Self.modalSubroles.contains(subrole) }
            windowFrame = Self.frame(of: element)
        }

        var elements: [UIElement] = []
        var handles: [AXUIElement] = []
        // Depth-first, in screen reading order, with an explicit stack.
        var stack: [(AXUIElement, Int, String)] = [(root, 0, "")]
        var visited = 0
        while let (element, depth, path) = stack.popLast(), elements.count < maxElements, visited < 4000 {
            visited += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes as CFArray, [], &values) == .success,
                  let fields = values as? [Any], fields.count == Self.attributes.count else { continue }
            func string(_ i: Int) -> String? {
                guard let s = fields[i] as? String, !s.isEmpty else { return nil }
                return s
            }
            let axRole = string(0) ?? ""
            let subrole = string(1) ?? ""
            if Self.modalSubroles.contains(subrole) || axRole == "AXSheet" { modal = true }
            let roleKey = subrole == "AXSearchField" ? "AXSearchField" : axRole

            if let role = Self.roles[roleKey] {
                var frame = CGRect.zero
                if CFGetTypeID(fields[7] as CFTypeRef) == AXValueGetTypeID() {
                    AXValueGetValue(fields[7] as! AXValue, .cgPoint, &frame.origin)
                }
                if CFGetTypeID(fields[8] as CFTypeRef) == AXValueGetTypeID() {
                    AXValueGetValue(fields[8] as! AXValue, .cgSize, &frame.size)
                }
                let onScreen = frame.width > 1 && frame.height > 1
                    && (windowFrame.map { $0.insetBy(dx: -2, dy: -2).intersects(frame) } ?? true)
                let rawValue: String? = (fields[4] as? String) ?? (fields[4] as? NSNumber).map { "\($0)" }
                let secure = subrole == "AXSecureTextField"
                var label = string(2) ?? string(3) ?? string(10) ?? Self.subroleLabels[subrole] ?? ""
                var value = rawValue
                // "Language  [English ▾]": the name is the text to the left on the same row.
                if label.isEmpty, Self.borrowsLabel.contains(role), let before = elements.last, before.role == "text",
                   abs(before.frame.centerY - Double(frame.midY)) < max(Double(frame.height), 12),
                   before.frame.x < Double(frame.minX) {
                    label = before.label
                }
                if role == "text" || role == "heading" {
                    if label.isEmpty { label = rawValue ?? "" }
                    value = nil
                }
                // A table cell with no name of its own is only a box around the
                // text inside it, which is listed anyway.
                let interactive = role != "text" && role != "heading" && role != "image" && role != "cell"
                // Unlabelled text and images are noise. Unlabelled controls still matter.
                if onScreen && (interactive || !label.isEmpty) {
                    elements.append(UIElement(
                        key: "\(role)|\(label)|\(path.suffix(40))", role: role, label: label, value: value,
                        frame: Rect(x: frame.minX, y: frame.minY, w: frame.width, h: frame.height),
                        enabled: (fields[5] as? Bool) ?? true, focused: (fields[6] as? Bool) ?? false,
                        depth: min(depth / 3, 6), pressable: Self.pressableRoles.contains(role), secure: secure))
                    handles.append(element)
                }
            }
            if depth < maxDepth, let children = fields[9] as? [AXUIElement] {
                let short = axRole.replacingOccurrences(of: "AX", with: "")
                for child in children.reversed() { stack.append((child, depth + 1, path + "/" + short)) }
            }
        }
        return Snapshot(app: front.localizedName ?? "App", pid: pid, window: windowTitle,
                        elements: elements, handles: handles, hasModal: modal, windowFrame: windowFrame)
    }

    static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = copy(element, kAXPositionAttribute), let size = copy(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin)
        AXValueGetValue(size as! AXValue, .cgSize, &rect.size)
        return rect
    }
}

/// Which app is in front, asked fresh every time.
///
/// `NSWorkspace.frontmostApplication` is only kept up to date by an app's
/// main run loop. A command-line tool without one keeps reading the answer
/// from when it started, which once made the agent believe its target was
/// in front when it was not. The accessibility API has no such cache.
public enum Frontmost {
    public static func pid() -> pid_t? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value else { return NSWorkspace.shared.frontmostApplication?.processIdentifier }
        var pid: pid_t = 0
        AXUIElementGetPid(value as! AXUIElement, &pid)
        return pid
    }

    public static func app() -> NSRunningApplication? {
        pid().flatMap { NSRunningApplication(processIdentifier: $0) } ?? NSWorkspace.shared.frontmostApplication
    }
}
