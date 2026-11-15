import AVFoundation
import Synchronization

/// Single audio-callback producer / single background consumer. All storage is
/// reserved before AudioOutputUnitStart. The producer never writes files,
/// dispatches work, waits for a lock, or overwrites an occupied slot.
final class CaptureBufferQueue {
    private let buffers: [AVAudioPCMBuffer]
    private let lengths: UnsafeMutablePointer<AVAudioFrameCount>
    private let head = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)
    private let capacity: AVAudioFrameCount
    private let channels: Int

    init(format: AVAudioFormat, frameCapacity: AVAudioFrameCount, slots: Int = 128) throws {
        guard slots >= 2, slots <= 512, frameCapacity > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              format.channelCount > 0,
              Double(slots) * Double(frameCapacity) * Double(format.channelCount) * 4 <= 64 * 1024 * 1024 else {
            throw ZiError("麦克风缓冲容量不受支持。")
        }
        var allocated: [AVAudioPCMBuffer] = []
        for _ in 0..<slots {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else { throw ZiError("无法分配录音缓冲。") }
            // Touch storage before starting the real-time callback.
            for channel in 0..<Int(format.channelCount) { memset(buffer.floatChannelData![channel], 0, Int(frameCapacity) * 4) }
            allocated.append(buffer)
        }
        buffers = allocated; capacity = frameCapacity; channels = Int(format.channelCount)
        lengths = .allocate(capacity: slots); lengths.initialize(repeating: 0, count: slots)
    }
    deinit { lengths.deinitialize(count: buffers.count); lengths.deallocate() }

    /// False means an explicit recording failure, never a silently dropped slice.
    func enqueue(_ source: AVAudioPCMBuffer) -> Bool {
        guard source.frameLength <= capacity, !source.format.isInterleaved, Int(source.format.channelCount) == channels,
              let input = source.floatChannelData else { return false }
        if source.frameLength == 0 { return true }
        let write = head.load(ordering: .relaxed), next = (write + 1) % buffers.count
        guard next != tail.load(ordering: .acquiring) else { return false }
        let output = buffers[write].floatChannelData!
        for channel in 0..<channels { memcpy(output[channel], input[channel], Int(source.frameLength) * 4) }
        lengths[write] = source.frameLength
        head.store(next, ordering: .releasing)
        return true
    }

    /// The handler must finish using the borrowed buffer before returning.
    /// A snapshot bounds each drain even while the producer continues recording.
    func drain(_ consume: (AVAudioPCMBuffer) -> Void) {
        let end = head.load(ordering: .acquiring)
        var read = tail.load(ordering: .relaxed)
        while read != end {
            let buffer = buffers[read]; buffer.frameLength = lengths[read]
            consume(buffer)
            read = (read + 1) % buffers.count
            tail.store(read, ordering: .releasing)
        }
    }
}
