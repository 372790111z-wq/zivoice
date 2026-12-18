import AVFoundation
import AudioToolbox
import Synchronization

// AUHAL input bus 1 only. No output graph, voice processing, global route,
// sample-rate or gain writes. See Apple TN2091.
final class InputOnlyCapture {
    private(set) var unit: AudioUnit?
    private(set) var format: AVAudioFormat!
    private var buffer: AVAudioPCMBuffer?
    private var running = false
    private var failed = false
    private var pending: CaptureBufferQueue?
    private let consumer = DispatchQueue(label: "com.zivoice.capture-writer", qos: .userInitiated)
    private let consumerKey = DispatchSpecificKey<Bool>()
    private var timer: DispatchSourceTimer?
    private let failureStatus = Atomic<Int32>(0)
    private var failureReported = false // consumer queue only
    static let bufferOverflow: OSStatus = -77901
    var captureError: OSStatus { failureStatus.load(ordering: .acquiring) }
    private(set) var frameIntegrity = AudioFrameIntegrity()
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onFailure: ((OSStatus) -> Void)?

    private let lastFrameNS = Atomic<UInt64>(0)
    static func healthyInput(bound: Bool, available: Bool, last: UInt64, now: UInt64) -> Bool {
        // First frame has its own startup deadline. Silence still yields frames.
        bound && available && (last == 0 || now <= last || now - last < 750_000_000)
    }
    var inputHealthy: Bool {
        guard ZiVoicePaths.protectsMusic else { return true }
        return Self.healthyInput(bound:boundDeviceID==requestedInput, available:Hardware.musicSafeInput(requestedInput),
                                 last:lastFrameNS.load(ordering:.acquiring), now:DispatchTime.now().uptimeNanoseconds)
    }
    private let requestedInput: UInt32
    private func confirmInputOnly(_ instance:AudioUnit) throws {
        guard ZiVoicePaths.protectsMusic else { return }
        var output:UInt32=1, size:UInt32=4
        guard boundDeviceID==requestedInput, Hardware.musicSafeInput(requestedInput),
              ioEnabled(input:true),
              AudioUnitGetProperty(instance,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Output,0,&output,&size)==noErr,
              size==4,output==0 else { throw ZiError("无法确认纯输入采集，已停止本次录音。") }
    }
    init(deviceID: UInt32) throws {
        requestedInput=deviceID
        consumer.setSpecific(key:consumerKey,value:true)
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw ZiError("系统不支持纯输入采集。") }
        var instance: AudioUnit?
        try Self.check(AudioComponentInstanceNew(component, &instance), "创建采集单元")
        guard let instance else { throw ZiError("无法创建采集单元。") }
        unit = instance
        do {
            var enabled: UInt32 = 1, disabled: UInt32 = 0, selected = deviceID
            try Self.check(AudioUnitSetProperty(instance, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enabled, 4), "启用输入")
            try Self.check(AudioUnitSetProperty(instance, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disabled, 4), "关闭输出")
            try Self.check(AudioUnitSetProperty(instance, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &selected, 4), "绑定麦克风")
            var hardware = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check(AudioUnitGetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size), "读取输入格式")
            guard hardware.mSampleRate > 0, hardware.mChannelsPerFrame > 0,
                  let client = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hardware.mSampleRate, channels: hardware.mChannelsPerFrame, interleaved: false) else { throw ZiError("麦克风音频格式无效。") }
            format = client
            var stream = client.streamDescription.pointee
            try Self.check(AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &stream, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "设置客户端输入格式")
            // Reserve before starting. Never allocate a new buffer per callback.
            var capacity: UInt32 = 0; size = 4
            try Self.check(AudioUnitGetProperty(instance, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &capacity, &size), "读取输入缓冲容量")
            guard capacity > 0, let allocated = AVAudioPCMBuffer(pcmFormat: client, frameCapacity: capacity) else { throw ZiError("无法分配输入缓冲。") }
            buffer = allocated
            pending = try CaptureBufferQueue(format: client, frameCapacity: capacity)
            var callback = AURenderCallbackStruct(inputProc: { reference, flags, time, _, frames, _ in
                let capture = Unmanaged<InputOnlyCapture>.fromOpaque(reference).takeUnretainedValue()
                return capture.receive(flags: flags, time: time, frames: frames)
            }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try Self.check(AudioUnitSetProperty(instance, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "安装输入回调")
        } catch { AudioComponentInstanceDispose(instance); unit = nil; throw error }
    }
    deinit { close() }
    func start() throws {
        guard let unit, !running else { throw ZiError("采集单元状态无效。") }
        try confirmInputOnly(unit)
        try Self.check(AudioUnitInitialize(unit), "初始化麦克风")
        do { try confirmInputOnly(unit) } catch { AudioUnitUninitialize(unit); throw error }
        let timer = DispatchSource.makeTimerSource(queue: consumer)
        timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.drain() }
        self.timer = timer; timer.resume()
        do { try Self.check(AudioOutputUnitStart(unit), "开始采集"); running = true }
        catch { AudioUnitUninitialize(unit); timer.cancel(); self.timer = nil; consumer.sync {}; throw error }
    }
    func stop() {
        guard let unit, running else { return }
        AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); running = false
    }
    // Recording objects are single-use. Dispose at input end, before the
    // caller converts the file or waits for ASR; a local strong reference must
    // not keep a Bluetooth input unit alive through those later stages.
    func close() {
        stop()
        if let unit { AudioComponentInstanceDispose(unit); self.unit = nil }
        // Hardware is quiescent before the final drain. Finish every queued file
        // write / Apple Speech append before the caller closes or converts CAF.
        timer?.cancel(); timer = nil
        if DispatchQueue.getSpecific(key:consumerKey) == true { drain() }
        else { consumer.sync { drain() } }
    }
    func ioEnabled(input: Bool) -> Bool {
        guard let unit else { return false }
        var value: UInt32 = 0, size: UInt32 = 4
        return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_EnableIO, input ? kAudioUnitScope_Input : kAudioUnitScope_Output, input ? 1 : 0, &value, &size) == noErr && value != 0
    }
    var boundDeviceID: UInt32? {
        guard let unit else { return nil }
        var value: UInt32 = 0, size: UInt32 = 4
        return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &value, &size) == noErr ? value : nil
    }
    private func receive(flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, time: UnsafePointer<AudioTimeStamp>, frames: UInt32) -> OSStatus {
        guard !failed, let unit, let buffer else { return noErr }
        guard frames <= buffer.frameCapacity else { return fail(kAudioUnitErr_TooManyFramesToProcess) }
        buffer.frameLength = frames
        let status = AudioUnitRender(unit, flags, time, 1, frames, buffer.mutableAudioBufferList)
        guard status == noErr else { return fail(status) }
        if frames > 0 { lastFrameNS.store(DispatchTime.now().uptimeNanoseconds,ordering:.releasing) }
        frameIntegrity.observe(sampleTime: time.pointee.mFlags.contains(.sampleTimeValid) ? time.pointee.mSampleTime : nil, frames: frames)
        guard pending?.enqueue(buffer) == true else { return fail(Self.bufferOverflow) }
        return noErr
    }
    private func drain() {
        pending?.drain { onBuffer?($0) }
        let status = captureError
        if status != noErr, !failureReported { failureReported = true; onFailure?(status) }
    }
    private func fail(_ status: OSStatus) -> OSStatus {
        if !failed { failed = true; failureStatus.store(status, ordering: .releasing) }
        return status
    }
    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw ZiError("\(operation)失败（CoreAudio \(status)）。") }
    }
}
