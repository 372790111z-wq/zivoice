import Foundation

func audioIntegrityChecks() throws -> [String] {
    var passed:[String] = []
    func check(_ yes:Bool,_ name:String) throws { guard yes else {throw ZiError("音频完整性检查失败："+name)};passed.append(name) }
    var healthy=AudioFrameIntegrity(), position = -512.0
    for frames:UInt32 in [128,512,1024,63,4096] {healthy.observe(sampleTime:position,frames:frames);position += Double(frames)}
    try check(healthy.discontinuities==0 && healthy.checkedBoundaries==4 && healthy.renderedFrames==5823 && healthy.continuity=="continuous_within_one_frame","capture-variable-buffer-sizes-and-negative-start-time-preserve-all-frame-counts")
    var gap=AudioFrameIntegrity();gap.observe(sampleTime:0,frames:512);gap.observe(sampleTime:768,frames:128);gap.observe(sampleTime:896,frames:64)
    try check(gap.discontinuities==1 && gap.gapFrames==256 && gap.overlapFrames==0 && gap.continuity=="discontinuous","capture-proven-timeline-gap-is-recorded-once-and-remains-failed-after-recovery")
    var overlap=AudioFrameIntegrity();overlap.observe(sampleTime:1024,frames:512);overlap.observe(sampleTime:1024,frames:512)
    try check(overlap.discontinuities==1 && overlap.overlapFrames==512 && overlap.gapFrames==0,"capture-duplicated-time-window-is-not-counted-as-new-continuous-audio")
    var unknown=AudioFrameIntegrity();unknown.observe(sampleTime:0,frames:512);unknown.observe(sampleTime:nil,frames:128);unknown.observe(sampleTime:4096,frames:128);unknown.observe(sampleTime:4224,frames:64)
    try check(unknown.discontinuities==0 && unknown.checkedBoundaries==1 && unknown.unavailableTimestamps==1 && unknown.renderedFrames==832 && unknown.continuity=="unproven","capture-unavailable-clock-breaks-proof-without-inventing-a-gap-or-success")
    for time in [Double.nan,.infinity,-.infinity,1e100] {
        var invalid=AudioFrameIntegrity();invalid.observe(sampleTime:time,frames:512)
        try check(invalid.unavailableTimestamps==1 && invalid.continuity=="unproven" && invalid.discontinuities==0,"capture-invalid-clock-\(passed.count)-does-not-trap-or-claim-completeness")
    }
    var noFrames=AudioFrameIntegrity();noFrames.observe(sampleTime:Double.nan,frames:0)
    try check(noFrames.buffers==0 && noFrames.continuity=="unobserved","capture-zero-frame-callback-does-not-advance-time-or-prove-audio-ready")
    var fractional=AudioFrameIntegrity();fractional.observe(sampleTime:0,frames:512);fractional.observe(sampleTime:512.25,frames:512)
    try check(fractional.discontinuities==0 && fractional.maxBoundaryErrorFrames==0.25 && fractional.continuity=="continuous_within_one_frame","capture-fractional-clock-tolerance-is-explicit-and-error-remains-visible")
    let encoded=try JSONEncoder().encode(healthy),decoded=try JSONDecoder().decode(AudioFrameIntegrity.self,from:encoded)
    try check(decoded.renderedFrames==healthy.renderedFrames && decoded.continuity==healthy.continuity && !String(decoding:encoded,as:UTF8.self).contains("expectedNext"),"capture-persisted-metrics-contain-counts-only-not-live-clock-state-or-audio")
    let legacy=Data("{\"inputDeviceID\":1,\"inputName\":\"fixture\",\"bluetoothInput\":false,\"sampleRate\":48000,\"channels\":1}".utf8)
    let old=try JSONDecoder().decode(AudioCaptureInfo.self,from:legacy)
    try check(old.frameIntegrity==nil && old.conversionIntegrity==nil,"capture-legacy-history-without-new-integrity-fields-remains-readable-as-unknown")
    return passed
}
