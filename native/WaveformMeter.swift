import Foundation

// Display-only analysis, called by the existing background capture consumer.
// Never writes samples or changes recording gain / recognition input.
struct WaveformMeter {
    private var maximumRMS = 0.0
    private var lastEmission: TimeInterval?
    static func displayLevel(rms: Double) -> Double {
        guard rms.isFinite, rms > 0 else { return 0 }
        // Fixed dB range: retain quiet speech without amplifying silence to full
        // height. This is not VAD: audible background sound can still animate.
        let db = 20 * log10(rms)
        // Keep the old low-level sensitivity, with extra headroom above
        // -30 dB so louder syllables do not all draw at the same height.
        let knee = 28.0 / 38.0
        if db <= -30 { return max(0, (db + 58) / 38) }
        return min(1, knee + (1 - knee) * (db + 30) / 24)
    }
    mutating func consume(_ samples: UnsafePointer<Float>, count: Int, now: TimeInterval) -> Double? {
        guard count > 0, now.isFinite else { return nil }
        var energy = 0.0
        for index in 0..<count {
            let value = Double(samples[index])
            if value.isFinite { energy += value * value }
        }
        // Examine every buffer BEFORE throttling; preserve the loudest brief
        // syllable in the display interval, rather than sampling one buffer.
        maximumRMS = max(maximumRMS, sqrt(energy / Double(count)))
        if let lastEmission, now - lastEmission < 1.0 / 60 { return nil }
        self.lastEmission = now
        let level = Self.displayLevel(rms: maximumRMS)
        maximumRMS = 0
        return level
    }
}

// At most one UI update is queued, even if the main thread stalls. Coalesce
// peaks briefly, discard old signal instead of replaying a delayed waveform.
final class WaveformLevelRelay {
    private let lock = NSLock()
    private var scheduled = false
    private var peak = 0.0
    private var timestamp = 0.0
    func submit(_ value: Double, deliver: @escaping (Double) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if now - timestamp > 0.2 { peak = 0 }
        if value >= peak { peak = value; timestamp = now }
        let enqueue = !scheduled; scheduled = true
        lock.unlock()
        guard enqueue else { return }
        DispatchQueue.main.async { [self] in
            lock.lock()
            let value = ProcessInfo.processInfo.systemUptime - timestamp <= 0.2 ? peak : 0
            peak = 0; scheduled = false
            lock.unlock()
            deliver(value)
        }
    }
}
