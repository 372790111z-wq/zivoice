import Foundation
let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let fm=FileManager.default
try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
defer{try? fm.removeItem(at:root)}
let legacy=root.appendingPathComponent("state.json")
let data:Data
if let path=ProcessInfo.processInfo.environment["ZV_TEST_COPY"] { data=try Data(contentsOf:URL(fileURLWithPath:path)) }
else {var sample=DiskState();sample.records=(0..<1700).map{_ in VoiceRecord()};data=try JSONEncoder().encode(sample)}
try data.write(to:legacy)
let json=JSONEncoder();json.outputFormatting = [.sortedKeys]
func check(_ v:Bool,_ message:String) {if !v{print("FAIL",message);exit(1)}}
let old=try StateStore(directory:root)
func open()throws->StateStore {try StateStore(directory:root,database:LocalDatabase(root))}
func benchmarkOpen(_ label:String,_ create:()throws->StateStore)throws{
    let start=Date(),cpu=clock()
    for _ in 0..<4 {let store=try create();check(store.state.records.count==old.state.records.count,"cold")}
    print(label,"4 opens ms",Int(-start.timeIntervalSinceNow*1000),"cpu ms",Int(1000*(clock()-cpu)/CLOCKS_PER_SEC))
}
let t=Date()
let fresh=try open()
print("import ms",Int(-t.timeIntervalSinceNow*1000),"records",fresh.state.records.count,"terms",fresh.state.terms.count)
check(try json.encode(old.state)==json.encode(fresh.state),"canonical equality")
check(try Data(contentsOf:legacy)==data,"legacy preserved")
let plan=try ProfileMerge(local:LocalProfile(fresh.state),owner:SyncOwner(user:UUID(),project:"test"),remote:SyncProfile(),scope:SyncScope(words:true,style:true))
check(plan.profile.words==fresh.state.terms && plan.conflicts.isEmpty,"local-only sync preflight")
print("local-only preflight",plan.output.words.count,"active terms")
try benchmarkOpen("JSON"){try StateStore(directory:root)}
try benchmarkOpen("SQLite",open)
let stale=try open()
var item=VoiceRecord()
fresh.checkpoint(item){_ in exit(2)}
item.finalText="新行"
try fresh.upsert(item)
do{try stale.save();exit(3)}catch{}
let next=try open()
if let file=ProcessInfo.processInfo.environment["ZV_TEST_EXPORT"]{
    let script=URL(fileURLWithPath:file)
    let output=root.appendingPathComponent("rollback.json")
    func run()throws->Int32{
        let proc=Process();proc.executableURL=URL(fileURLWithPath:"/usr/bin/env")
        proc.arguments=["python3",script.path,next.file.path,output.path]
        proc.standardError=FileHandle.nullDevice
        try proc.run();proc.waitUntilExit()
        return proc.terminationStatus
    }
    check(try run()==0,"legacy export")
    check(try run() != 0,"exclusive export")
    let rolled=try JSONDecoder().decode(DiskState.self,from:Data(contentsOf:output))
    check(try json.encode(rolled)==json.encode(next.state),"legacy rollback")
}
check(try json.encode(next.state)==json.encode(fresh.state),"checkpoint and stale writer")
next.state.records.removeFirst()
try next.save()
check(try json.encode(open().state)==json.encode(old.state),"delete roundtrip")
func measure(_ store:StateStore)throws{
 let start=Date(),cpu=clock()
 var row=VoiceRecord()
 for i in 0..<24 {row.finalText="样本 \(i)";try store.upsert(row)}
 print(store.database==nil ? "JSON":"SQLite","24 saves ms",Int(-start.timeIntervalSinceNow*1000),"cpu ms",Int(1000*(clock()-cpu)/CLOCKS_PER_SEC))
}
do {
    let holder=try open()
    let before=holder.state.records
    try holder.addTerm("DatabaseRoundtripSample")
    let term=holder.state.terms.last!.id
    try holder.updateTerm(id:term,text:"DatabaseRoundtripEdited")
    try holder.setTermsDeleted(ids:[term],deleted:true)
    try holder.setTermDeleted(id:term,deleted:false)
    let loaded=try open()
    check(loaded.state.terms.last?.text=="DatabaseRoundtripEdited" && loaded.state.terms.last?.deleted==false,"profile persists")
    check(try json.encode(before)==json.encode(loaded.state.records),"profile saves preserve history")
    if var older=before.last {
        older.finalText="Changed older entry"
        try holder.upsert(older)
        check(try open().state.records.last?.finalText==older.finalText,"update non-head row")
        holder.state.records.insert(older,at:0)
        do {try holder.saveProfile();exit(8)} catch {}
        check(try open().state.records.count==before.count,"duplicate rejected")
    }
    print("PASS profile-only saves, history order, older row and duplicate rejection")
}
let current=try open()
try measure(current)
check(try Data(contentsOf:legacy)==data,"benchmark legacy preserved")
try measure(old)
do{_=try open();exit(4)}catch{}
print("PASS database round trip, deletion, interrupted/legacy writer guards")

let resumed=root.appendingPathComponent("reupgrade")
try fm.createDirectory(at:resumed,withIntermediateDirectories:false)
try data.write(to:resumed.appendingPathComponent("state.json"))
var owner=SyncOwner(user:UUID(),project:"test")
owner.paused=false
let side=["syncLedger":try json.encode(owner),"inactiveProfile":Data("preserved".utf8)]
try json.encode(side).write(to:resumed.appendingPathComponent(".sync-resume-v1"))
let upgraded=try StateStore(directory:resumed,database:LocalDatabase(resumed))
let savedOwner=try JSONDecoder().decode(SyncOwner.self,from:upgraded.state.syncLedger!)
check(savedOwner.user==owner.user && savedOwner.paused && upgraded.state.inactiveProfile==side["inactiveProfile"],"pause after downgrade")
print("PASS re-upgrade pauses account and preserves both workspaces")
