import Foundation

// A critically damped display-only trajectory. Retain velocity when audio
// targets change: first-order interpolation preserves position but snaps speed.
struct WaveformMotion {
    private(set) var value = 0.0
    private(set) var velocity = 0.0
    mutating func advance(target: Double, deltaTime: TimeInterval) {
        guard deltaTime.isFinite, deltaTime > 0 else { return }
        let dt = min(0.05, deltaTime)
        let target = target.isFinite ? min(1, max(0, target)) : 0
        let omega = target > value ? 65.0 : 22.0
        let offset = value - target
        let c = velocity + omega * offset
        let decay = exp(-omega * dt)
        value = target + (offset + c * dt) * decay
        velocity = (velocity - omega * c * dt) * decay
        // Hard bounds only at physical display limits; no overshoot outside
        // the capsule and no oscillation below the silent baseline.
        if value < 0 { value = 0; velocity = 0 }
        if value > 1 { value = 1; velocity = 0 }
    }
}
