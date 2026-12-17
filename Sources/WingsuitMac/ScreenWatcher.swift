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

    public func start() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw WingsuitError("Screen Recording permission is not granted. Run `wingsuit doctor`.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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
        config.showsCursor = true
        config.queueDepth = 3
        pixelSize = CGSize(width: config.width, height: config.height)
        scale = 1 / factor

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    public func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer else { return }
        // `.complete` means the content changed; idle frames never get here.
        var dirtyArea = Double(pixelSize.width * pixelSize.height)
        if let rects = info[.dirtyRects] as? [NSDictionary] {
            dirtyArea = rects.reduce(0.0) { total, dict in
                let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) ?? .zero
                return total + Double(rect.width * rect.height)
            }
        }
        let significant = dirtyArea >= Double(pixelSize.width * pixelSize.height) * noiseFraction
        lock.lock()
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
    public func jpeg(quality: Double = 0.6) -> Data? {
        lock.lock(); let buffer = latest; lock.unlock()
        guard let buffer else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        return context.jpegRepresentation(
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
