import Foundation
import SQLite3

// One connection per StateStore. Its existing serial writer owns every write.
// The old JSON is a read-only rollback source, never a second writable store.
final class LocalDatabase: StatePersistence {
    private let db: OpaquePointer
    let url: URL
    private let legacy: URL
    private var version = 0
    private var ids = [String]()
    private var cache = [String:Data]()
    private var legacyStamp: String {
        guard let a = try? FileManager.default.attributesOfItem(atPath: legacy.path),
              let d = a[.modificationDate] as? Date else { return "absent" }
        return "\(d.timeIntervalSince1970)-\(a[.size] ?? 0)-\(a[.systemFileNumber] ?? 0)"
    }
    private var failure: ZiError { ZiError("本机数据库读写失败，未覆盖旧数据。请检查磁盘和备份。") }
    init(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        legacy = directory.appendingPathComponent("state.json")
        url = directory.appendingPathComponent("profile-v1.sqlite3")
        guard (try? fm.destinationOfSymbolicLink(atPath:url.path)) == nil else { throw ZiError("数据库路径异常。") }
        var handle:OpaquePointer?
        guard sqlite3_open_v2(url.path,&handle,SQLITE_OPEN_FULLMUTEX|SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE,nil)==SQLITE_OK, let handle else {
            sqlite3_close(handle); throw ZiError("无法打开本机数据库。")
        }
        db=handle
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        sqlite3_busy_timeout(db,1500)
        try exec("PRAGMA trusted_schema=OFF; PRAGMA secure_delete=ON; PRAGMA synchronous=FULL; PRAGMA journal_mode=DELETE;")
        try exec("""
        CREATE TABLE IF NOT EXISTS profile(id INTEGER PRIMARY KEY CHECK(id=1), version INTEGER NOT NULL, stamp TEXT NOT NULL, body BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS history(id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL UNIQUE, body BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS backup(id TEXT PRIMARY KEY NOT NULL, body BLOB NOT NULL);
        """)
    }
    deinit { sqlite3_close(db) }
    private func exec(_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else {throw failure}
    }
    private func query(_ sql:String,_ args:[Any]=[],row:(OpaquePointer)throws->Void = {_ in})throws{
        var ptr:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&ptr,nil)==SQLITE_OK,let p=ptr else {throw failure}
        defer {sqlite3_finalize(p)}
        let copy=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        for (i,arg) in args.enumerated(){
            let index=Int32(i+1), rc:Int32
            if let value=arg as? String {rc=sqlite3_bind_text(p,index,value,-1,copy)}
            else if let value=arg as? Int {rc=sqlite3_bind_int64(p,index,Int64(value))}
            else if let data=arg as? Data {
                rc=data.withUnsafeBytes {sqlite3_bind_blob(p,index,$0.baseAddress,Int32($0.count),copy)}
            } else {throw failure}
            guard rc==SQLITE_OK else {throw failure}
        }
        while true {
            switch sqlite3_step(p) {
            case SQLITE_ROW:try row(p)
            case SQLITE_DONE:return
            default:throw failure
            }
        }
    }
    private func bytes(_ p:OpaquePointer,_ col:Int32)throws->Data {
        guard let b=sqlite3_column_blob(p,col) else {throw failure}
        return Data(bytes:b,count:Int(sqlite3_column_bytes(p,col)))
    }
    func read()throws->DiskState? {
        try exec("BEGIN")
        defer {try? exec("ROLLBACK")}
        var state:DiskState?
        let decode=JSONDecoder()
        try query("SELECT version,stamp,body FROM profile WHERE id=1"){ p in
            guard String(cString:sqlite3_column_text(p,1))==legacyStamp else {
                throw ZiError("旧版数据已变化，已停止打开以防覆盖。请保留两个版本后核对。")
            }
            version=Int(sqlite3_column_int64(p,0))
            state=try decode.decode(DiskState.self,from:bytes(p,2))
            guard version>0,state?.records.isEmpty==true else {throw failure}
        }
        ids=[];cache=[:]
        // Decode the ordered array once. This avoids per-record decoder setup,
        // keeps SQLite's result bounded to one row and reuses bytes on the next save.
        var records=Data([91])
        try query("SELECT id,body FROM history ORDER BY position DESC"){ p in
            guard state != nil else {throw failure}
            let data=try bytes(p,1),id=String(cString:sqlite3_column_text(p,0))
            if !ids.isEmpty {records.append(44)}
            records.append(data)
            ids.append(id);cache[id]=data
        }
        records.append(93)
        let decoded=try decode.decode([VoiceRecord].self,from:records)
        guard decoded.count==ids.count,cache.count==ids.count else{throw failure}
        for i in ids.indices where decoded[i].id != ids[i] {throw failure}
        state?.records=decoded
        return state
    }
    func write(_ state:DiskState,changed:String?)throws{
        let encoder=JSONEncoder()
        var header=state; header.records=[]
        // A profile-only save does not touch history. For checkpoints,
        // the prior ID list has already passed uniqueness and ordering checks.
        let newIDs=state.records.map{$0.id}
        let same=newIDs==ids
        let prepend=changed != nil && newIDs.count==ids.count+1 && newIDs.first==changed &&
            !ids.contains(newIDs[0]) && newIDs.dropFirst().elementsEqual(ids)
        let rebuild = !same && !prepend
        if rebuild && Set(newIDs).count != newIDs.count {throw failure}
        let positions:Range<Int>
        if let changed,!rebuild {
            if let i=newIDs.firstIndex(of:changed) {positions=i..<(i+1)}
            else {positions=0..<0}
        } else {positions=state.records.indices}
        var delta=[String:Data]()
        try exec("BEGIN IMMEDIATE")
        do {
            if version==0 {
                try query("INSERT INTO profile VALUES(1,1,?,?)",[legacyStamp,try encoder.encode(header)])
            } else {
                try query("UPDATE profile SET version=version+1,body=? WHERE id=1 AND version=? AND stamp=?",[try encoder.encode(header),version,legacyStamp])
                guard sqlite3_changes(db)==1 else {throw failure}
            }
            if rebuild {try exec("DELETE FROM history")}
            for i in positions {
                let record=state.records[i]
                let data=try encoder.encode(record)
                if !rebuild && cache[record.id]==data {continue}
                try query("INSERT INTO history VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body",
                          [record.id,newIDs.count-i,data])
                delta[record.id]=data
            }
            try exec("COMMIT")
        } catch {try? exec("ROLLBACK");throw error}
        version+=1;ids=newIDs
        if rebuild {cache=delta} else {cache.merge(delta){_,new in new}}
    }
    // List only the current account's backup keys. Never decode all snapshots on launch.
    func savedKeys(_ prefix:String)throws->[String]{
        var ids=[String]()
        try query("SELECT id FROM backup WHERE substr(id,1,length(?))=? ORDER BY rowid DESC",[prefix,prefix]){p in
            ids.append(String(cString:sqlite3_column_text(p,0)))
        }
        return ids
    }
    func savedData(_ id:String)throws->Data {
        var data:Data?
        try query("SELECT body FROM backup WHERE id=?",[id]){ p in data=try bytes(p,0) }
        guard let data else{throw failure}
        return data
    }
    func backup(_ data:Data, key:String)throws{
        try query("INSERT OR IGNORE INTO backup VALUES(?,?)",[key,data])
    }
}
