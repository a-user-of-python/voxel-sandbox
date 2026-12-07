import AVFoundation

/// Minimal synthesized audio (spec §14): impact / fracture / blast /
/// ignition / splash sounds are generated procedurally — no audio assets.
/// This is intentionally a small first pass; see PROGRESS.md.
final class AudioEngine {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var buffers: [SoundEvent.Kind: AVAudioPCMBuffer] = [:]
    private var started = false

    init() {
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        buffers[.impact] = makeNoise(duration: 0.09, decay: 14, lowpass: 0.25, format: format)
        buffers[.fracture] = makeCrackle(format: format)
        buffers[.blast] = makeNoise(duration: 0.55, decay: 5, lowpass: 0.08, format: format)
        buffers[.ignition] = makeNoise(duration: 0.3, decay: 3, lowpass: 0.4, format: format, swell: true)
        buffers[.splash] = makeNoise(duration: 0.22, decay: 8, lowpass: 0.5, format: format)
    }

    private func ensureStarted() {
        if started { return }
        started = true
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
        player.play()
    }

    func play(_ event: SoundEvent) {
        ensureStarted()
        guard let buffer = buffers[event.kind] else { return }
        player.volume = Float(min(1, max(0.05, event.intensity)))
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    private func makeNoise(duration: Float, decay: Float, lowpass: Float,
                           format: AVAudioFormat, swell: Bool = false) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(duration * 22050)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData![0]
        var lp: Float = 0
        var rng: UInt64 = 0x12345678
        for i in 0..<Int(frames) {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Float(Int64(bitPattern: rng) >> 40) / Float(1 << 23) - 1
            lp += lowpass * (white - lp)
            let t = Float(i) / Float(frames)
            var env = exp(-decay * t)
            if swell { env *= min(1, t * 6) }
            data[i] = lp * env * 0.9
        }
        return buffer
    }

    private func makeCrackle(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(0.28 * 22050)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData![0]
        var rng: UInt64 = 0xABCDEF
        var lp: Float = 0
        for i in 0..<Int(frames) {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Float(Int64(bitPattern: rng) >> 40) / Float(1 << 23) - 1
            lp += 0.5 * (white - lp)
            let t = Float(i) / Float(frames)
            // Clustered pops.
            let pop = (sin(t * 90) > 0.86 || sin(t * 47 + 2) > 0.92) ? Float(1) : Float(0.25)
            data[i] = lp * exp(-4 * t) * pop
        }
        return buffer
    }
}
