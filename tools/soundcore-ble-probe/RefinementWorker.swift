import Foundation
import Darwin

// This is a separate entry point. The production main.swift is excluded from
// the build; no App, StateStore, Keychain, editor or microphone is instantiated.
enum ProbeTextWire {
    static let limit = 16384
    static func exact(_ handle: FileHandle, _ count: Int, allowEOF: Bool = false) throws -> Data? {
        var data = Data()
        while data.count < count {
            let part = try handle.read(upToCount: count-data.count) ?? Data()
            if part.isEmpty {
                if data.isEmpty && allowEOF { return nil }
                throw ZiError("text_pipe_truncated")
            }
            data.append(part)
        }
        return data
    }
    static func parse(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= limit,
              let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              Set(object.keys) == ["text"], let text = object["text"] as? String,
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !text.contains("\0") else { throw ZiError("text_request_invalid") }
        try LocalTextModel.validateText(text)
        return text
    }
    static func receive(_ handle: FileHandle = .standardInput) throws -> String? {
        guard let head = try exact(handle,4,allowEOF:true) else { return nil }
        let n = head.reduce(0) { ($0<<8)|Int($1) }
        guard n>0,n<=limit else { throw ZiError("text_request_length") }
        return try parse(exact(handle,n)!)
    }
    static func send(_ object: [String:Any]) throws {
        let data = try JSONSerialization.data(withJSONObject:object,options:.sortedKeys)
        guard data.count<=65536 else { throw ZiError("text_response_length") }
        var n=UInt32(data.count).bigEndian
        var packet=withUnsafeBytes(of:&n) { Data($0) }; packet.append(data)
        try FileHandle.standardOutput.write(contentsOf:packet)
    }
    static func tests() throws -> Int {
        var count=0
        func reject(_ raw:Data) throws {
            do { _=try parse(raw) } catch { count+=1; return }
            throw ZiError("invalid_wire_accepted")
        }
        for raw in [Data(),Data("[]".utf8),Data("{}".utf8),Data("{\"text\":1}".utf8),
                    Data("{\"text\":\" \"}".utf8),Data("{\"text\":\"a\",\"endpoint\":\"https://example.com\"}".utf8),
                    Data([0xff]),Data(repeating:65,count:limit+1)] { try reject(raw) }
        try reject(JSONSerialization.data(withJSONObject:["text":String(repeating:"中",count:3001)]))
        try reject(JSONSerialization.data(withJSONObject:["text":"a\0b"]))
        let source="不要转账，金额是一百二十三元四角五分。"
        guard try parse(JSONSerialization.data(withJSONObject:["text":source]))==source else { throw ZiError("text_wire_changed_source") };count+=1
        for bytes in [Data([0,0,0,0]),Data([0,1,0,0]),Data([0,0,0]),Data([0,0,0,5,123])] {
            let pipe=Pipe();try pipe.fileHandleForWriting.write(contentsOf:bytes);try pipe.fileHandleForWriting.close()
            do { _=try receive(pipe.fileHandleForReading);throw ZiError("bad_frame_accepted") }
            catch let error as ZiError where error.message=="bad_frame_accepted" { throw error }
            catch { count+=1 }
            try pipe.fileHandleForReading.close()
        }
        return count
    }
}

@main struct ProbeRefinementMain {
    @MainActor static func main() async {
        let args=Array(CommandLine.arguments.dropFirst())
        if args.count==3,args[0]=="--local-text-host",let parent=Int32(args[1]),let port=Int(args[2]) {
            do { try runLocalTextHost(parent:parent,port:port) } catch { exit(2) }
        }
        if args==["--self-test"] {
            do {
                let wire=try ProbeTextWire.tests(), rules=try refinementPolicyTests()
                try ProbeTextWire.send(["status":"tests_passed","wireChecks":wire,"protectionChecks":rules.count]);return
            } catch { exit(2) }
        }
        guard args.count==2,args[0]=="--worker-parent",let parent=Int32(args[1]),parent>1,getppid()==parent else { exit(64) }
        let runtime=LocalTextRuntime();defer { runtime.stop() }
        do {
            let connection=try await runtime.ready()
            guard connection.config.provider=="local",!connection.config.allowRemote,
                  connection.config.model==LocalTextModel.alias else { throw ZiError("text_local_configuration") }
            try ProbeTextWire.send(["status":"ready","protocol":"ble-natural-v1","level":"natural","model":LocalTextModel.alias])
            // Bounded diagnostic session, never a public/background text service.
            for _ in 0..<16 {
                guard getppid()==parent else { return }
                guard let text=try await Task.detached(operation:{ try ProbeTextWire.receive() }).value else { return }
                let start=ProcessInfo.processInfo.systemUptime
                let output=try await runtime.services.process(text:text,selected:"",mode:"dictation",language:"zh-CN",config:connection.config,key:connection.key,terms:[],refinementLevel:"natural")
                guard let evidence=output.refinement else { throw ZiError("text_missing_protection") }
                try ProbeTextWire.send(["status":evidence.status=="success" ? "ok":"protected_raw",
                    "source":text,"text":output.text,"refinement":jsonObject(evidence),"run":jsonObject(output.run),
                    "note":output.note as Any? ?? NSNull(),"worker_elapsed_s":ProcessInfo.processInfo.systemUptime-start])
            }
        } catch {
            // No raw framework errors or credentials on stdout/stderr.
            try? ProbeTextWire.send(["status":"error","code":"complete_refinement_failed"])
            exit(2)
        }
    }
}
