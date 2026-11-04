import Foundation

// Callback-local numeric evidence only. Read after AudioOutputUnitStop; never
// infer missing audio from transcript words or from an unavailable timestamp.
struct AudioFrameIntegrity: Codable {
    private(set) var buffers = 0
    private(set) var renderedFrames: Int64 = 0
    private(set) var timestampedBuffers = 0
    private(set) var unavailableTimestamps = 0
    private(set) var checkedBoundaries = 0
    private(set) var discontinuities = 0
    private(set) var gapFrames: Int64 = 0
    private(set) var overlapFrames: Int64 = 0
    private(set) var maxBoundaryErrorFrames = 0.0
    private(set) var continuity = "unobserved"
    private var expectedNext: Double?

    // A timeline jump is evidence of an interrupted stream, not a claim about
    // which word is wrong. One-frame fractional timestamp differences remain
    // visible in metadata but do not reject a recording.
    mutating func observe(sampleTime: Double?, frames: UInt32) {
        guard frames > 0 else { return }
        buffers += 1; renderedFrames += Int64(frames)
        guard let sampleTime, sampleTime.isFinite, sampleTime.ulp <= 0.5 else {
            unavailableTimestamps += 1; expectedNext = nil
            continuity = discontinuities > 0 ? "discontinuous" : "unproven"
            return
        }
        timestampedBuffers += 1
        if let expectedNext {
            checkedBoundaries += 1
            let difference = sampleTime-expectedNext
            maxBoundaryErrorFrames = max(maxBoundaryErrorFrames,abs(difference))
            if abs(difference) > 1 {
                discontinuities += 1
                // Large/reset timebases must not trap during integer conversion.
                // The finite, <=0.5-ULP sample positions above bound this delta
                // below 2^54, safely inside Int64 without clamping the evidence.
                let count = Int64(abs(difference).rounded())
                if difference > 0 { gapFrames += count } else { overlapFrames += count }
            }
        }
        expectedNext = sampleTime+Double(frames)
        continuity = discontinuities > 0 ? "discontinuous" : unavailableTimestamps > 0 || checkedBoundaries == 0 ? "unproven" : "continuous_within_one_frame"
    }

    enum CodingKeys: String, CodingKey {
        case buffers, renderedFrames, timestampedBuffers, unavailableTimestamps, checkedBoundaries
        case discontinuities, gapFrames, overlapFrames, maxBoundaryErrorFrames, continuity
    }
}

struct AudioConversionIntegrity: Codable {
    var sourceFrames: Int64
    var outputFrames: Int64
    var expectedOutputFrames: Double
}
