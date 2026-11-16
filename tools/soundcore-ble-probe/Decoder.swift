// SPDX-License-Identifier: Apache-2.0
// Modified from OpenBean c477586; see NOTICE.md. No playback or file writes.
import AVFoundation

final class OpusProbe {
    let input: AVAudioFormat, output: AVAudioFormat, converter: AVAudioConverter
    private(set) var samples = 0, peak: Float = 0, squareSum: Double = 0
    private(set) var packets = 0, firstOutputSamples = 0
    private(set) var tocCounts: [UInt8:Int] = [:]
    init() throws {
        var asbd = AudioStreamBasicDescription(mSampleRate:48000, mFormatID:kAudioFormatOpus,
            mFormatFlags:0,mBytesPerPacket:0,mFramesPerPacket:960,mBytesPerFrame:0,
            mChannelsPerFrame:1,mBitsPerChannel:0,mReserved:0)
        guard let input = AVAudioFormat(streamDescription:&asbd),
              let output = AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,channels:1,interleaved:false),
              let converter = AVAudioConverter(from:input,to:output) else { throw ProbeError.invalid("system_opus_unavailable") }
        // No container pre-skip is present in the raw device slots. Keep decoder
        // priming explicit rather than silently discarding its first samples.
        converter.primeMethod = .none
        self.input = input; self.output = output; self.converter = converter
    }
    func decode(_ bytes: [UInt8]) throws {
        guard bytes.count == 160 else { throw ProbeError.invalid("opus_slice_size") }
        // Supports one 20-ms Opus frame, decoded to mono. TOC bit 2 indicates
        // encoded stereo (reference device 0xBC); report rather than reject it.
        // never silently forced into a successful result. Zero trimming follows the
        // community's fixed-slot hypothesis; hardware validation remains necessary.
        let toc = bytes[0], config = toc >> 3
        let ms: Double = config < 12 ? [10,20,40,60][Int(config%4)] :
            (config < 16 ? [10,20][Int(config%2)] : [2.5,5,10,20][Int(config%4)])
        guard toc & 3 == 0, ms == 20 else { throw ProbeError.invalid("opus_format_not_single_20ms") }
        var packet = bytes
        while packet.count > 1 && packet.last == 0 { packet.removeLast() }
        let buf = AVAudioCompressedBuffer(format:input,packetCapacity:1,maximumPacketSize:packet.count)
        packet.withUnsafeBytes { buf.data.copyMemory(from:$0.baseAddress!,byteCount:packet.count) }
        buf.packetCount = 1; buf.byteLength = UInt32(packet.count)
        buf.packetDescriptions![0] = AudioStreamPacketDescription(mStartOffset:0,mVariableFramesInPacket:960,mDataByteSize:UInt32(packet.count))
        guard let pcm = AVAudioPCMBuffer(pcmFormat:output,frameCapacity:1920) else { throw ProbeError.invalid("pcm_allocation") }
        var supplied = false, err: NSError?
        let status = converter.convert(to:pcm,error:&err) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return buf
        }
        // Apple's decoder can prime by withholding samples from the first packet
        // (840 observed from a 960-sample silence packet). Report this deficit;
        // never pad or call that a complete recording. Later packets must be full.
        guard err == nil, status != .error, pcm.frameLength > 0, pcm.frameLength <= 960,
              (packets == 0 || pcm.frameLength == 960), let samples = pcm.floatChannelData?[0] else {
            throw ProbeError.invalid("opus_decode_or_duration_failed_status_\(status.rawValue)_frames_\(pcm.frameLength)_error_\(err?.code ?? 0)")
        }
        for i in 0..<Int(pcm.frameLength) {
            let value = samples[i]
            guard value.isFinite else { throw ProbeError.invalid("pcm_not_finite") }
            peak = max(peak, abs(value)); squareSum += Double(value)*Double(value)
        }
        if packets == 0 { firstOutputSamples=Int(pcm.frameLength) }
        packets += 1
        self.samples += Int(pcm.frameLength); tocCounts[toc,default:0] += 1
    }
    var rms: Double { samples > 0 ? sqrt(squareSum/Double(samples)) : 0 }
}
