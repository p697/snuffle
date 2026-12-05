import AVFoundation
import Synchronization

/// One envelope per recording. The audio tap never schedules work or retains samples.
nonisolated final class DictationMeter: Sendable {
    private let envelope = Mutex<Double>(0)

    var level: Double { envelope.withLock { $0 } }

    func receive(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        let count = min(128, frames)
        guard count > 0 else { return }
        var power = 0.0
        let floats = buffer.floatChannelData?[0]
        let shorts = buffer.int16ChannelData?[0]
        let stride = buffer.stride
        for i in 0..<count {
            // Stagger the positions to avoid always sampling the same phase of a tone.
            let index = ((i * frames + (i * 73 % count) * (frames / count)) / count) * stride
            let sample = floats.map { Double($0[index]) } ?? Double(shorts?[index] ?? 0) / 32768
            power += sample * sample
        }
        let db = 10 * log10(max(1e-9, power / Double(count)))
        let target = max(0, min(1, (db + 52) / 40))
        envelope.withLock {
            $0 += (target - $0) * (target > $0 ? 0.8 : 0.35)
            if $0 < 0.01 { $0 = 0 }
        }
    }
}
