import AVFoundation
import UIKit

/// Haptics and the optional ticks. Both follow the person's settings; sound also respects the silent switch.
@MainActor
final class Feedback {
    var hapticsOn = true
    var soundOn = false

    private lazy var light = UIImpactFeedbackGenerator(style: .light)
    private lazy var medium = UIImpactFeedbackGenerator(style: .medium)
    private lazy var rigid = UIImpactFeedbackGenerator(style: .rigid)
    private lazy var notice = UINotificationFeedbackGenerator()
    private lazy var soft = UIImpactFeedbackGenerator(style: .soft)
    private lazy var selection = UISelectionFeedbackGenerator()
    private lazy var synth = ToneSynth()

    func press() {
        guard hapticsOn else { return }
        medium.impactOccurred()
        light.prepare()
    }

    func release() {
        guard hapticsOn else { return }
        light.impactOccurred(intensity: 0.7)
    }

    /// Crisp selection tick for discrete controls, chart scrubbing and drag swaps.
    func select() {
        guard hapticsOn else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    func prepareSelection() {
        guard hapticsOn else { return }
        selection.prepare()
    }

    /// Light tactile click for toggles and secondary actions.
    func toggle(on: Bool) {
        guard hapticsOn else { return }
        light.impactOccurred(intensity: on ? 0.6 : 0.42)
        light.prepare()
    }

    func tap() {
        guard hapticsOn else { return }
        light.impactOccurred(intensity: 0.45)
    }

    func warning() {
        guard hapticsOn else { return }
        notice.notificationOccurred(.warning)
    }

    func success() {
        guard hapticsOn else { return }
        notice.notificationOccurred(.success)
    }

    func error() {
        guard hapticsOn else { return }
        notice.notificationOccurred(.error)
    }

    /// One digit column settling.
    func tick(column: Int) {
        if hapticsOn {
            rigid.impactOccurred(intensity: min(0.62, 0.36 + Double(column) * 0.04))
            rigid.prepare()
        }
        if soundOn { synth.play(frequency: 1050 + Double(column) * 90, duration: 0.04) }
    }

    /// A card that read nothing new: one soft, low beat where the ticks would be.
    func settle() {
        if hapticsOn {
            light.impactOccurred(intensity: 0.42)
            light.prepare()
        }
        if soundOn { synth.play(frequency: 620, duration: 0.05) }
    }

    func sale() {
        if hapticsOn { notice.notificationOccurred(.success) }
        if soundOn {
            synth.play(frequency: 880, duration: 0.12)
            synth.play(frequency: 1320, duration: 0.22, delay: 0.1)
        }
    }

    /// Something 问问 went to look at came back: the cat nods.
    func found() {
        guard hapticsOn else { return }
        soft.impactOccurred(intensity: 0.4)
        soft.prepare()
    }

    /// A paw pressed down like a stamp.
    func stamp() {
        guard hapticsOn else { return }
        medium.impactOccurred(intensity: 0.8)
    }

    /// The cat poked.
    func poke() {
        guard hapticsOn else { return }
        soft.impactOccurred(intensity: 0.55)
    }

    /// The cat cheering an answer.
    func cheer() {
        guard hapticsOn else { return }
        light.impactOccurred(intensity: 0.8)
    }

    /// One beat of the cat's purr, about nine a second while it lasts.
    func purr() {
        guard hapticsOn else { return }
        soft.impactOccurred(intensity: 0.35)
        soft.prepare()
    }

    /// One paw pressing the button while the cat kneads.
    func knead() {
        guard hapticsOn else { return }
        soft.impactOccurred(intensity: 0.55)
        soft.prepare()
    }

    /// The cat rummaging inside the button for a gift.
    func rummage() {
        guard hapticsOn else { return }
        rigid.impactOccurred(intensity: 0.5)
        rigid.prepare()
    }

    /// Wakes what a refresh plays right after the press: the release, a quiet card's beat and the digit ticks.
    func prepare() {
        guard hapticsOn else { return }
        light.prepare()
        rigid.prepare()
        notice.prepare()
    }
}

/// Short sine tones made on the fly, so the app ships no audio files.
@MainActor
private final class ToneSynth {
    private struct Key: Hashable {
        let freq: Int
        let durationMs: Int
        let delayMs: Int
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var ready = false
    private var cache: [Key: AVAudioPCMBuffer] = [:]

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func play(frequency: Double, duration: Double, delay: Double = 0) {
        do {
            if !ready || !engine.isRunning {
                try AVAudioSession.sharedInstance().setCategory(.ambient)
                try engine.start()
                if !player.isPlaying { player.play() }
                ready = true
            }
        } catch {
            ready = false
            return
        }
        let key = Key(freq: Int(frequency.rounded()), durationMs: Int((duration * 1000).rounded()), delayMs: Int((delay * 1000).rounded()))
        let buffer: AVAudioPCMBuffer
        if let cached = cache[key] {
            buffer = cached
        } else {
            guard let built = buildBuffer(frequency: frequency, duration: duration, delay: delay) else { return }
            if cache.count >= 32 { cache.removeAll(keepingCapacity: true) }
            cache[key] = built
            buffer = built
        }
        player.scheduleBuffer(buffer)
    }

    private func buildBuffer(frequency: Double, duration: Double, delay: Double) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let silence = Int(delay * rate)
        let active = max(1, Int(duration * rate))
        let frames = active + silence
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for index in 0..<silence { samples[index] = 0 }
        // Quick exponential decay via multiplicative step instead of per-sample pow().
        let phaseStep = 2 * Double.pi * frequency / rate
        let decayStep = pow(0.0001 / 0.06, 1.0 / Double(active))
        var envelope = 0.06
        for index in 0..<active {
            samples[silence + index] = Float(sin(phaseStep * Double(index)) * envelope)
            envelope *= decayStep
        }
        return buffer
    }
}
