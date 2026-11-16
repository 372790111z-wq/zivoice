import Foundation
import CoreBluetooth
import Darwin
import CryptoKit

let serviceID = CBUUID(string:"020CF5DA-0000-1000-8000-00805F9B34FB")
let writeID = CBUUID(string:"00007777-0000-1000-8000-00805F9B34FB")
let notifyID = CBUUID(string:"00008888-0000-1000-8000-00805F9B34FB")

func emit(_ event: String, _ fields: [String:Any] = [:]) {
    var record = fields; record["event"] = event
    record["monotonic_s"] = ProcessInfo.processInfo.systemUptime
    if let bytes = try? JSONSerialization.data(withJSONObject:record,options:[.sortedKeys]),
       let s = String(data:bytes,encoding:.utf8) { print(s); fflush(stdout) }
}

struct Options {
    enum Mode: String { case scan, inspect, observe, recover, prefix }
    let mode: Mode, device: UUID?
    var usesRecovery: Bool { mode == .recover || mode == .prefix }
    init(_ arguments: [String]) throws {
        guard let first = arguments.first, let mode = Mode(rawValue:first) else { throw ProbeError.invalid("usage") }
        self.mode = mode
        if mode == .scan {
            guard arguments.count == 1 else { throw ProbeError.invalid("scan_has_no_options") }
            device = nil
        } else {
            guard arguments.count == 3, arguments[1] == "--device", let id = UUID(uuidString:arguments[2]) else {
                throw ProbeError.invalid("explicit_device_required")
            }
            device = id
        }
    }
}

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let options: Options
    var central: CBCentralManager!
    var peripheral: CBPeripheral?
    var writer: CBCharacteristic?, notifier: CBCharacteristic?
    var timer: DispatchSourceTimer?, signals: [DispatchSourceSignal] = []
    var assembler = Assembler(), gate = SessionGate(), slices = SliceMetrics()
    let crypto = SessionCrypto()
    var fileCrypto: FileCrypto?, decoder: OpusProbe?
    var found = Set<UUID>(), complete = false, infoCount = 0
    var totalDeadline: Double = 0, stageDeadline: Double = 0
    var audioDeadline: Double?, drainDeadline: Double?, firstFrameTime: Double?, streamRequested: Double?
    var newRecordingTime: Double?, lastProgress: Double = 0, packets = 0
    var stopped = false, paused = false, done = false
    var replayMetrics=SliceMetrics(), replayDecoder: NativeOpus?
    var liveHashes: [UInt32:Data] = [:]
    var expectedReplayFrames=0, replayStart: Double?, recoveryFinished: Double?, stopTime: Double?
    var replayDeadline: Double?
    var liveSlices:[UInt32:PlainSlice]=[:], prefixSlices:[UInt32:PlainSlice]=[:]
    var receivedReplayFrames=0
    var now: Double { ProcessInfo.processInfo.systemUptime }

    init(_ options: Options) { self.options = options; super.init() }
    func start() {
        emit("policy",["mode":options.mode.rawValue,"audio_saved":false,"keys_logged":false,
            "device_start_stop_commands":false,"history_access":false,"audio_route_changes":false,
            "warning":"设备普通录音会保留设备端文件，之后连接飞书可能自动上传；本工具不删除设备文件。"])
        if options.usesRecovery { emit("recovery_policy",["only_new_session_file":true,"after_stop_and_done":true,"history_listing":false]) }
        totalDeadline = now + 180; stageDeadline = now + 15
        for sig in [SIGINT,SIGTERM] {
            signal(sig,SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal:sig,queue:.main)
            source.setEventHandler { [weak self] in self?.finish("user_interrupted",code:130) }
            source.resume(); signals.append(source)
        }
        let ticker = DispatchSource.makeTimerSource(queue:.main)
        ticker.schedule(deadline:.now(),repeating:.milliseconds(200))
        ticker.setEventHandler { [weak self] in self?.tick() }; ticker.resume(); timer = ticker
        central = CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:false])
    }
    func tick() {
        guard !complete else { return }
        if now >= totalDeadline { finish("session_deadline",code:2); return }
        if let deadline=replayDeadline,now>=deadline { finish("recovery_15s_deadline",code:2); return }
        if let deadline = drainDeadline, now >= deadline { finish("device_stop_observed",code:slices.frames > 0 ? 0:2); return }
        if let deadline = audioDeadline, now >= deadline { finish("20s_capture_limit_stop_device_manually",code:2); return }
        if now >= stageDeadline {
            if options.mode == .scan { finish(found.isEmpty ? "no_matching_advertisement":"scan_complete",code:found.isEmpty ? 2:0) }
            else { finish("timeout_" + gate.phase.rawValue,code:2) }
        }
    }
    func finish(_ reason: String, code: Int32) {
        guard !complete else { return }; complete = true
        timer?.cancel(); central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        var result: [String:Any] = ["reason":reason,"phase":gate.phase.rawValue,
            "notifications":packets,"frames":slices.frames,"missing_between_received_frames":slices.missing,
            "duplicates":slices.duplicates,"mark_slices":slices.marks,"starts_at_zero_with_flag":slices.startsAtZero,
            "last_flag":slices.lastFlag,"stop_event":stopped,"pause_event":paused,"transfer_done":done,
            "checksum_or_framing_errors":assembler.corrupt,"unparsed_bytes":assembler.buffered,
            "audio_saved":false,"semantic_accuracy":"not_tested","device_recording_after_disconnect":"unknown_check_indicator"]
        if let n=slices.first { result["first_sequence"] = n; result["estimated_missing_prefix_s"] = Double(n)*0.02 }
        if let n=slices.last { result["last_sequence"] = n }
        if let decoder {
            result["decoded_samples"] = decoder.samples; result["decoded_duration_s"] = Double(decoder.samples)/48000
            result["decoded_rms"] = decoder.rms; result["decoded_peak"] = decoder.peak
            result["decoder_output_rate"] = 48000
            result["decoder_first_output_samples"] = decoder.firstOutputSamples
            result["decoder_sample_deficit"] = slices.frames*960-decoder.samples
            result["opus_toc_counts"] = Dictionary(uniqueKeysWithValues:decoder.tocCounts.map { (String(format:"%02X",$0.key),$0.value) })
            result["opus_stereo_flag_observed"] = decoder.tocCounts.keys.contains { $0 & 4 != 0 }
        }
        if let firstFrameTime, let streamRequested { result["request_to_first_decoded_frame_s"] = firstFrameTime-streamRequested }
        result["full_audio_proven"] = slices.frames > 0 && slices.startsAtZero && slices.missing == 0 && slices.duplicates == 0 &&
            slices.lastFlag && done && stopped && assembler.corrupt == 0 && assembler.buffered == 0 &&
            decoder?.samples == slices.frames*960
        if options.usesRecovery {
            result["recovery_complete"]=gate.phase == .recovered
            result["recovered_frames"]=replayMetrics.frames
            result["recovered_first_sequence"]=replayMetrics.first.map(Int.init) ?? -1
            result["recovered_last_sequence"]=replayMetrics.last.map(Int.init) ?? -1
            result["recovered_samples_16k"]=replayDecoder?.pcm.count ?? 0
            result["recovered_first_packet_samples"]=replayDecoder?.firstOutputSamples ?? 0
            result["recovery_received_frames"]=receivedReplayFrames
            result["recovery_method"]=options.mode == .prefix ? "finite_head_prefix_overlap_stopped_live_tail" : "full_file_replay"
            result["full_audio_proven"]=gate.phase == .recovered && replayDecoder?.pcm.count == expectedReplayFrames*320
            if let replayStart, let recoveryFinished { result["recovery_seconds"]=recoveryFinished-replayStart }
            if let stopTime, let recoveryFinished { result["stop_to_verified_pcm_seconds"]=recoveryFinished-stopTime }
        }
        emit("summary",result)
        emit("manual_check",["message":"请检查录音豆指示灯，必要时手动结束录音；BLE 断开不等于设备已停止。"])
        // Briefly let CoreBluetooth process cancellation; process exit also tears down this connection.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { exit(code) }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !complete else { return }
        guard central.state == .poweredOn else {
            if central.state == .unknown || central.state == .resetting { return }
            finish("bluetooth_state_\(central.state.rawValue)",code:2); return
        }
        emit("scanning",["seconds":12,"service_filter":"D3200"])
        stageDeadline = now+12
        central.scanForPeripherals(withServices:[serviceID],options:[CBCentralManagerScanOptionAllowDuplicatesKey:false])
    }
    func centralManager(_ central: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String:Any], rssi RSSI: NSNumber) {
        guard !complete, peripheral == nil else { return }
        if found.insert(device.identifier).inserted {
            emit("candidate",["local_identifier":device.identifier.uuidString,"rssi":RSSI.intValue])
        }
        guard options.mode != .scan, device.identifier == options.device else { return }
        peripheral = device; device.delegate = self; central.stopScan(); stageDeadline = now+12
        emit("connecting_selected_device")
        central.connect(device,options:nil)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !complete else { central.cancelPeripheralConnection(peripheral); return }
        stageDeadline = now+10; peripheral.discoverServices([serviceID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,error: Error?) { finish("connect_failed",code:2) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,error: Error?) {
        finish("link_disconnected",code:2)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !complete else { return }
        guard error == nil, let service = peripheral.services?.first(where:{$0.uuid == serviceID}) else {
            finish("required_service_missing",code:2); return
        }
        peripheral.discoverCharacteristics([writeID,notifyID],for:service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,error: Error?) {
        guard !complete else { return }
        guard error == nil,
              let w=service.characteristics?.first(where:{$0.uuid == writeID}),
              let n=service.characteristics?.first(where:{$0.uuid == notifyID}),
              w.properties.contains(.write) || w.properties.contains(.writeWithoutResponse),
              n.properties.contains(.notify) || n.properties.contains(.indicate) else {
            finish("required_characteristics_missing",code:2); return
        }
        writer=w; notifier=n; peripheral.setNotifyValue(true,for:n)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,error: Error?) {
        guard !complete else { return }
        guard error == nil, characteristic.uuid == notifyID, characteristic.isNotifying else {
            finish("notifications_unavailable",code:2); return
        }
        send(.info)
    }
    func send(_ request: Request) {
        guard !complete, let peripheral, let writer else { return }
        do {
            let bytes = try request.encoded()
            let kind: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
            guard bytes.count <= peripheral.maximumWriteValueLength(for:kind) else { throw ProbeError.invalid("mtu_too_small") }
            guard kind == .withResponse || peripheral.canSendWriteWithoutResponse else { throw ProbeError.invalid("write_backpressure") }
            // Validate request/state coupling at the final transport boundary.
            switch request {
            case .info: guard gate.phase == .info || gate.phase == .idleCheck else { throw ProbeError.invalid("info_phase") }
            case .handshake: guard gate.phase == .key else { throw ProbeError.invalid("handshake_phase") }
            case .live(let id): guard gate.phase == .head, id == gate.file else { throw ProbeError.invalid("live_phase") }
            case .finished(let id): guard gate.phase == .recoveryHead, id == gate.file, options.usesRecovery else { throw ProbeError.invalid("recovery_phase") }
            }
            stageDeadline=now+8
            peripheral.writeValue(Data(bytes),for:writer,type:kind)
            emit("request",["code":String(format:"%02X/%02X",bytes[5],bytes[6])])
        } catch { fail(error) }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,error: Error?) {
        if error != nil { finish("write_failed",code:2) }
    }
    func fail(_ error: Error) {
        // Avoid localized framework errors containing identifiers/packet data.
        finish((error as? ProbeError)?.description ?? "internal_crypto_or_audio_error",code:2)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,error: Error?) {
        guard !complete else { return }
        guard characteristic.uuid == notifyID, error == nil, let value=characteristic.value else {
            finish("notification_error",code:2); return
        }
        do {
            let oldCorrupt=assembler.corrupt
            let received=try assembler.feed(Array(value))
            guard assembler.corrupt == oldCorrupt else { throw ProbeError.invalid("corrupt_protocol_frame") }
            for packet in received { if !complete { try handle(packet) } }
        } catch { fail(error) }
    }
    func handle(_ p: Packet) throws {
        packets += 1
        guard p.accepted else { throw ProbeError.invalid("device_refused_"+p.code) }
        switch (p.type,p.id) {
        case (1,1):
            let info=try DeviceInfo(p.payload)
            emit("device_info",["recorder_firmware":info.firmware,"case_firmware":info.caseFirmware,
                "wifi_firmware":info.wifiFirmware,"recording":info.recording,
                "user_reported_full_version":"4.92.3.06","full_version_equivalence":"not_assumed"])
            try gate.information(info,observe:options.mode == .observe || options.usesRecovery); infoCount += 1
            if gate.phase == .ended { finish("inspection_complete",code:0) }
            else if gate.phase == .key { send(.handshake(crypto.publicKey)) }
            else if gate.phase == .armed {
                if options.usesRecovery { replayDecoder=try NativeOpus() }
                decoder=try OpusProbe(); stageDeadline=totalDeadline
                emit("armed",["message":"现在可按录音豆实体按钮开始一条公开测试录音（最长20秒），再用实体按钮停止；是否双击按本轮测试要求。音频仅在内存解码。"])
            }
        case (0x2e,1):
            guard gate.phase == .key else { throw ProbeError.invalid("unexpected_handshake") }
            try crypto.complete(p.payload); try gate.keyReady(); emit("handshake_verified"); send(.info)
        case (0x1a,6):
            if let id=try gate.newRecording(p.payload) {
                newRecordingTime=now; audioDeadline=now+20; streamRequested=now
                // An utterance begun near the end of the arming window still
                // gets its bounded capture + recovery allowance.
                totalDeadline=max(totalDeadline,now+40)
                emit("new_recording_event"); send(.live(id))
            }
        case (0x1a,7):
            if gate.phase == .recoveryHead,let id=gate.file {
                let head=try FileHead(p.payload,expected:id,finishedFrames:expectedReplayFrames)
                fileCrypto=try crypto.decryptor(head); try gate.recoveryHeadReady(); stageDeadline=now+3
                emit("recovery_header_verified",["expected_frames":expectedReplayFrames]); return
            }
            guard gate.phase == .head, let id=gate.file else { throw ProbeError.invalid("unrequested_file_head") }
            let head=try FileHead(p.payload,expected:id)
            fileCrypto=try crypto.decryptor(head); try gate.headReady(); stageDeadline=now+3
            emit("live_header_verified")
        case (0x1a,8):
            if gate.phase == .recovering { try handleReplayAudio(p.payload); return }
            guard gate.phase == .streaming || gate.phase == .draining,
                  let fileCrypto, let decoder, !p.payload.isEmpty, p.payload.count%166 == 0 else {
                throw ProbeError.invalid("unexpected_or_misaligned_audio")
            }
            for offset in stride(from:0,to:p.payload.count,by:166) {
                let seq=u32(p.payload,offset), flags=p.payload[offset+4]
                let previousMissing=slices.missing
                guard try slices.accept(seq:seq,flags:flags) else { continue }
                guard slices.missing == previousMissing else { throw ProbeError.invalid("missing_audio_frames") }
                let packet=try fileCrypto.decode(Array(p.payload[(offset+5)..<(offset+165)]),sequence:seq)
                if options.usesRecovery { liveHashes[seq]=Data(SHA256.hash(data:Data(packet))) }
                if options.mode == .prefix { liveSlices[seq]=PlainSlice(flags:flags,opus:packet) }
                try decoder.decode(packet)
                if firstFrameTime == nil { firstFrameTime=now; emit("first_audio_decoded",["sequence":seq,"ready_for_public_speech":true]) }
                if flags&1 != 0 { emit("mark_flag_observed",["relative_audio_s":Double(seq-(slices.first ?? seq))*0.02]) }
            }
            stageDeadline=now+3
            if now-lastProgress>=1 {
                lastProgress=now; emit("audio_progress",["decoded_seconds":Double(decoder.samples)/48000,"rms":decoder.rms,"peak":decoder.peak])
            }
        case (0x18,0x82):
            guard let action=p.payload.first else { throw ProbeError.invalid("recording_event_layout") }
            emit("recording_state_event",["value":action,"physical_gesture":"requires_user_confirmation"])
            if action==0 && !stopped {
                stopped=true; stopTime=now; gate.stopped(); drainDeadline=now+2; stageDeadline=now+3
                if done { try afterLiveEnd() }
            }
            else if action==2 { paused=true } // Pause is never reported as a completed stop.
        case (0x1a,0x0a):
            guard let expected=gate.file, p.payload.count>=9, u32(p.payload,5)==expected else {
                throw ProbeError.invalid("transfer_end_file_mismatch")
            }
            if gate.phase == .recovering {
                try gate.recoveryDone(replayMetrics,expected:expectedReplayFrames)
                guard let replayDecoder,replayDecoder.pcm.count==expectedReplayFrames*320 else { throw ProbeError.invalid("recovered_sample_count") }
                recoveryFinished=now
                try replayDecoder.sendToOwnedPipe()
                finish("complete_current_recording_recovered",code:0); return
            }
            if gate.phase == .recoveryHead { throw ProbeError.invalid("duplicate_end_before_recovery_header") }
            done=true; emit("transfer_end_observed")
            if stopped { try afterLiveEnd() }
        case (0x1a,0x12): throw ProbeError.invalid("unknown_1A12_layout_not_assumed_mark")
        default:
            // Only code/length, never content, serial numbers, timestamps or keys.
            emit("other_event",["code":p.code,"length":p.payload.count])
        }
    }
    func afterLiveEnd() throws {
        if !options.usesRecovery { finish("device_stop_and_end_observed",code:slices.frames>0 ? 0:2); return }
        expectedReplayFrames=try gate.beginRecovery(stopped:stopped,done:done,finalSequence:slices.last,lastFlag:slices.lastFlag)
        audioDeadline=nil; drainDeadline=nil; replayStart=now; replayDeadline=now+15
        fileCrypto=nil
        emit("recovery_requested",["live_first_sequence":slices.first.map(Int.init) ?? -1,"expected_frames":expectedReplayFrames])
        send(.finished(gate.file!))
    }
    func handleReplayAudio(_ payload:[UInt8]) throws {
        guard !payload.isEmpty,payload.count%166==0,let fileCrypto,let replayDecoder else { throw ProbeError.invalid("recovery_audio_layout") }
        for offset in stride(from:0,to:payload.count,by:166) {
            let seq=u32(payload,offset), flags=payload[offset+4]
            if options.mode == .prefix {
                guard Int(seq)==prefixSlices.count,let firstLive=slices.first,seq<=firstLive else { throw ProbeError.invalid("prefix_sequence_gap_or_duplicate") }
                let packet=try fileCrypto.decode(Array(payload[(offset+5)..<(offset+165)]),sequence:seq)
                prefixSlices[seq]=PlainSlice(flags:flags,opus:packet); receivedReplayFrames += 1
                if seq==firstLive {
                    let combined=try mergePrefix(prefixSlices,live:liveSlices,expected:expectedReplayFrames)
                    for (n,slice) in combined.enumerated() {
                        _=try replayMetrics.accept(seq:UInt32(n),flags:slice.flags)
                        try replayDecoder.decode(slice.opus)
                    }
                    try gate.recoveryDone(replayMetrics,expected:expectedReplayFrames)
                    guard replayDecoder.pcm.count==expectedReplayFrames*320 else { throw ProbeError.invalid("merged_sample_count") }
                    recoveryFinished=now
                    // Disconnect before ASR to stop the unnecessary remainder.
                    if let peripheral { central.cancelPeripheralConnection(peripheral) }
                    try replayDecoder.sendToOwnedPipe()
                    finish("current_recording_prefix_merged",code:0); return
                }
                continue
            }
            guard Int(seq)==replayMetrics.frames,Int(seq)<expectedReplayFrames else { throw ProbeError.invalid("recovery_sequence_gap_or_duplicate") }
            guard try replayMetrics.accept(seq:seq,flags:flags) else { throw ProbeError.invalid("recovery_duplicate") }
            receivedReplayFrames += 1
            let packet=try fileCrypto.decode(Array(payload[(offset+5)..<(offset+165)]),sequence:seq)
            if let hash=liveHashes[seq],hash != Data(SHA256.hash(data:Data(packet))) { throw ProbeError.invalid("replay_live_overlap_mismatch") }
            try replayDecoder.decode(packet)
        }
        stageDeadline=now+3
    }
}

@main struct Main {
    static func main() {
        let args=Array(CommandLine.arguments.dropFirst())
        if args == ["self-test"] { do { try selfTest(); exit(0) } catch { emit("test_failure",["reason":String(describing:error)]); exit(1) } }
        do {
            let options=try Options(args)
            let probe=Probe(options); probe.start()
            withExtendedLifetime(probe) { RunLoop.main.run() }
        } catch {
            print("Usage: SoundcoreBLEProbe scan | inspect --device UUID | observe --device UUID | recover --device UUID | prefix --device UUID | self-test")
            print("observe: 只接收空闲确认后新开始的录音；最多20秒；不保存音频、不控制录音开关。")
            exit(2)
        }
    }
}
