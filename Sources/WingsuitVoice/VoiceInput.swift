import AVFoundation
import FluidAudio
import WingsuitCore

/// Speech to text, entirely on this Mac.
///
/// Same engine the Hex dictation app used: NVIDIA's Parakeet model, converted
/// to Core ML and run on the Neural Engine by the FluidAudio package. Nothing
/// is uploaded and there is no per-minute price, which matters for a tool
/// that listens all day. Skydive sends raw audio to its model instead; that
/// needs a model trained to take audio and a metered realtime connection.
public final class VoiceInput: @unchecked Sendable {
    public struct Result: Sendable {
        public var text: String
        public var audioSeconds: Double
        public var transcribeMs: Double
    }

    private var asr: AsrManager?
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private let lock = NSLock()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    public init() {}

    /// Download (first run only) and load the model. Do this at launch so the
    /// first spoken command does not pay for it.
    public func prepare() async throws {
        let models = try await AsrModels.downloadAndLoad(version: .v3)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        asr = manager
    }

    public var isReady: Bool { asr != nil }

    public func startRecording() throws {
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw WingsuitError("no microphone available") }
        converter = AVAudioConverter(from: format, to: target)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    /// The model wants 16 kHz mono. Microphones deliver 44.1 or 48 kHz.
    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = out.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
        lock.lock(); samples += chunk; lock.unlock()
    }

    public func stopRecording() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    public func transcribe(_ audio: [Float]) async throws -> Result {
        guard let asr else { throw WingsuitError("voice model is not loaded; call prepare() first") }
        var padded = audio
        // The model needs about a second of audio to work with.
        if padded.count < 16_000 { padded += [Float](repeating: 0, count: 16_000 - padded.count) }
        let start = Date()
        // A fresh decoder state per utterance: commands are independent.
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(padded, decoderState: &state)
        return Result(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                      audioSeconds: Double(audio.count) / 16_000,
                      transcribeMs: Date().timeIntervalSince(start) * 1000)
    }

    /// Transcribe an audio file. Useful for testing with no microphone.
    public func transcribe(file: URL) async throws -> Result {
        guard let asr else { throw WingsuitError("voice model is not loaded; call prepare() first") }
        let audioFile = try AVAudioFile(forReading: file)
        let seconds = Double(audioFile.length) / audioFile.processingFormat.sampleRate
        let start = Date()
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(file, decoderState: &state)
        return Result(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                      audioSeconds: seconds, transcribeMs: Date().timeIntervalSince(start) * 1000)
    }
}
