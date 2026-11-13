import AppKit
struct Term { var text:String;var deleted=false;var aliases:[String]? }
struct ZiError: LocalizedError {var message:String;var errorDescription:String?{message};init(_ s:String){message=s}}
func snap(_ s:String,_ n:Int)->EditorSnapshot {EditorSnapshot(value:s,selection:NSRange(location:n,length:0),evidence:["characters":s.utf16.count])}
Task { @MainActor in
 var cases=0,failures=0
 let alphabet=["A","B","\n","🙂","e\u{301}"]
 var values=[""]
 for _ in 0..<3 {values += values.filter{$0.count<=2}.flatMap{v in alphabet.map{v+$0}};values=Array(Set(values))}
 let payloads=["A","AB","🙂","\n","e\u{301}"]
 for old in values where !old.isEmpty {
  for text in payloads {
   for k in 0...old.utf16.count where EditorSnapshot.validSelection(NSRange(location:k,length:0),in:old) {
    let actual=(old as NSString).replacingCharacters(in:NSRange(location:k,length:0),with:text)
    var sites:[Int]=[]
    for j in 0...old.utf16.count where EditorSnapshot.validSelection(NSRange(location:j,length:0),in:old) && EditorSnapshot.validSelection(NSRange(location:j,length:text.utf16.count),in:actual) {
     if (old as NSString).replacingCharacters(in:NSRange(location:j,length:0),with:text) == actual {sites.append(j)}
    }
    let got=TextDelivery.uniqueInsertionRange(before:snap(old,0),after:snap(actual,text.utf16.count),text:text)?.location
    let expected=sites.count==1 ? sites[0]:nil
    cases+=1;if got != expected {failures+=1}
   }
  }
 }
 let draft=String(repeating:"A",count:11000)+"|",text="公开测试";let before=snap(draft,1),after=snap(draft+text,1+text.utf16.count)
 var timings:[Double]=[]
 for _ in 0..<1000 {let t=ProcessInfo.processInfo.systemUptime;_ = TextDelivery.uniqueInsertionRange(before:before,after:after,text:text);timings.append((ProcessInfo.processInfo.systemUptime-t)*1000)}
 timings.sort()
 print(String(decoding:try JSONSerialization.data(withJSONObject:["oracleCases":cases,"failures":failures,"benchmarkIterations":1000,"fieldUTF16":draft.utf16.count,"helperP95Ms":timings[950],"helperMaxMs":timings.last!],options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
 exit(failures==0 ? 0:1)
}
RunLoop.main.run()
