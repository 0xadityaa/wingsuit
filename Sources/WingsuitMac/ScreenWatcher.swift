import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit
import WingsuitCore

/// A continuous view of the screen, kept open for the whole session.
///
/// This is the local half of what Skydive calls a "live video feed". The
/// stream does two jobs, and neither is "send every frame to a model":
///
///   1. A screenshot is always already in memory. Taking one costs an
///      encode, not a capture.
///   2. The OS reports which frames actually changed. "The screen has been
///      still for 120 ms" replaces "sleep one second and hope".
private final class BoundedOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; if taken { return false }; taken = true; return true }
}
private final class BoundedWork<T>: @unchecked Sendable {
    let work: () async throws -> T
    init(_ work: @escaping () async throws -> T) { self.work = work }
}

/// Run a ScreenCaptureKit call with a time limit. The capture service can
/// stop answering (it did, for half an hour, during a benchmark), and an
/// agent must fall back to the accessibility tree rather than wait on it.
/// Returns nil on timeout; the abandoned call is left to finish on its own.
func bounded<T>(_ seconds: Double, _ work: @escaping () async throws -> T) async -> T? {
    let once = BoundedOnce(), box = BoundedWork(work)
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        Task.detached {
            let value = try? await box.work()
            if once.take() { continuation.resume(returning: value) }
        }
        Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if once.take() { continuation.resume(returning: nil) }
        }
    }
}

