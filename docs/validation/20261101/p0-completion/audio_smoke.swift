import Foundation
import AVFoundation
import AppKit

// Only the data types consumed by the unmodified production capture sources.
// No mocked hardware, audio unit, mute setter, microphone, or input buffers.
struct Preferences { var microphone = "auto"; var preferBuiltIn = true; var muteWhileRecording = false }
struct ZiError: LocalizedError { var message:String; init(_ s:String){message=s}; var errorDescription:String?{message} }
struct AudioOutputState: Codable { var deviceID:UInt32;var name:String;var sampleRate:Double?;var volume:Float?;var muted:Bool? }
struct AudioCaptureInfo: Codable {
    var inputDeviceID:UInt32;var inputName:String;var bluetoothInput:Bool;var sampleRate:Double;var channels:UInt32
    var outputBefore:AudioOutputState?;var outputDuring:AudioOutputState?;var outputAfter:AudioOutputState?;var temporaryMute:OutputMuteResult?
}
@main struct Smoke {
    @MainActor static func main() async {
        let folder=URL(fileURLWithPath:CommandLine.arguments[1]); var rows:[[String:Any]]=[]
        do {
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {throw ZiError("Existing microphone authorization unavailable; no prompt requested")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let cases = CommandLine.arguments.contains("--default-cycles") ? (1...10).map { ("default-stop-\($0)",false,false) } : [("default-stop",false,false),("optional-mute-stop",true,false),("optional-mute-cancel",true,true)]
            for (name,mute,cancel) in cases {
                let before=Hardware.outputState()
                guard before?.muted == false else {throw ZiError("Output not proven unmuted; preserving user state and skipping mute test")}
                let recorder=Recorder(); defer {recorder.cancel()}
                var pref=Preferences(); pref.muteWhileRecording=mute
                let id="owned-audio-smoke-"+name
                defer {for ext in ["caf","wav"] {try? FileManager.default.removeItem(at:folder.appendingPathComponent(id+"."+ext))}}
                try recorder.start(preferences:pref,directory:folder,id:id)
                let beginStatus=recorder.outputMute.result.status
                try await Task.sleep(nanoseconds:600_000_000)
                let during=Hardware.outputState()
                let frames=recorder.frames
                if cancel {recorder.cancel()} else {_ = try recorder.stop()}
                let after=Hardware.outputState()
                let restored=after?.deviceID == before?.deviceID && after?.muted == before?.muted
                let mutedAsRequested = mute ? during?.muted == true && beginStatus == "muted" : during?.muted == before?.muted && beginStatus == "not_requested"
                let rateUnchanged = before?.sampleRate == during?.sampleRate && during?.sampleRate == after?.sampleRate
                let encoder=JSONEncoder()
                func value<T:Encodable>(_ item:T?) throws -> Any {guard let item else{return NSNull()};return try JSONSerialization.jsonObject(with:encoder.encode(item))}
                rows.append(["name":name,"beginStatus":beginStatus,"endStatus":recorder.outputMute.result.status,"before":try value(before),"during":try value(during),"after":try value(after),"capturedFrames":frames,"inputName":recorder.diagnostics?.inputName ?? "unknown","inputSampleRate":recorder.sampleRate,"passed":restored && mutedAsRequested && rateUnchanged && frames>0])
                guard restored else {throw ZiError("Output restoration not confirmed; stopping additional tests")}
            }
            let report:[String:Any]=["scope":"Actual installed hardware through unchanged Audio.swift/InputOnlyCapture.swift/OutputMuteLease.swift, minimal data types; 600ms each, no ASR/refinement/UI/delivery or listener subjective acceptance claim; owned audio removed at exit","rows":rows,"passed":rows.allSatisfy{$0["passed"] as? Bool == true}]
            print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
        } catch {print(String(decoding:try! JSONSerialization.data(withJSONObject:["passed":false,"error":error.localizedDescription,"rows":rows],options:[.prettyPrinted,.sortedKeys]),as:UTF8.self));exit(1)}
    }
}
