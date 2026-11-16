import Foundation
import CryptoKit

func selfTest() throws {
    var checks=0
    func check(_ condition: Bool,_ name:String) throws { checks+=1; if !condition { throw ProbeError.invalid("test_"+name) } }
    func rejects(_ name:String,_ block:() throws -> Void) throws {
        var rejected=false
        do { try block() } catch { rejected=true }
        try check(rejected,name)
    }
    func response(_ type:UInt8,_ id:UInt8,_ body:[UInt8],status:UInt8=1)->[UInt8] {
        let n=body.count+10
        var b:[UInt8]=[9,255,0,0,status,type,id,UInt8(n&255),UInt8(n>>8)]+body
        b.append(b.reduce(UInt8(0),{$0 &+ $1})); return b
    }
    func infoBody(recording:Bool=false)->[UInt8] {
        var b:[UInt8]=[0,9,0]+Array("04.92".utf8)+Array(repeating:0,count:16)
        b += le32(1000000)+le32(500000)+[0]+Array("1.2.1".utf8)+[9]
        b += Array(repeating:0,count:6)+Array(repeating:0,count:5)+[recording ? 1:0]+Array("03.06".utf8)
        return b
    }
    let frame=response(1,1,infoBody())
    for cut in 0...frame.count {
        var a=Assembler(); let first=try a.feed(Array(frame.prefix(cut))), second=try a.feed(Array(frame.dropFirst(cut)))
        try check(first.count+second.count==1 && a.buffered==0,"fragment_\(cut)")
    }
    var a=Assembler()
    try check(try a.feed(frame+frame).count==2,"coalesced")
    var bad=frame; bad[10] ^= 1
    try check(try a.feed(bad+frame).count==1 && a.corrupt>0,"checksum_resync")
    var oversized=Assembler()
    try rejects("buffer_bound") { _ = try oversized.feed(Array(repeating:0,count:131071)) }
    let refusal=try Assembler().fed(response(0x1a,7,[0xff]))
    try check(!refusal.accepted,"single_ff_refusal")
    try check(!Packet(status:0,type:1,id:1,payload:[]).accepted,"status_refusal")
    for length in 0..<56 { try rejects("short_info_\(length)") { _=try DeviceInfo(Array(infoBody().prefix(length))) } }
    let idle=try DeviceInfo(infoBody()), active=try DeviceInfo(infoBody(recording:true))
    try check(idle.isRequestedRecorder && !idle.recording && active.recording && idle.wifiFirmware=="03.06","info_offsets")
    var invalid=infoBody(); invalid[50]=255
    try rejects("invalid_record_state") { _=try DeviceInfo(invalid) }
    var other=infoBody(); other.replaceSubrange(3..<8,with:Array("04.82".utf8))
    var gate=SessionGate()
    try rejects("already_running") { try gate.information(active,observe:true) }
    try check(gate.phase == .info,"no_state_change_on_rejection")
    try rejects("wrong_firmware") { try gate.information(DeviceInfo(other),observe:true) }
    try gate.information(idle,observe:true)
    try rejects("started_during_handshake") { _=try gate.newRecording(le32(100)) }
    try gate.keyReady()
    try rejects("started_before_idle_recheck") { _=try gate.newRecording(le32(100)) }
    try gate.information(idle,observe:true)
    try check(gate.phase == .armed,"arm_after_second_idle")
    try rejects("bad_new_id") { _=try gate.newRecording(le32(0)) }
    try check(try gate.newRecording(le32(100))==100,"new_file")
    try gate.headReady()
    try rejects("second_recording_blocked") { _=try gate.newRecording(le32(200)) }
    try check(try gate.newRecording(le32(100))==nil && gate.file==100,"same_event_ignored")
    try rejects("duplicate_head") { try gate.headReady() }
    let request=try Request.live(100).encoded()
    try check(request.count==19 && request[5]==0x1a && request[6]==7 && request[17]==1,"realtime_only")
    try rejects("invalid_handshake") { _=try Request.handshake([4]).encoded() }
    try rejects("invalid_file") { _=try Request.live(UInt32.max).encoded() }
    var head=le32(100)+le32(UInt32.max)+Array(repeating:0,count:79)
    _=try FileHead(head,expected:100)
    try rejects("wrong_file_head") { _=try FileHead(head,expected:101) }
    head[4]=0
    try rejects("offline_head") { _=try FileHead(head,expected:100) }
    head[4]=255; head[86]=1
    try rejects("error_head") { _=try FileHead(head,expected:100) }
    var m=SliceMetrics()
    _=try m.accept(seq:34,flags:0)
    try check(!m.startsAtZero,"missing_prefix_not_complete")
    _=try m.accept(seq:35,flags:1)
    try check(m.marks==1,"mark_flag")
    try check(try !m.accept(seq:35,flags:1) && m.marks==1 && m.duplicates==1,"duplicate_not_double_mark")
    _=try m.accept(seq:37,flags:4)
    try check(m.missing==1 && m.lastFlag,"gap_detected")
    try rejects("out_of_order") { _=try m.accept(seq:36,flags:0) }
    try rejects("unknown_flags") { _=try m.accept(seq:38,flags:128) }
    try rejects("counter_overflow") { _=try m.accept(seq:UInt32.max,flags:0) }
    var cap=SliceMetrics()
    for n in 0..<1000 { _=try cap.accept(seq:UInt32(n),flags:0) }
    try rejects("frame_cap") { _=try cap.accept(seq:1000,flags:0) }
    func hex(_ s:String)->[UInt8] { precondition(s.count%2 == 0); return stride(from:0,to:s.count,by:2).map { i in
        UInt8(s[s.index(s.startIndex,offsetBy:i)..<s.index(s.startIndex,offsetBy:i+2)],radix:16)!
    } }
    // NIST SP800-38A F.5.5 AES-256 CTR known answer, not a round-trip-only test.
    let key=hex("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")
    let iv=hex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
    let plain=hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
    let cipher=hex("601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5")
    try check(try aesCTR(key:key,iv:iv,bytes:plain)==cipher,"nist_ctr")
    try rejects("bad_aes_key") { _=try aesCTR(key:[],iv:iv,bytes:plain) }
    try rejects("bad_aes_iv") { _=try aesCTR(key:key,iv:[],bytes:plain) }
    let session=SessionCrypto(), peer=P256.KeyAgreement.PrivateKey()
    let publicKey=try P256.KeyAgreement.PublicKey(x963Representation:session.publicKey)
    let shared=try peer.sharedSecretFromKeyAgreement(with:publicKey).withUnsafeBytes { Array($0) }
    let payload=Array(peer.publicKey.x963Representation)+shared
    try session.complete(payload)
    var altered=payload; altered[96] ^= 1
    try rejects("peer_shared_mismatch") { try session.complete(altered) }
    let derived=HKDF<SHA256>.deriveKey(inputKeyMaterial:SymmetricKey(data:shared),salt:[UInt8](arrayLiteral:1,2,3),info:[UInt8](arrayLiteral:1,2,3),outputByteCount:32).withUnsafeBytes { Array($0) }
    let wrapped=try aesCTR(key:derived,iv:iv,bytes:Array("soundcored3200".utf8)+key)
    let fileHead=try FileHead(le32(100)+le32(UInt32.max)+iv+wrapped+iv+[0],expected:100)
    let fileCrypto=try session.decryptor(fileHead)
    let bytes=Array(repeating:UInt8(5),count:160), seq:UInt32=30
    let expectedIV=Array(iv.prefix(12))+[0,0,1,44]
    try check(try fileCrypto.decode(aesCTR(key:key,iv:expectedIV,bytes:bytes),sequence:seq)==bytes,"slice_ctr_offset")
    try rejects("key_magic") {
        let wrong=try FileHead(le32(100)+le32(UInt32.max)+iv+Array(repeating:0,count:46)+iv+[0],expected:100)
        _=try session.decryptor(wrong)
    }
    let decoder=try OpusProbe()
    // Known Opus 20ms silence packet, zero padded to the device slot width.
    try decoder.decode([0xf8,0xff,0xfe]+Array(repeating:0,count:157))
    let firstSamples=decoder.samples
    try check((1...960).contains(firstSamples) && decoder.rms.isFinite,"system_opus_first_counted")
    try decoder.decode([0xf8,0xff,0xfe]+Array(repeating:0,count:157))
    try check(decoder.samples==firstSamples+960 && decoder.firstOutputSamples==firstSamples,"system_opus_next_full_frame")
    try decoder.decode([0xfc,0xff,0xfe]+Array(repeating:0,count:157))
    try check(decoder.tocCounts[0xfc]==1,"stereo_toc_mono_output")
    try rejects("multiple_frames_rejected") { try decoder.decode([0xfb]+Array(repeating:0,count:159)) }
    try rejects("short_packet") { try decoder.decode([0xf8]) }
    try rejects("explicit_target") { _=try Options(["observe"]) }
    try rejects("unknown_option") { _=try Options(["scan","--delete"]) }
    try check(try Options(["scan"]).device == nil,"scan_no_target")
    var recoveryGate=SessionGate()
    try rejects("old_file_recovery_blocked") { _=try recoveryGate.beginRecovery(stopped:true,done:true,finalSequence:10,lastFlag:true) }
    try recoveryGate.information(idle,observe:true); try recoveryGate.keyReady(); try recoveryGate.information(idle,observe:true)
    _=try recoveryGate.newRecording(le32(555)); try recoveryGate.headReady(); recoveryGate.stopped()
    try rejects("recovery_without_stop") { _=try recoveryGate.beginRecovery(stopped:false,done:true,finalSequence:2,lastFlag:true) }
    try rejects("recovery_without_end") { _=try recoveryGate.beginRecovery(stopped:true,done:false,finalSequence:2,lastFlag:true) }
    try rejects("recovery_without_last") { _=try recoveryGate.beginRecovery(stopped:true,done:true,finalSequence:2,lastFlag:false) }
    try rejects("recovery_overlong") { _=try recoveryGate.beginRecovery(stopped:true,done:true,finalSequence:1000,lastFlag:true) }
    let count=try recoveryGate.beginRecovery(stopped:true,done:true,finalSequence:2,lastFlag:true)
    try check(count==3 && recoveryGate.phase == .recoveryHead,"recovery_exact_scope")
    try rejects("second_recovery_blocked") { _=try recoveryGate.beginRecovery(stopped:true,done:true,finalSequence:2,lastFlag:true) }
    _=try FileHead(le32(555)+le32(3*166)+Array(repeating:0,count:79),expected:555,finishedFrames:3)
    try rejects("finished_still_live") { _=try FileHead(le32(555)+le32(UInt32.max)+Array(repeating:0,count:79),expected:555,finishedFrames:3) }
    try rejects("finished_size_disagrees") { _=try FileHead(le32(555)+le32(4*166)+Array(repeating:0,count:79),expected:555,finishedFrames:3) }
    try rejects("finished_wrong_id") { _=try FileHead(le32(556)+le32(3*166)+Array(repeating:0,count:79),expected:555,finishedFrames:3) }
    let recoveryRequest=try Request.finished(555).encoded()
    try check(recoveryRequest[17]==0 && u32(recoveryRequest,9)==0 && u32(recoveryRequest,13)==555,"replay_zero_offset_same_id")
    try recoveryGate.recoveryHeadReady()
    var replay=SliceMetrics(); _=try replay.accept(seq:0,flags:2); _=try replay.accept(seq:1,flags:0)
    try rejects("premature_recovery_end") { try recoveryGate.recoveryDone(replay,expected:3) }
    _=try replay.accept(seq:2,flags:4); try recoveryGate.recoveryDone(replay,expected:3)
    try check(recoveryGate.phase == .recovered,"complete_recovery")
    func testSlice(_ flags:UInt8,_ byte:UInt8)->PlainSlice { PlainSlice(flags:flags,opus:Array(repeating:byte,count:160)) }
    let completeSlices:[UInt32:PlainSlice]=[0:testSlice(2,10),1:testSlice(0,11),2:testSlice(1,12),3:testSlice(4,13)]
    let prefix=completeSlices.filter {$0.key<=2}, tail=completeSlices.filter {$0.key>=2}
    try check(try mergePrefix(prefix,live:tail,expected:4)==(0..<4).map {completeSlices[UInt32($0)]!},"prefix_preserves_order_and_bytes")
    try check(try mergePrefix([0:completeSlices[0]!],live:completeSlices,expected:4).count==4,"zero_missing_prefix")
    try check(try mergePrefix(completeSlices,live:[3:completeSlices[3]!],expected:4).count==4,"single_live_frame")
    try check(try mergePrefix([0:testSlice(6,1)],live:[0:testSlice(6,1)],expected:1).count==1,"single_complete_frame")
    try rejects("no_live_tail") { _=try mergePrefix(prefix,live:[:],expected:4) }
    try rejects("missing_overlap") { _=try mergePrefix(prefix.filter {$0.key<2},live:tail,expected:4) }
    try rejects("prefix_hole") { _=try mergePrefix(prefix.filter {$0.key != 1},live:tail,expected:4) }
    try rejects("tail_hole") { _=try mergePrefix([0:completeSlices[0]!],live:completeSlices.filter {$0.key != 1},expected:4) }
    var wrong=prefix; wrong[2]=testSlice(1,99)
    try rejects("overlap_bytes_mismatch") { _=try mergePrefix(wrong,live:tail,expected:4) }
    wrong=prefix; wrong[2]=testSlice(0,12)
    try rejects("overlap_flags_mismatch") { _=try mergePrefix(wrong,live:tail,expected:4) }
    wrong=prefix; wrong[0]=testSlice(0,10)
    try rejects("prefix_no_first_flag") { _=try mergePrefix(wrong,live:tail,expected:4) }
    wrong=prefix; wrong[1]=testSlice(4,11)
    try rejects("prefix_premature_last") { _=try mergePrefix(wrong,live:tail,expected:4) }
    var wrongTail=tail; wrongTail[3]=testSlice(0,13)
    try rejects("tail_no_last_flag") { _=try mergePrefix(prefix,live:wrongTail,expected:4) }
    wrong=prefix; wrong[1]=PlainSlice(flags:0,opus:[11])
    try rejects("prefix_bad_slot_width") { _=try mergePrefix(wrong,live:tail,expected:4) }
    try rejects("wrong_merged_size") { _=try mergePrefix(prefix,live:tail,expected:5) }
    try rejects("merged_over_limit") { _=try mergePrefix(prefix,live:tail,expected:1001) }
    try rejects("prefix_needs_explicit_device") { _=try Options(["prefix"]) }
    let native=try NativeOpus()
    for _ in 0..<50 { try native.decode([0xfc,0xff,0xfe]+Array(repeating:0,count:157)) }
    try check(native.pcm.count==16000 && native.firstOutputSamples==320,"native_no_first_sample_deficit")
    try check(native.pcm.allSatisfy({$0.isFinite}),"native_finite")
    try rejects("native_bad_slot") { try native.decode([0xf8]) }
    try rejects("native_multi_frame") { try native.decode([0xff]+Array(repeating:0,count:159)) }
    let oldFD=ProcessInfo.processInfo.environment["PROBE_PCM_FD"]
    setenv("PROBE_PCM_FD","1",1)
    try rejects("pcm_stdout_forbidden") { try native.sendToOwnedPipe() }
    let nullFD=open("/dev/null",O_WRONLY)
    setenv("PROBE_PCM_FD",String(nullFD),1)
    try rejects("pcm_regular_destination_forbidden") { try native.sendToOwnedPipe() }
    close(nullFD)
    if let oldFD { setenv("PROBE_PCM_FD",oldFD,1) } else { unsetenv("PROBE_PCM_FD") }
    emit("self_test_passed",["checks":checks,"hardware_used":false,"audio_saved":false])
}
extension Assembler {
    func fed(_ bytes:[UInt8]) throws -> Packet { var a=self; return try a.feed(bytes)[0] }
}