public final class ScreenWatcher: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "wingsuit.screen")
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var lastChange = Date.distantPast
    private var changes = 0
    private let context = CIContext(options: [.useSoftwareRenderer: false])

    /// Screen points per image pixel. Multiply a model's pixel coordinate by this.
    public private(set) var scale: Double = 1
    public private(set) var pixelSize = CGSize.zero
    /// Longest edge of what the model sees. 1280 keeps text legible and the
    /// token count near the floor for most vision models.
    public var longEdge: Double = 1280
    /// Changes smaller than this fraction of the screen (a blinking caret, a
    /// clock tick) do not count as the screen moving.
    public var noiseFraction = 0.0004
    /// The window being worked on, in screen points. Motion elsewhere on the
    /// display (a video, a chat scrolling in another app) is ignored, and
    /// screenshots are cropped to it.
    public var focus: CGRect? {
        get { lock.lock(); defer { lock.unlock() }; return focusRect }
        set { lock.lock(); focusRect = newValue; lock.unlock() }
    }
    private var focusRect: CGRect?
    private var lastSamples: [UInt32] = []
    public static let debug = ProcessInfo.processInfo.environment["WINGSUIT_DEBUG_SCREEN"] != nil

    public func start() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw WingsuitError("Screen Recording permission is not granted. Run `wingsuit doctor`.")
        }
        guard let content = await bounded(5, { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }) else {
            throw WingsuitError("the screen capture service did not answer")
        }
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw WingsuitError("no display found")
        }
        // Leave our own overlay out of the picture so the agent never reads its own annotations.
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let factor = min(1, longEdge / Double(max(display.width, display.height)))
        let config = SCStreamConfiguration()
        config.width = Int(Double(display.width) * factor)
        config.height = Int(Double(display.height) * factor)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // The pointer is the person's. It should neither appear in what the
        // model sees nor count as the screen changing.
        config.showsCursor = false
        config.queueDepth = 3
        pixelSize = CGSize(width: config.width, height: config.height)
        scale = 1 / factor

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        guard await bounded(5, { try await stream.startCapture(); return true }) == true else {
            throw WingsuitError("the screen capture stream did not start")
        }
        self.stream = stream
    }

    public func stop() async {
        if let stream { _ = await bounded(2) { try await stream.stopCapture() } }
        stream = nil
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }
        // The OS also reports "dirty rectangles", but they are too coarse to
        // use: any window changing anywhere, even one excluded from this
        // capture, marks the whole display dirty. So compare pixels directly,
        // on a sparse grid inside the window being worked on.
        lock.lock()
        let region = (focusRect.map {
            CGRect(x: $0.minX / scale, y: $0.minY / scale, width: $0.width / scale, height: $0.height / scale)
        } ?? CGRect(origin: .zero, size: pixelSize))
            .intersection(CGRect(origin: .zero, size: pixelSize)).integral
        let step = focusRect == nil ? 6 : 3
        var samples: [UInt32] = []
        if !region.isNull, region.width > 1, region.height > 1 {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
                let maxX = min(Int(region.maxX), CVPixelBufferGetWidth(buffer))
                let maxY = min(Int(region.maxY), CVPixelBufferGetHeight(buffer))
                samples.reserveCapacity((maxX - Int(region.minX)) * (maxY - Int(region.minY)) / (step * step) + 16)
                for y in stride(from: Int(region.minY), to: maxY, by: step) {
                    let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt32.self)
                    for x in stride(from: Int(region.minX), to: maxX, by: step) { samples.append(row[x]) }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        var differing = samples.count
        if samples.count == lastSamples.count {
            differing = 0
            for i in 0..<samples.count where samples[i] != lastSamples[i] { differing += 1 }
        }
        lastSamples = samples
        let significant = Double(differing) >= max(4, Double(samples.count) * noiseFraction)
        if Self.debug {
            FileHandle.standardError.write("\(Int(Date().timeIntervalSince1970 * 1000) % 100000) frame differing=\(differing)/\(samples.count) significant=\(significant)\n".data(using: .utf8)!)
        }
        latest = buffer
        if significant {
            lastChange = Date()
            changes += 1
        }
        lock.unlock()
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); self.stream = nil; lock.unlock()
    }

    public var isRunning: Bool { stream != nil }

    /// The current frame as a JPEG. No capture happens here, only an encode.
    public func jpeg(quality: Double = 0.6) -> Data? { capture(quality: quality)?.data }

    /// The current frame cropped to `focus`, with the screen position of its
    /// top-left corner.
    public func capture(quality: Double = 0.6) -> (data: Data, origin: CGPoint)? {
        lock.lock(); let buffer = latest; let focus = focusRect; lock.unlock()
        guard let buffer else { return nil }
        var image = CIImage(cvPixelBuffer: buffer)
        var origin = CGPoint.zero
        if let focus {
            let full = image.extent
            let wanted = CGRect(x: focus.minX / scale, y: focus.minY / scale, width: focus.width / scale, height: focus.height / scale)
                .intersection(CGRect(x: 0, y: 0, width: full.width, height: full.height)).integral
            if !wanted.isNull, wanted.width > 8, wanted.height > 8 {
                // Core Image counts y from the bottom; the screen counts from the top.
                let flipped = CGRect(x: wanted.minX, y: full.height - wanted.maxY, width: wanted.width, height: wanted.height)
                image = image.cropped(to: flipped).transformed(by: CGAffineTransform(translationX: -flipped.minX, y: -flipped.minY))
                origin = CGPoint(x: wanted.minX * scale, y: wanted.minY * scale)
            }
        }
        guard let data = encode(image, quality: quality) else { return nil }
        return (data, origin)
    }

    /// One screenshot of a single window, taken from the window server
    /// rather than from the display, so it works even when another app
    /// covers the window. Used when the agent works on an app in the
    /// background. One image pixel is one screen point.
    public func windowShot(pid: pid_t, frame: CGRect, quality: Double = 0.6) async -> (data: Data, origin: CGPoint)? {
        guard CGPreflightScreenCaptureAccess(),
              let content = await bounded(3, { try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }) else { return nil }
        let candidates = content.windows.filter { $0.owningApplication?.processID == pid && $0.frame.width > 40 }
        // The window whose frame is closest to the one accessibility reported.
        guard let window = candidates.min(by: {
            abs($0.frame.minX - frame.minX) + abs($0.frame.width - frame.width) + abs($0.frame.minY - frame.minY)
                < abs($1.frame.minX - frame.minX) + abs($1.frame.width - frame.width) + abs($1.frame.minY - frame.minY)
        }) else { return nil }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width)
        config.height = Int(window.frame.height)
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = await bounded(3, { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }),
              let data = encode(CIImage(cgImage: image), quality: quality) else { return nil }
        return (data, window.frame.origin)
    }

    private func encode(_ image: CIImage, quality: Double) -> Data? {
        context.jpegRepresentation(
            of: image, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality])
    }

    private func motion(since: Int) -> (still: Double, changed: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (Date().timeIntervalSince(lastChange), changes > since)
    }

    public func changeCount() -> Int { lock.lock(); defer { lock.unlock() }; return changes }

    /// Return as soon as the screen has been still for `quiet` seconds.
    /// `since` is the change count taken just before the action was posted.
    public func settle(since: Int, quiet: Double = 0.12, minimum: Double = 0.04, timeout: Double) async -> SettleResult {
        let start = Date()
        while true {
            let elapsed = Date().timeIntervalSince(start)
            let (still, changed) = motion(since: since)
            // Nothing moved at all: give the app a brief chance to start reacting, then go.
            if !changed && elapsed >= max(minimum, quiet) { return SettleResult(changed: false, waited: elapsed) }
            if changed && still >= quiet { return SettleResult(changed: true, waited: elapsed) }
            if elapsed >= timeout { return SettleResult(changed: changed, waited: elapsed) }
            try? await Task.sleep(nanoseconds: 12_000_000)
        }
    }
}
