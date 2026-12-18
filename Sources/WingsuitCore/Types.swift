import Foundation

// The vocabulary every layer shares. Nothing in here touches the OS.

public struct Rect: Codable, Equatable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }
    public var centerX: Double { x + w / 2 }
    public var centerY: Double { y + h / 2 }
    public static let zero = Rect(x: 0, y: 0, w: 0, h: 0)
}

/// One thing on screen the agent can read or operate, taken from the
/// accessibility tree rather than from pixels.
public struct UIElement: Equatable, Sendable {
    /// Short number shown to the model. Stable for the whole session.
    public var id: Int
    /// Identity that survives re-reading the tree (role + label + ancestry).
    public var key: String
    public var role: String
    public var label: String
    public var value: String?
    public var frame: Rect
    public var enabled: Bool
    public var focused: Bool
    public var depth: Int
    /// True when the OS can press this directly, with no mouse movement.
    public var pressable: Bool
    public var secure: Bool

    public init(
        id: Int = 0, key: String, role: String, label: String, value: String? = nil,
        frame: Rect = .zero, enabled: Bool = true, focused: Bool = false, depth: Int = 0,
        pressable: Bool = false, secure: Bool = false
    ) {
        self.id = id; self.key = key; self.role = role; self.label = label; self.value = value
        self.frame = frame; self.enabled = enabled; self.focused = focused; self.depth = depth
        self.pressable = pressable; self.secure = secure
    }
}

/// What the agent knows about the screen at one instant.
public struct Observation: Sendable {
    public var app: String
    public var window: String
    public var elements: [UIElement]
    /// A dialog, sheet or alert is up. Blind typing stops when this flips on.
    public var hasModal: Bool
    /// JPEG of the screen. Only present when the tree alone is not enough.
    public var image: Data?
    /// Multiply image pixel coordinates by this to get screen points.
    public var imageScale: Double
    /// Screen position of the image's top-left corner. The image is cropped
    /// to the window being worked on, so its (0,0) is not the screen's.
    /// A ready-made description of the screen, for environments that are
    /// not made of labelled controls (a game board, a terminal). When set,
    /// it is shown to the model in place of the element list.
    public var raw: String?
    public var imageOriginX = 0.0
    public var imageOriginY = 0.0
    public var capturedAt: Date

    public init(
        app: String, window: String, elements: [UIElement], hasModal: Bool = false,
        image: Data? = nil, imageScale: Double = 1, capturedAt: Date = Date()
    ) {
        self.app = app; self.window = window; self.elements = elements; self.hasModal = hasModal
        self.image = image; self.imageScale = imageScale; self.capturedAt = capturedAt
    }

    public func element(_ id: Int) -> UIElement? { elements.first { $0.id == id } }
    public var focused: UIElement? { elements.first { $0.focused } }
}

/// How eager perception should be about attaching a screenshot.
public enum ImagePolicy: String, Sendable {
    /// Text tree only. Cheapest and fastest.
    case never
    /// Attach a screenshot only when the tree is too sparse to act on.
    case auto
    /// Always attach. This is the classic screenshot loop.
    case always
}

public struct SettleResult: Sendable {
    public var changed: Bool
    public var waited: Double
    public init(changed: Bool, waited: Double) { self.changed = changed; self.waited = waited }
}

/// The body: something that can be seen and operated. The real one is
/// `MacEnvironment`; tests and the demo use `SimDesktop`.
public protocol Environment: AnyObject {
    func observe(image: ImagePolicy) async throws -> Observation
    /// Returns a short note for the model ("ok", "pressed", ...). Throws on failure.
    func perform(_ action: Action, in observation: Observation) async throws -> String
    /// Wait until the screen stops changing, instead of sleeping a fixed time.
    ///
    /// `quick` is for the gap between two actions of one batch: return as
    /// soon as the app has handled the action. The full wait is for the
    /// moment before the model looks, when a late change would be missed.
    func settle(timeout: Double, quick: Bool) async -> SettleResult
    /// What an action will really do, when the body knows more than the
    /// action line says (a shortcut's menu command). Used by the safety gate.
    func meaning(of action: Action) -> String?
}

extension Environment {
    public func meaning(of action: Action) -> String? { nil }
}

public struct Usage: Sendable, Equatable {
    public var input = 0
    public var cachedInput = 0
    public var output = 0
    /// Input tokens written to the provider's cache this turn (billed above
    /// the normal input price by some providers). Included in `input`.
    public var cacheWrite = 0
    /// What the provider itself says this cost, when it says. Otherwise the
    /// cost is worked out from token counts and a price table.
    public var costUSD = 0.0
    public init(input: Int = 0, cachedInput: Int = 0, output: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.cachedInput = cachedInput; self.output = output; self.cacheWrite = cacheWrite
    }
    public static func + (a: Usage, b: Usage) -> Usage {
        var sum = Usage(input: a.input + b.input, cachedInput: a.cachedInput + b.cachedInput, output: a.output + b.output,
                        cacheWrite: a.cacheWrite + b.cacheWrite)
        sum.costUSD = a.costUSD + b.costUSD
        return sum
    }
}

public struct ChatMessage: Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var text: String
    public var imageJPEG: Data?
    public init(role: Role, text: String, imageJPEG: Data? = nil) {
        self.role = role; self.text = text; self.imageJPEG = imageJPEG
    }
}

public enum PlanChunk: Sendable {
    case text(String)
    case usage(Usage)
}

/// The brain: any model that can stream text. Actions are plain lines of
/// text, so there is no tool-calling API to depend on.
public protocol Planner: Sendable {
    var name: String { get }
    func stream(system: String, messages: [ChatMessage]) -> AsyncThrowingStream<PlanChunk, Error>
    /// Get ready before a task arrives (open a connection, start a tool).
    func warm(system: String)
}

extension Planner {
    public func warm(system: String) {}
}

// MARK: - Decisions (classifier models)

public struct Question: Sendable {
    public enum Kind: Sendable {
        case yesNo
        case choice([String: String])
    }
    public var key: String
    public var kind: Kind
    public var instructions: String
    public init(key: String, kind: Kind, instructions: String) {
        self.key = key; self.kind = kind; self.instructions = instructions
    }
}

public struct Answer: Sendable, Equatable {
    /// Probability of "yes" for a yes/no question.
    public var yes: Double?
    public var choice: String?
    public var probabilities: [String: Double]
    public init(yes: Double? = nil, choice: String? = nil, probabilities: [String: Double] = [:]) {
        self.yes = yes; self.choice = choice; self.probabilities = probabilities
    }
}

/// A model that picks from options instead of writing text
/// (Gemini Decision, Jev). Many questions ride on one request.
public protocol Decider: Sendable {
    var name: String { get }
    func decide(context: String, imageJPEG: Data?, questions: [Question]) async throws -> [String: Answer]
}

public struct WingsuitError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}
