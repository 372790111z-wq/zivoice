import AppKit
@MainActor final class MockEditor:DictionaryFieldReader {
    var value:String?="请检查项目文档。"
    var keys:UInt32=1
    func dictionaryFieldValue()->String?{value}
}
@MainActor func run() async throws{
    func wait(_ ms:UInt64) async throws {try await Task.sleep(nanoseconds:ms*1_000_000)}
    let f=MockEditor(),initial=f.value!,edit=String(f.value!.dropLast())
    let watch=ExpressionWatch(keys:{f.keys})
    var events=[String?]()
    func begin(_ prior:String="") {
        f.value=prior+initial
        watch.start(target:f,prior:prior,text:initial){v,_ in events.append(v)}
    }
    func change(_ s:String?,user:Bool=true){f.value=s;if user{f.keys+=1};watch.changed()}
    func enter(){f.keys+=1;watch.plainReturn();f.value=""}
    func assertEvent(_ v:String?,_ name:String) {
        guard events.count==1,events[0]==v else {print("FAIL",name,events.count);exit(1)}
        events=[]
    }
    begin();try await wait(95);change(edit);try await wait(200);enter();try await wait(110);assertEvent(edit,"enter after stable readback")
    begin();try await wait(95);change(edit);try await wait(55);enter();try await wait(120);assertEvent(nil,"too fast")
    begin();try await wait(95);change(edit);try await wait(180);change("");try await wait(100);assertEvent(nil,"clear")
    begin();try await wait(95);change(edit);try await wait(180);change(initial);try await wait(80);enter();try await wait(110);assertEvent(nil,"undo")
    begin();try await wait(95);change(edit);try await wait(180);f.keys+=1;enter();try await wait(100);assertEvent(nil,"other key")
    begin();try await wait(95);change(edit,user:false);try await wait(110);assertEvent(nil,"programmatic")
    begin();try await wait(95);change(edit);watch.loseContext();try await wait(130);assertEvent(nil,"focus")
    begin("旧内容");try await wait(95);change("其他内容"+edit);try await wait(110);assertEvent(nil,"new context")
    begin();try await wait(95);change(edit);watch.stop();try await wait(190);precondition(events.isEmpty)
    begin();try await wait(95);change(edit);try await wait(2130);assertEvent(edit,"stable")
    print("PASS 10")
}
Task{ @MainActor in
    do {try await run();exit(0)}catch{exit(1)}
}
dispatchMain()
