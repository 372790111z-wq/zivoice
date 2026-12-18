import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Synchronization

struct AudioDevice: Codable {
    var id: UInt32; var name: String; var input: Bool; var output: Bool; var builtIn: Bool; var bluetooth: Bool; var isDefaultInput: Bool; var isDefaultOutput: Bool
}
enum Hardware {
    static func uint(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
    static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain); var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment); defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, memory) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }
    static func devices() -> [AudioDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        let defaultInput = uint(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice), defaultOutput = uint(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        return ids.compactMap { id in
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0); var name: Unmanaged<CFString>?; var bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &bytes, &name) == noErr, let value = name?.takeRetainedValue() else { return nil }
            let transport = uint(id, kAudioDevicePropertyTransportType) ?? 0
            return AudioDevice(id: id, name: value as String, input: channelCount(id, scope: kAudioDevicePropertyScopeInput) > 0, output: channelCount(id, scope: kAudioDevicePropertyScopeOutput) > 0, builtIn: transport == kAudioDeviceTransportTypeBuiltIn, bluetooth: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport), isDefaultInput: id == defaultInput, isDefaultOutput: id == defaultOutput)
        }
    }
    static func musicSafeInput(_ id:UInt32) -> Bool {
        guard let transport=uint(id,kAudioDevicePropertyTransportType),
              uint(id,kAudioDevicePropertyDeviceIsAlive)==1 else { return false }
        if transport==kAudioDeviceTransportTypeBuiltIn { return true }
        // Do not activate a Bluetooth hands-free profile, shared USB interface,
        // remote or unknown input. Missing channel information is not proof of safety.
        guard transport==kAudioDeviceTransportTypeUSB else { return false }
        var property=AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreams,mScope:kAudioDevicePropertyScopeOutput,mElement:0)
        var bytes:UInt32=0
        return AudioObjectGetPropertyDataSize(id,&property,0,nil,&bytes)==noErr && bytes==0
    }
    static func muted(_ device: UInt32) -> Bool? { uint(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput).map { $0 != 0 } }
    static func setMute(_ device: UInt32, _ value: Bool) -> Bool {
        guard !ZiVoicePaths.protectsMusic else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: 0); var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { return false }
        var data: UInt32 = value ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &data) == noErr
    }
    static func outputState() -> AudioOutputState? {
        guard let device = devices().first(where: { $0.isDefaultOutput }) else { return nil }
        var rateAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate: Double = 0, rateSize = UInt32(MemoryLayout<Double>.size)
        let hasRate = AudioObjectGetPropertyData(device.id, &rateAddress, 0, nil, &rateSize, &rate) == noErr
        var volumeAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var volume: Float = 0, volumeSize = UInt32(MemoryLayout<Float>.size)
        let hasVolume = AudioObjectGetPropertyData(device.id, &volumeAddress, 0, nil, &volumeSize, &volume) == noErr
        return AudioOutputState(deviceID: device.id, name: device.name, sampleRate: hasRate ? rate : nil, volume: hasVolume ? volume : nil, muted: muted(device.id))
    }
}

