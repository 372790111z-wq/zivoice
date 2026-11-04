import Foundation
import AVFoundation

@MainActor func runPublicASRCorpusChecks() throws -> [String] {
    var passed:[String] = []
    func check(_ value:Bool,_ name:String) throws { guard value else { throw ZiError("公开采样检查失败："+name) }; passed.append(name) }
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("ZiVoice-test-public-corpus-"+UUID().uuidString,isDirectory:true).resolvingSymlinksInPath()
    try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:root) }
    let source = root.appendingPathComponent("owned-public-fixture.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16000)!
    buffer.frameLength = 16000
    for i in 0..<16000 { buffer.floatChannelData![0][i] = Float(sin(Double(i)*0.1)*0.01) }
    do { let file = try AVAudioFile(forWriting:source,settings:format.settings); try file.write(from:buffer) }
    let original = try Data(contentsOf:source), now = Date(), corpus = try PublicASRCorpus(root:root,now:now)
    var record = VoiceRecord(); record.createdAt = now; record.mode = "dictation"; record.startSource = "shortcut"; record.rawText = "公开测试，不要转账。"
    record.asrRun = ModelRun(provider:"qwen3",endpoint:"fixture",configuredModel:"fixture",requestedModel:"fixture",reportedModel:"fixture",status:"success",elapsedMs:1)
    try check(try corpus.capture(source,record:record,now:now),"explicit-public-fixture-is-copied-once")
    try check(try !corpus.capture(source,record:record,now:now),"duplicate-record-cannot-create-another-audio-copy")
    var changed = record; changed.id = UUID().uuidString; changed.mode = "translation"
    try check(try !corpus.capture(source,record:changed,now:now),"non-dictation-mode-never-enters-public-corpus")
    changed.mode = "dictation"; changed.startSource = "button"
    try check(try !corpus.capture(source,record:changed,now:now),"collection-requires-the-explicit-shortcut-test-flow")
    changed.startSource = "shortcut"; changed.asrRun?.provider = "remote"
    try check(try !corpus.capture(source,record:changed,now:now),"remote-recognition-is-excluded-from-public-local-corpus")
    changed.asrRun?.provider = "qwen3"
    changed.createdAt = now.addingTimeInterval(-1)
    try check(try !corpus.capture(source,record:changed,now:now),"retrying-a-preexisting-private-record-cannot-enter-the-public-corpus")
    changed.createdAt = now
    try check(try !corpus.capture(source,record:changed,now:now.addingTimeInterval(1200)),"public-collection-expires-without-changing-ordinary-retention")
    for _ in 0..<5 { record.id = UUID().uuidString; _ = try corpus.capture(source,record:record,now:now) }
    record.id = UUID().uuidString
    try check(try !corpus.capture(source,record:record,now:now),"public-corpus-hard-limit-is-six-recordings")
    let loaded = try PublicASRCorpus.load(corpus.directory)
    try check(loaded.samples.count == 6 && loaded.samples.allSatisfy{!$0.referenceConfirmed && $0.reference == nil},"references-are-never-invented-from-the-test-script")
    try check(try Data(contentsOf:source) == original,"sampling-never-mutates-or-removes-the-original-recording")
    let directoryMode = try fm.attributesOfItem(atPath:corpus.directory.path)[.posixPermissions] as? NSNumber
    let manifestMode = try fm.attributesOfItem(atPath:corpus.directory.appendingPathComponent("manifest.json").path)[.posixPermissions] as? NSNumber
    try check(directoryMode?.intValue == 0o700 && manifestMode?.intValue == 0o600,"public-corpus-directory-and-manifest-are-private")
    let firstAudio = corpus.directory.appendingPathComponent(loaded.samples[0].file)
    let audioMode = try fm.attributesOfItem(atPath:firstAudio.path)[.posixPermissions] as? NSNumber
    try check(audioMode?.intValue == 0o600,"public-audio-copy-is-private")
    try Data("tampered public fixture".utf8).write(to:firstAudio)
    var rejected = false
    do { _ = try PublicASRCorpus.load(corpus.directory) } catch { rejected = true }
    try check(rejected,"replay-rejects-audio-content-hash-mismatch-before-recognition")
    try original.write(to:firstAudio)
    let manifestURL = corpus.directory.appendingPathComponent("manifest.json"), savedManifest = try Data(contentsOf:manifestURL)
    var hostile = loaded; hostile.samples[0] = hostile.samples[1]
    try JSONEncoder().encode(hostile).write(to:manifestURL)
    rejected = false; do { _ = try PublicASRCorpus.load(corpus.directory) } catch { rejected = true }
    try check(rejected,"replay-rejects-duplicate-record-and-file-identities")
    try savedManifest.write(to:manifestURL)
    try fm.removeItem(at:firstAudio); try fm.createSymbolicLink(at:firstAudio,withDestinationURL:source)
    rejected = false; do { _ = try PublicASRCorpus.load(corpus.directory) } catch { rejected = true }
    try check(rejected,"replay-rejects-symlinked-audio-even-when-its-content-matches")
    // The replacement harness is gesture-bound, not a time-window collector.
    let pairRoot = root.appendingPathComponent("PublicASR-Pair-"+UUID().uuidString,isDirectory:true)
    let pair = try PublicASRPairProbe(directory:pairRoot,now:now)
    let stalePair = try PublicASRPairProbe(directory:pairRoot,now:now)
    let firstID = UUID().uuidString, secondID = UUID().uuidString
    try check(try !pair.reserve(id:firstID,source:"shortcut",now:now),"ordinary-dictation-cannot-spend-public-pair-quota")
    try check(try !pair.reserve(id:firstID,source:"web_button",now:now),"ordinary-button-cannot-spend-public-pair-quota")
    try check(try !pair.reserve(id:"not-an-id",source:PublicASRPairProbe.source,now:now),"public-pair-rejects-invalid-record-identity")
    try check(try !pair.reserve(id:firstID,source:PublicASRPairProbe.source,now:now.addingTimeInterval(1200)),"public-pair-expiry-cannot-be-extended-by-waiting")
    try check(try pair.reserve(id:firstID,source:PublicASRPairProbe.source,now:now),"public-pair-explicit-gesture-reserves-one-record")
    try check(try !stalePair.reserve(id:firstID,source:PublicASRPairProbe.source,now:now),"stale-public-pair-process-cannot-reserve-the-same-record")
    var pairedRecord = record; pairedRecord.id = firstID; pairedRecord.startSource = "shortcut"
    let pairedSource = root.appendingPathComponent(firstID+".wav"); try original.write(to:pairedSource)
    try check(try !pair.capture(pairedSource,record:pairedRecord),"reserved-id-with-ordinary-source-still-cannot-be-copied")
    pairedRecord.startSource = PublicASRPairProbe.source
    try check(try pair.capture(pairedSource,record:pairedRecord),"only-explicit-reserved-public-record-is-copied")
    try check(try !pair.capture(pairedSource,record:pairedRecord),"public-pair-cannot-duplicate-a-copied-record")
    try check(try stalePair.reserve(id:secondID,source:PublicASRPairProbe.source,now:now),"second-explicit-public-gesture-spends-last-persisted-slot")
    let restartedPair = try PublicASRPairProbe(directory:pairRoot,now:now)
    try check(try !restartedPair.reserve(id:UUID().uuidString,source:PublicASRPairProbe.source,now:now),"restart-cannot-renew-two-public-pair-slots")
    try check(try !pair.reserve(id:UUID().uuidString,source:PublicASRPairProbe.source,now:now),"stale-process-cannot-exceed-persisted-public-pair-limit")
    let tooLong = root.appendingPathComponent(secondID+".wav")
    let longBuffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:336000)!
    longBuffer.frameLength = 336000
    for i in 0..<336000 { longBuffer.floatChannelData![0][i] = 0 }
    do { let file = try AVAudioFile(forWriting:tooLong,settings:format.settings); try file.write(from:longBuffer) }
    var longRecord = pairedRecord; longRecord.id = secondID
    var longRejected = false
    do { longRejected = try !pair.capture(tooLong,record:longRecord) } catch { longRejected = true }
    try check(longRejected && !fm.fileExists(atPath:pairRoot.appendingPathComponent(secondID+".wav").path),"public-pair-never-copies-a-clip-longer-than-twenty-seconds")
    var unreserved = pairedRecord; unreserved.id = UUID().uuidString
    try check(try !pair.capture(pairedSource,record:unreserved),"unreserved-public-record-cannot-enter-pair-corpus")
    let pairManifest = try JSONDecoder().decode(PublicASRPairProbe.Ledger.self,from:Data(contentsOf:pairRoot.appendingPathComponent("pair-manifest.json")))
    try check(pairManifest.reserved.count == 2 && pairManifest.samples.count == 1 && pairManifest.samples[0].reference == nil && !pairManifest.samples[0].referenceConfirmed,"public-pair-does-not-promote-script-to-confirmed-reference")
    try check(try Data(contentsOf:pairedSource) == original,"public-pair-does-not-change-original-wave-or-retention")
    let pairFileMode = try fm.attributesOfItem(atPath:pairRoot.appendingPathComponent(firstID+".wav").path)[.posixPermissions] as? NSNumber
    try check(pairFileMode?.intValue == 0o600,"public-pair-audio-copy-remains-private")
    try fm.moveItem(at:pairRoot.appendingPathComponent("pair-manifest.json"),to:pairRoot.appendingPathComponent("saved-manifest.json"))
    rejected = false; do { _ = try PublicASRPairProbe(directory:pairRoot,now:now) } catch { rejected = true }
    try check(rejected,"missing-pair-ledger-fails-closed-instead-of-resetting-quota")
    // Separate explicit authorization: two source-48k / ASR-16k pairs, saved
    // before inference so a later ASR error cannot silently discard evidence.
    let sourceRoot = root.appendingPathComponent("PublicASR-Pair-"+UUID().uuidString,isDirectory:true)
    let sourcePair = try PublicASRPairProbe(directory:sourceRoot,now:now,retainsOriginal:true)
    let sourceID = UUID().uuidString
    try check(try !sourcePair.reserve(id:sourceID,source:"shortcut",now:now) && !sourcePair.reserve(id:sourceID,source:PublicASRPairProbe.source,now:now),"raw-pair-cannot-be-reserved-by-ordinary-or-old-wave-only-source")
    try check(try sourcePair.reserve(id:sourceID,source:PublicASRPairProbe.originalSource,now:now),"raw-pair-requires-its-own-explicit-source-and-persisted-quota")
    let caf = root.appendingPathComponent(sourceID+".caf"), converted = root.appendingPathComponent(sourceID+".wav")
    let rawFormat = AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
    let rawBuffer = AVAudioPCMBuffer(pcmFormat:rawFormat,frameCapacity:48000)!;rawBuffer.frameLength = 48000
    for i in 0..<48000 {rawBuffer.floatChannelData![0][i]=Float(sin(Double(i)*2 * .pi * 440/48000)*0.1)}
    do {let file=try AVAudioFile(forWriting:caf,settings:rawFormat.settings);try file.write(from:rawBuffer)}
    try Recorder.convert(source:caf,output:converted,expectedSourceFrames:48000)
    var pending=VoiceRecord();pending.id=sourceID;pending.startSource=PublicASRPairProbe.originalSource
    try check(try !sourcePair.capture(converted,record:pending) && !fm.fileExists(atPath:sourceRoot.appendingPathComponent(sourceID+".wav").path),"raw-pair-without-matching-original-creates-no-copy")
    pending.startSource="shortcut"
    try check(try !sourcePair.capture(converted,original:caf,record:pending),"ordinary-record-cannot-use-an-already-reserved-raw-pair-slot")
    pending.startSource=PublicASRPairProbe.originalSource
    let orphan=sourceRoot.appendingPathComponent(sourceID+".wav");try Data("owned orphan fixture".utf8).write(to:orphan)
    var orphanRejected=false
    do {_ = try sourcePair.capture(converted,original:caf,record:pending)} catch is ZiError {orphanRejected=true}
    try check(orphanRejected && !fm.fileExists(atPath:sourceRoot.appendingPathComponent(sourceID+".caf").path) && (try Data(contentsOf:orphan))==Data("owned orphan fixture".utf8),"raw-pair-existing-target-fails-before-copying-either-file-and-preserves-orphan")
    try fm.removeItem(at:orphan)
    try check(try sourcePair.capture(converted,original:caf,record:pending),"raw-pair-stores-real-original-and-converted-wave-before-asr-success")
    let rawManifest=sourceRoot.appendingPathComponent("pair-manifest.json")
    let preASR=try JSONDecoder().decode(PublicASRPairProbe.Ledger.self,from:Data(contentsOf:rawManifest))
    try check(preASR.schema==2 && preASR.samples.count==1 && preASR.originals?.count==1 && preASR.samples[0].asrRun==nil && preASR.samples[0].rawText.isEmpty && !preASR.samples[0].referenceConfirmed,"raw-pair-pre-asr-ledger-is-explicitly-untranscribed-and-unconfirmed")
    let storedCAF=sourceRoot.appendingPathComponent(sourceID+".caf"),storedWAV=sourceRoot.appendingPathComponent(sourceID+".wav")
    try check(try Data(contentsOf:storedCAF)==Data(contentsOf:caf) && Data(contentsOf:storedWAV)==Data(contentsOf:converted),"raw-pair-preserves-both-files-exactly-without-resampling-or-correction")
    try check(try PublicASRCorpus.digest(Data(contentsOf:storedCAF))==preASR.originals?[0].sha256 && PublicASRCorpus.digest(Data(contentsOf:storedWAV))==preASR.samples[0].sha256,"raw-pair-records-independent-source-and-converted-sha256")
    pending.rawText="实际识别，不要转账。";pending.asrRun=record.asrRun
    try check(try sourcePair.updateASR(pending) && !sourcePair.updateASR(pending),"raw-pair-adds-actual-asr-metadata-only-once-without-new-audio-or-reference")
    let postASR=try JSONDecoder().decode(PublicASRPairProbe.Ledger.self,from:Data(contentsOf:rawManifest))
    try check(postASR.samples[0].rawText==pending.rawText && postASR.samples[0].reference==nil && !postASR.samples[0].referenceConfirmed,"raw-pair-actual-asr-text-never-becomes-ground-truth")
    var wrongMode=false
    do {_ = try PublicASRPairProbe(directory:sourceRoot,now:now)}catch{wrongMode=true}
    try check(wrongMode,"raw-pair-ledger-cannot-be-reopened-as-wave-only-or-lose-its-retention-scope")
    let rawRestart=try PublicASRPairProbe(directory:sourceRoot,now:now,retainsOriginal:true)
    try check(try rawRestart.reserve(id:UUID().uuidString,source:PublicASRPairProbe.originalSource,now:now) && !sourcePair.reserve(id:UUID().uuidString,source:PublicASRPairProbe.originalSource,now:now),"raw-pair-restart-and-stale-process-share-exactly-two-persisted-slots")
    for file in [storedCAF,storedWAV,rawManifest] {
        try check((try fm.attributesOfItem(atPath:file.path)[.posixPermissions] as? NSNumber)?.intValue==0o600,"raw-pair-\(file.pathExtension)-copy-and-manifest-remain-private")
    }
    return passed
}
