import AVFoundation
import Synchronization

func captureBufferQueueChecks() throws -> [String] {
    var passed:[String]=[]
    func check(_ value:Bool,_ name:String) throws { guard value else { throw ZiError("录音队列检查失败："+name) }; passed.append(name) }
    let format=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,channels:2,interleaved:false)!
    let input=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:64)!
    let ring=try CaptureBufferQueue(format:format,frameCapacity:64,slots:4)
    func fill(_ number:Int,frames:UInt32) {
        input.frameLength=frames
        for channel in 0..<2 { for i in 0..<Int(frames) { input.floatChannelData![channel][i]=Float(number*100+channel*10+i) } }
    }
    fill(1,frames:3); try check(ring.enqueue(input),"capture-queue-accepts-preallocated-stereo-slice")
    fill(2,frames:5); _=ring.enqueue(input); fill(3,frames:7); _=ring.enqueue(input)
    fill(4,frames:9); try check(!ring.enqueue(input),"capture-full-queue-rejects-without-overwriting-earlier-slices")
    var observed:[Float]=[]; var lengths:[UInt32]=[]
    ring.drain { buffer in
        lengths.append(buffer.frameLength)
        for channel in 0..<2 { for i in 0..<Int(buffer.frameLength) { observed.append(buffer.floatChannelData![channel][i]) } }
    }
    let expected=(1...3).flatMap { n in (0..<2).flatMap { c in (0..<(n*2+1)).map { Float(n*100+c*10+$0) } } }
    try check(lengths == [3,5,7] && observed == expected,"capture-buffer-reuse-keeps-exact-samples-channel-order-and-variable-frame-counts")
    var wrapped:[Int]=[]
    for n in 4...30 { fill(n,frames:1); _=ring.enqueue(input); ring.drain { wrapped.append(Int($0.floatChannelData![0][0])/100) } }
    try check(wrapped == Array(4...30),"capture-ring-wraps-without-duplicate-missing-or-stale-slices")
    var emptyCalls=0; ring.drain { _ in emptyCalls += 1 }
    try check(emptyCalls == 0,"capture-final-drain-is-idempotent")
    let tooLarge=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:128)!; tooLarge.frameLength=128
    try check(!ring.enqueue(tooLarge),"capture-oversize-slice-is-explicit-failure-not-truncated-audio")
    let mono=AVAudioPCMBuffer(pcmFormat:AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!,frameCapacity:64)!; mono.frameLength=1
    try check(!ring.enqueue(mono),"capture-unexpected-channel-count-is-rejected")
    let interleaved=AVAudioPCMBuffer(pcmFormat:AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,channels:2,interleaved:true)!,frameCapacity:64)!; interleaved.frameLength=1
    try check(!ring.enqueue(interleaved),"capture-interleaved-data-cannot-be-read-as-two-noninterleaved-channels")
    // Concurrent producer/consumer, buffer reuse and multiple wraparounds.
    let concurrent=try CaptureBufferQueue(format:format,frameCapacity:64,slots:8)
    let done=Atomic<Bool>(false), errors=Atomic<Int>(0), consumed=Atomic<Int>(0)
    let queue=DispatchQueue(label:"zivoice.public-capture-test")
    queue.async {
        var expected=0
        func read(_ buffer:AVAudioPCMBuffer) {
            if buffer.frameLength != 64 || buffer.floatChannelData![0][0] != Float(expected) || buffer.floatChannelData![1][63] != Float(expected+1) { errors.wrappingAdd(1,ordering:.relaxed) }
            expected += 1
        }
        while !done.load(ordering:.acquiring) { concurrent.drain(read) }
        concurrent.drain(read); consumed.store(expected,ordering:.releasing)
    }
    for n in 0..<2000 {
        input.frameLength=64
        for c in 0..<2 { for i in 0..<64 { input.floatChannelData![c][i]=Float(n+c) } }
        while !concurrent.enqueue(input) { Thread.sleep(forTimeInterval:0.0001) }
    }
    done.store(true,ordering:.releasing); queue.sync {}
    try check(errors.load(ordering:.relaxed)==0 && consumed.load(ordering:.acquiring)==2000,"capture-concurrent-publish-release-and-stop-drain-preserve-all-2000-buffers")
    return passed
}
