import AVFoundation

// Prepared once per session. Each beat only schedules the same immutable buffer.
// The player stays running between cues; interrupts prevents stale cue queues.
@MainActor
final class BeatAudioEngine {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let buffer: AVAudioPCMBuffer
    private let accentedBuffer: AVAudioPCMBuffer
    private var monitoringOutput = false

    init(voice: ClickVoice) throws {
        buffer = try Self.makeBuffer(voice: voice)
        accentedBuffer = try Self.makeBuffer(voice: voice, accented: true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
    }

    func start() throws {
        player.prepare(withFrameCount: buffer.frameLength)
        engine.prepare()
        try engine.start()
        player.play()
    }

    func trigger(accented: Bool = false) -> Bool {
        guard engine.isRunning, player.isPlaying else { return false }
        player.scheduleBuffer(accented ? accentedBuffer : buffer, at: nil, options: .interrupts, completionHandler: nil)
        return true
    }

    /// Reports when each click reaches the speaker, for the end-to-end latency evaluation.
    /// A tap on the main mixer finds the first audible sample of each click on the audio
    /// host clock, then adds the route's reported output latency. The handler runs on the
    /// audio tap thread. Pass nil to remove the tap. Live beat playback is unchanged.
    func monitorOutput(outputLatency: TimeInterval, _ handler: (@Sendable (TimeInterval) -> Void)?) {
        if monitoringOutput { engine.mainMixerNode.removeTap(onBus: 0); monitoringOutput = false }
        guard let handler else { return }
        let mixer = engine.mainMixerNode
        mixer.installTap(onBus: 0, bufferSize: 256, format: mixer.outputFormat(forBus: 0),
                         block: Self.onsetTap(outputLatency: outputLatency, handler: handler))
        monitoringOutput = true
    }

    /// Built outside the main actor so the tap block is not main-actor isolated.
    nonisolated private static func onsetTap(outputLatency: TimeInterval,
                                             handler: @escaping @Sendable (TimeInterval) -> Void) -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        let detector = OnsetDetector()
        return { buffer, when in
            guard when.isHostTimeValid, let samples = buffer.floatChannelData?[0] else { return }
            let base = AVAudioTime.seconds(forHostTime: when.hostTime)
            let rate = buffer.format.sampleRate
            for frame in detector.onsets(samples, count: Int(buffer.frameLength), quietFrames: Int(rate * 0.02)) {
                handler(base + Double(frame) / rate + outputLatency)
            }
        }
    }

    /// A click starts where the signal crosses the threshold after at least 20 ms of silence.
    /// Clicks are 60 ms long and at least 250 ms apart, so each produces one onset.
    private final class OnsetDetector: @unchecked Sendable {
        private var quiet = Int.max / 2 // only touched on the tap thread
        func onsets(_ samples: UnsafePointer<Float>, count: Int, quietFrames: Int) -> [Int] {
            var found: [Int] = []
            for i in 0..<count {
                if abs(samples[i]) > 0.01 {
                    if quiet >= quietFrames { found.append(i) }
                    quiet = 0
                } else { quiet += 1 }
            }
            return found
        }
    }

    func stop() {
        monitorOutput(outputLatency: 0, nil)
        player.stop() // Discards scheduled audio before shutting down the graph.
        engine.stop()
        engine.reset()
    }

    nonisolated static func makeBuffer(voice: ClickVoice, accented: Bool = false) throws -> AVAudioPCMBuffer {
        // BeatSound generates a 44-byte PCM header followed by mono 16-bit LE,
        // 44.1 kHz samples. Keep the existing voice/envelope exactly unchanged.
        let wav = Array(BeatSound.wavData(voice: voice, accented: accented))
        let frames = (wav.count - 44) / 2
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { throw AudioError.prepare }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let value = UInt16(wav[44+i*2]) | UInt16(wav[45+i*2]) << 8
            channel[i] = Float(Int16(bitPattern: value)) / 32768
        }
        return buffer
    }

    enum AudioError: LocalizedError {
        case prepare
        var errorDescription: String? { "Could not prepare the beat audio buffer." }
    }
}
