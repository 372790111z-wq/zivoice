import Foundation
import CryptoKit
import Darwin

// Uses an existing, pinned local libopus; no installation and no AVAudioConverter
// container pre-skip. Raw packet decoder must return every 20-ms frame (320 @16k).
final class NativeOpus {
    typealias Create = @convention(c) (Int32, Int32, UnsafeMutablePointer<Int32>?) -> OpaquePointer?
    typealias Decode = @convention(c) (OpaquePointer?, UnsafePointer<UInt8>?, Int32, UnsafeMutablePointer<Float>?, Int32, Int32) -> Int32
    typealias Destroy = @convention(c) (OpaquePointer?) -> Void
    let library: UnsafeMutableRawPointer, state: OpaquePointer, decodeFunction: Decode, destroy: Destroy
    private(set) var pcm: [Float] = []
    private(set) var firstOutputSamples = 0
    init() throws {
        let path = "/opt/homebrew/Cellar/opus/1.6.1/lib/libopus.0.dylib"
        let bytes = try Data(contentsOf:URL(fileURLWithPath:path),options:.mappedIfSafe)
        let hash = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        guard hash == "98dcd3cc62c6cf913b789051536ab246c56cc163c74bd8b4968ac467ec74b68b",
              let lib=dlopen(path,RTLD_LOCAL|RTLD_NOW) else { throw ProbeError.invalid("existing_opus_integrity_or_load") }
        guard let create=dlsym(lib,"opus_decoder_create"), let decode=dlsym(lib,"opus_decode_float"),
              let destroy=dlsym(lib,"opus_decoder_destroy") else { dlclose(lib); throw ProbeError.invalid("opus_symbols") }
        var error:Int32=0
        guard let state=unsafeBitCast(create,to:Create.self)(16000,1,&error),error==0 else {
            dlclose(lib); throw ProbeError.invalid("opus_create")
        }
        self.library=lib; self.state=state; decodeFunction=unsafeBitCast(decode,to:Decode.self)
        self.destroy=unsafeBitCast(destroy,to:Destroy.self)
    }
    deinit { destroy(state); dlclose(library) }
    func decode(_ slot: [UInt8]) throws {
        guard slot.count==160, pcm.count<320000 else { throw ProbeError.invalid("opus_slot_limit") }
        var packet=slot
        while packet.count>1 && packet.last==0 { packet.removeLast() }
        // Keep the same verified device framing assumption. Never PLC/fill gaps.
        guard packet[0]&3==0 else { throw ProbeError.invalid("opus_multiple_frames") }
        var out=[Float](repeating:0,count:320)
        let n=decodeFunction(state,packet,Int32(packet.count),&out,320,0)
        guard n==320, out.allSatisfy({$0.isFinite}) else { throw ProbeError.invalid("opus_exact_frame_failed") }
        if pcm.isEmpty { firstOutputSamples=Int(n) }; pcm += out
    }
    func sendToOwnedPipe() throws {
        guard let raw=ProcessInfo.processInfo.environment["PROBE_PCM_FD"] else { return }
        guard !pcm.isEmpty, let fd=Int32(raw),fd>2 else { throw ProbeError.invalid("invalid_pcm_pipe_descriptor") }
        var st=stat()
        guard fstat(fd,&st)==0, st.st_mode & S_IFMT == S_IFIFO else { throw ProbeError.invalid("pcm_destination_not_pipe") }
        _ = fcntl(fd,F_SETNOSIGPIPE,1)
        var n=UInt32(pcm.count).bigEndian
        var data=withUnsafeBytes(of:&n) { Data($0) }
        data.append(pcm.withUnsafeBytes { Data($0) })
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        try handle.write(contentsOf:data); try handle.close()
    }
}
