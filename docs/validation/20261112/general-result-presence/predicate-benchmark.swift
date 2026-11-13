import AppKit
struct Term {var text:String;var deleted=false;var aliases:[String]?}
struct ZiError: LocalizedError {var message:String;var errorDescription:String?{message};init(_ s:String){message=s}}
func priorPredicate(before:EditorSnapshot,after:EditorSnapshot,text:String) -> Bool {
 guard !text.isEmpty,before.verifiable,after.verifiable,
 let prior=before.value,!prior.isEmpty,!prior.contains(text),
 before.selection == NSRange(location:0,length:0),
 after.value == text,after.value != before.value,
 after.evidence["characters"] == text.utf16.count,
 after.selection == NSRange(location:text.utf16.count,length:0) else{return false}
 return true
}
Task { @MainActor in
 var rows:[[String:Any]]=[]
 for (size,iterations) in [(27,1000),(12000,1000),(1048576,50)] {
  let prior=String(repeating:"P",count:size),text="公开结果🙂"
  let before=EditorSnapshot(value:prior,selection:NSRange(location:size/2,length:0),evidence:["characters":size])
  let after=EditorSnapshot(value:text,selection:NSRange(location:text.utf16.count,length:0),evidence:["characters":text.utf16.count])
  var samples:[Double]=[],baseline:[Double]=[]
  for _ in 0..<iterations {
   let oldStart=ProcessInfo.processInfo.systemUptime
   guard !priorPredicate(before:before,after:after,text:text) else {exit(2)}
   baseline.append((ProcessInfo.processInfo.systemUptime-oldStart)*1000)
   let started=ProcessInfo.processInfo.systemUptime
   guard TextDelivery.completeResultVisible(before:before,after:after,text:text) else {exit(1)}
   samples.append((ProcessInfo.processInfo.systemUptime-started)*1000)
  }
  samples.sort();baseline.sort();rows.append(["beforeUTF16":size,"iterations":iterations,"p95Ms":samples[Int(Double(iterations)*0.95)],"maxMs":samples.last!,"priorP95Ms":baseline[Int(Double(iterations)*0.95)],"priorMaxMs":baseline.last!])
 }
 let data=try JSONSerialization.data(withJSONObject:["scope":"Presence predicate only; not speech, model, AX, native delivery or end-to-end latency","rows":rows],options:[.sortedKeys,.prettyPrinted]);print(String(decoding:data,as:UTF8.self));exit(0)
}
RunLoop.main.run()