final class Recorder {
    var capture: InputOnlyCapture?
    var file: AVAudioFile?
    var sourceURL: URL?
    var startedAt: Date?
    var onLevel: ((Double) -> Void)?
    var onFailure: ((String) -> Void)?
    var onSpeechBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onReady: (() -> Void)?
    private var readySent = false
    private var healthTimer: DispatchSourceTimer?
    private var startupWatchdog: DispatchWorkItem?
    var outputMute = OutputMuteLease()
    private let writeLock = NSLock()
    private var writeFailed = false
    private let hasWrittenFrames = Atomic<Bool>(false)
    var frames: AVAudioFramePosition = 0
    var sampleRate: Double = 0
    var diagnostics: AudioCaptureInfo?
    func start(preferences: Preferences, directory: URL, id: String) throws {
        guard capture == nil else { throw ZiError("已有录音任务正在运行。") }
        diagnostics=nil; sourceURL=nil; frames=0; startedAt=nil; sampleRate=0
        let available = Hardware.devices().filter { $0.input && (!ZiVoicePaths.protectsMusic || Hardware.musicSafeInput($0.id)) }
        var selected: AudioDevice?
        if preferences.microphone != "auto" {
            selected = available.first { String($0.id) == preferences.microphone }
            guard selected != nil else { throw ZiError("选择的麦克风不可用，请重新选择设备。") }
        } else { selected = preferences.preferBuiltIn ? available.first { $0.builtIn } ?? available.first { $0.isDefaultInput } : available.first { $0.isDefaultInput } }
        if ZiVoicePaths.protectsMusic && selected == nil && preferences.microphone == "auto" {
            selected=available.first(where: { $0.builtIn }) ?? available.first
        }
        guard let device = selected else { throw ZiError("没有可用的麦克风。") }
        // Configure the selected device before initializing hardware. Creating an
        // AVAudioEngine inputNode first can activate the system-default BT mic.
        let outputBefore = Hardware.outputState()
        let capture = try InputOnlyCapture(deviceID: device.id)
        guard let format = capture.format, format.sampleRate > 0, format.channelCount > 0 else { throw ZiError("麦克风音频格式无效。") }
        let url = directory.appendingPathComponent(id + ".caf")
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        self.file = file; self.sourceURL = url; self.frames = 0; self.sampleRate = format.sampleRate; writeFailed = false; readySent = false
        hasWrittenFrames.store(false,ordering:.releasing)
        var waveformMeter = WaveformMeter()
        let waveformRelay = WaveformLevelRelay()
        capture.onBuffer = { [weak self, weak capture] buffer in
            guard let self, let capture, self.capture === capture else { return }
            self.writeLock.lock(); defer { self.writeLock.unlock() }
            guard let file = self.file, !self.writeFailed else { return }
            do { try file.write(from: buffer); self.frames += AVAudioFramePosition(buffer.frameLength); if buffer.frameLength > 0 { self.hasWrittenFrames.store(true,ordering:.releasing) } }
            catch { self.writeFailed = true; DispatchQueue.main.async { [weak self, weak capture] in guard let self, let capture, self.capture === capture else { return }; self.onFailure?("音频写入失败，请检查磁盘空间。") }; return }
            self.onSpeechBuffer?(buffer)
            if !self.readySent, buffer.frameLength > 0 {
                self.readySent = true
                DispatchQueue.main.async { [weak self, weak capture] in guard let self, let capture, self.capture === capture else { return }; self.startupWatchdog?.cancel(); self.startupWatchdog = nil; self.onReady?() }
            }
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            guard let level = waveformMeter.consume(samples, count: Int(buffer.frameLength), now: ProcessInfo.processInfo.systemUptime) else { return }
            waveformRelay.submit(level) { [weak self, weak capture] value in guard let self, let capture, self.capture === capture else { return }; self.onLevel?(value) }
        }
        capture.onFailure = { [weak self, weak capture] status in DispatchQueue.main.async {
            guard let self, let capture, self.capture === capture else { return }
            self.onFailure?(status == InputOnlyCapture.bufferOverflow ? "录音缓冲已满，录音未完整保存；可重试已保存部分。" : "麦克风采集失败（CoreAudio \(status)）；可重试已保存部分。")
        } }
        self.capture = capture
        do { try capture.start(); startedAt = Date() }
        catch { capture.close(); self.capture = nil; self.file = nil; throw error }
        diagnostics = AudioCaptureInfo(inputDeviceID: device.id, inputName: device.name, bluetoothInput: device.bluetooth, sampleRate: format.sampleRate, channels: format.channelCount, outputBefore: outputBefore, outputDuring: Hardware.outputState(), outputAfter: nil)
        let watchdog = DispatchWorkItem { [weak self, weak capture] in
            guard let self, let capture, self.capture === capture else { return }
            let stalled = !self.hasWrittenFrames.load(ordering:.acquiring)
            if stalled { self.onFailure?("麦克风未返回音频帧，请检查设备后重试。") }
        }
        startupWatchdog = watchdog; DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: watchdog)
        if ZiVoicePaths.protectsMusic {
            let timer=DispatchSource.makeTimerSource(queue:.main)
            timer.schedule(deadline:.now() + .milliseconds(250),repeating:.milliseconds(250))
            timer.setEventHandler { [weak self, weak capture] in
                guard let self, let capture, self.capture === capture, !capture.inputHealthy else { return }
                self.diagnostics?.incompleteReason="input_lost"
                self.onFailure?("麦克风中途断开或停顿，未交付。重试只可恢复已保存部分。")
            }
            healthTimer=timer; timer.resume()
        }
        outputMute = OutputMuteLease()
        if !ZiVoicePaths.protectsMusic, preferences.muteWhileRecording { outputMute.begin(deviceID: Hardware.devices().first(where: { $0.isDefaultOutput })?.id) }
        diagnostics?.temporaryMute = outputMute.result
    }
    func stop(onInputEnded: () -> Void = {}) throws -> (URL, Double) {
        guard let capture, let source = sourceURL else { throw ZiError("没有正在进行的录音。") }
        healthTimer?.cancel(); healthTimer=nil
        let lostInput = !capture.inputHealthy
        capture.close(); self.capture = nil; onSpeechBuffer = nil; startupWatchdog?.cancel(); startupWatchdog = nil
        diagnostics?.frameIntegrity = capture.frameIntegrity
        writeLock.lock(); self.file = nil; let failed = writeFailed; writeLock.unlock()
        diagnostics?.incompleteReason = lostInput ? "input_lost" : failed ? "file_write_failed" : capture.captureError != noErr ? "capture_failed" : capture.frameIntegrity.discontinuities > 0 ? "timeline_gap" : nil
        onInputEnded()
        restoreMute(); diagnostics?.outputAfter = Hardware.outputState(); onLevel?(0)
        guard !lostInput else { throw ZiError("麦克风中断，录音可能不全。重试只可恢复已保存部分。") }
        guard !failed else { throw ZiError("录音未完整写入。") }
        guard capture.captureError == noErr else { throw ZiError("麦克风采集已中断，可重试已保存部分。") }
        guard capture.frameIntegrity.discontinuities == 0 else { throw ZiError("录音时间线出现中断，本次未交付；请重试。") }
        let duration = sampleRate > 0 ? Double(frames) / sampleRate : 0
        guard duration >= 0.25 else { throw ZiError("录音过短，没有足够音频可供识别。") }
        let output = source.deletingPathExtension().appendingPathExtension("wav")
        diagnostics?.conversionIntegrity = try Self.convert(source: source, output: output, expectedSourceFrames: frames)
        return (output, duration)
    }
    func cancel() {
        healthTimer?.cancel(); healthTimer=nil
        if let capture {
            capture.close(); diagnostics?.frameIntegrity = capture.frameIntegrity
            let latched = diagnostics?.incompleteReason
            diagnostics?.incompleteReason = latched ?? (writeFailed ? "file_write_failed" : capture.captureError != noErr ? "capture_failed" : capture.frameIntegrity.discontinuities > 0 ? "timeline_gap" : nil)
        }
        capture = nil; onSpeechBuffer = nil; startupWatchdog?.cancel(); startupWatchdog = nil
        writeLock.lock(); file = nil; writeLock.unlock(); restoreMute(); diagnostics?.outputAfter = Hardware.outputState(); onLevel?(0)
    }
    func restoreMute() { outputMute.end(); diagnostics?.temporaryMute = outputMute.result }
    @discardableResult static func convert(source: URL, output: URL, expectedSourceFrames: AVAudioFramePosition? = nil) throws -> AudioConversionIntegrity {
        let input = try AVAudioFile(forReading: source)
        if let expectedSourceFrames, input.length != expectedSourceFrames { throw ZiError("录音文件帧数与采集记录不一致，本次未交付。") }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false), let converter = AVAudioConverter(from: input.processingFormat, to: format) else { throw ZiError("无法转换音频格式。") }
        let writer = try AVAudioFile(forWriting: output, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192), let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw ZiError("音频缓冲区不可用。") }
        var finished = false, outputFrames: AVAudioFramePosition = 0
        while !finished {
            var error: NSError?
            var readFailure: Error?
            let status = converter.convert(to: outputBuffer, error: &error) { _, flag in
                if input.framePosition >= input.length { flag.pointee = .endOfStream; return nil }
                do { try input.read(into: sourceBuffer) } catch { readFailure = error; flag.pointee = .endOfStream; return nil }
                if sourceBuffer.frameLength == 0 { flag.pointee = .endOfStream; return nil }
                flag.pointee = .haveData; return sourceBuffer
            }
            if let readFailure { throw readFailure }
            if let error { throw error }
            if outputBuffer.frameLength > 0 { try writer.write(from: outputBuffer); outputFrames += AVAudioFramePosition(outputBuffer.frameLength) }
            switch status { case .endOfStream: finished = true; case .error: throw ZiError("音频转换失败。"); case .inputRanDry: break; default: break }
        }
        let expected = Double(input.length)*16000/input.processingFormat.sampleRate
        guard expected.isFinite, abs(Double(outputFrames)-expected) <= 1 else { throw ZiError("录音转换后的帧数不完整，本次未交付。") }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        return AudioConversionIntegrity(sourceFrames:input.length,outputFrames:outputFrames,expectedOutputFrames:expected)
    }
}
