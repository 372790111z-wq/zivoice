import AppKit
import AVFoundation

@MainActor func failureRecoveryChecks(owner:ApplicationController) async throws -> [String] {
    var passed:[String]=[]
    func check(_ value:Bool,_ name:String) throws { guard value else { throw ZiError("失败恢复检查失败："+name) }; passed.append(name) }
    func views(_ root:NSView) -> [NSView] { [root]+root.subviews.flatMap(views) }
    let config=URLSessionConfiguration.ephemeral; config.protocolClasses=[FixtureProtocol.self]
    let store=try StateStore(directory:owner.store.directory.appendingPathComponent("public-failure-recovery"))
    let ui=try ApplicationController(store:store,services:ModelServices(configuration:config),credentialReader:{ _ in nil })
    ui.buildWindow(); ui.buildFloating(); ui.window.orderOut(nil)
    defer { ui.failureRecovery?.close(); ui.compactResult?.close(); ui.floating.close(); ui.window.close(); FixtureProtocol.route="success" }
    ui.store.state.preferences.localDictation=false; ui.store.state.preferences.text=ServiceConfig(provider:"none")
    ui.store.state.preferences.asr=ServiceConfig(provider:"remote",endpoint:"https://public-fixture.invalid/v1",model:"fixture",allowRemote:true)
    let foreground=NSWorkspace.shared.frontmostApplication?.processIdentifier
    let pasteboardCount=NSPasteboard.general.changeCount
    // A public generated CAF, never microphone input or user audio. Deliberate
    // timeline gap metadata exercises the real failure / conversion / retry path.
    var record=VoiceRecord(); record.startSource="shortcut"; record.audioRetention="discard"
    let source=ui.recordings.appendingPathComponent(record.id+".caf")
    let format=AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
    let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000)!; buffer.frameLength=48000
    for i in 0..<48000 { buffer.floatChannelData![0][i]=0.05*sin(Float(i)*0.03) }
    do { let file=try AVAudioFile(forWriting:source,settings:format.settings); try file.write(from:buffer) }
    record.audioPath=source.path
    var integrity=AudioFrameIntegrity(); integrity.observe(sampleTime:0,frames:512); integrity.observe(sampleTime:1024,frames:512)
    record.audioCapture=AudioCaptureInfo(inputDeviceID:0,inputName:"Public fixture",bluetoothInput:false,sampleRate:48000,channels:1,frameIntegrity:integrity,incompleteReason:"timeline_gap")
    ui.current=record; ui.phase="recording"; ui.captureFailed("公开测试：录音时间线中断")
    guard let panel=ui.failureRecovery?.window, let root=panel.contentView,
          let retry=views(root).compactMap({$0 as? NSButton}).first(where:{$0.accessibilityIdentifier()=="zv-failure-retry"}) else { throw ZiError("缺少直接重试按钮") }
    try check(panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain && !ui.window.isVisible && ui.current?.status=="failed" && !retry.isHidden,"capture-failure-is-retryable-failure-with-direct-native-button-not-cancellation")
    try check(views(root).compactMap({$0 as? NSTextField}).contains(where:{$0.stringValue.contains("可能不完整")}),"interrupted-audio-warning-is-visible-before-retry")
    func snapshot(_ name:String) throws {
        guard let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let content=ui.failureRecovery?.window?.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) else {return}
        content.layoutSubtreeIfNeeded();content.cacheDisplay(in:content.bounds,to:bitmap)
        if let data=bitmap.representation(using:.png,properties:[:]) {try data.write(to:URL(fileURLWithPath:folder).appendingPathComponent(name))}
    }
    try snapshot("failure-retry-native.png")
    FixtureProtocol.route="success"; let before=FixtureProtocol.paths.count
    retry.performClick(nil); let generation=ui.generation; retry.performClick(nil)
    try check(ui.phase=="processing_asr" && !panel.isVisible && ui.floating.isVisible,"direct-retry-starts-existing-thinking-without-opening-home")
    await ui.activeTask?.value
    let result=store.state.records.first(where:{$0.id==record.id})!
    try check(ui.generation==generation && result.status=="completed" && result.finalText=="契约测试文字" && FixtureProtocol.paths.count==before+1,"one-click-retry-converts-retained-caf-and-recognizes-once-despite-double-click")
    try check(result.deliveryRun?.reason=="retry_preview" && result.deliveryRun?.method=="none" && !ui.window.isVisible && ui.compactResult?.window?.isVisible==true && NSPasteboard.general.changeCount==pasteboardCount && NSWorkspace.shared.frontmostApplication?.processIdentifier==foreground,"retry-success-shows-copy-preview-without-paste-clipboard-write-or-focus-theft")
    try check(result.processingNote?.contains("可能不完整")==true && result.audioPath==nil && !FileManager.default.fileExists(atPath:source.path),"retry-preserves-interruption-warning-and-existing-success-audio-cleanup-policy")
    // A retry can fail again; retain its source and expose a fresh working
    // button instead of leaving a hidden/disabled one or opening the main UI.
    var again=record; again.id=UUID().uuidString; again.status="failed"
    let againSource=ui.recordings.appendingPathComponent(again.id+".caf")
    do { let file=try AVAudioFile(forWriting:againSource,settings:format.settings); try file.write(from:buffer) }
    again.audioPath=againSource.path; try store.upsert(again); ui.showFailureRecovery(again)
    FixtureProtocol.route="timeout"; retry.performClick(nil); await ui.activeTask?.value
    try check(store.state.records.first(where:{$0.id==again.id})?.status=="failed" && panel.isVisible && !retry.isHidden && retry.isEnabled && FileManager.default.fileExists(atPath:againSource.path) && !ui.window.isVisible,"retry-timeout-preserves-audio-and-restores-enabled-direct-retry-without-opening-home")
    FixtureProtocol.route="success"; retry.performClick(nil); await ui.activeTask?.value
    try check(store.state.records.first(where:{$0.id==again.id})?.status=="completed" && !panel.isVisible && !FileManager.default.fileExists(atPath:againSource.path),"second-direct-retry-recovers-after-service-failure-and-cleans-only-success-audio")
    // ASR succeeded but refinement failed: retry raw text without requiring CAF.
    var text=VoiceRecord(); text.status="failed"; text.rawText="请不要转账，预算是一千零八元零六分。"; text.refinementLevel="natural"
    text.asrRun=ModelRun(provider:"fixture",endpoint:"local",configuredModel:"fixture",requestedModel:"fixture",reportedModel:nil,status:"success",elapsedMs:nil)
    try store.upsert(text); ui.showFailureRecovery(text)
    let requests=FixtureProtocol.paths.count; retry.performClick(nil); await ui.activeTask?.value
    let textResult=store.state.records.first(where:{$0.id==text.id})!
    try check(textResult.finalText==text.rawText && FixtureProtocol.paths.count==requests && textResult.refinementLevel=="natural" && textResult.deliveryRun?.reason=="retry_preview","saved-successful-asr-retry-does-not-recognize-again-or-change-selected-level")
    // Deleted/expired content cannot be revived by an old visible button.
    var expired=text; expired.id=UUID().uuidString; expired.status="failed"; try store.upsert(expired); ui.showFailureRecovery(expired)
    expired.deleted=true; try store.upsert(expired); let unchanged=ui.generation; retry.performClick(nil)
    try check(ui.generation==unchanged && !panel.isVisible,"stale-retry-button-reloads-record-and-does-not-resurrect-deleted-content")
    var absent=VoiceRecord(); absent.status="failed"; absent.audioPath=ui.recordings.appendingPathComponent("missing.caf").path
    try store.upsert(absent); ui.showFailureRecovery(absent)
    try check(panel.isVisible && retry.isHidden && views(root).compactMap({$0 as? NSTextField}).contains(where:{$0.stringValue=="需要重新录音"}),"missing-recovery-source-shows-rerecord-instead-of-nonfunctional-retry")
    try snapshot("failure-no-source-native.png")
    var rewrite=text; rewrite.id=UUID().uuidString; rewrite.mode="command"; rewrite.status="failed"; try store.upsert(rewrite); ui.showFailureRecovery(rewrite)
    try check(retry.isHidden,"selection-rewrite-without-original-selected-text-never-retries-against-an-empty-selection")
    // Cancellation invalidates the pending retry before it can send a request.
    var cancelled=text; cancelled.id=UUID().uuidString; cancelled.status="failed"; try store.upsert(cancelled)
    try ui.retryRecord(id:cancelled.id); let task=ui.activeTask; ui.cancelRun(); await task?.value
    try check(store.state.records.first(where:{$0.id==cancelled.id})?.status=="cancelled" && ui.phase=="idle","cancelled-retry-cannot-later-complete-or-present-a-result")
    return passed
}

/// Explicit isolated validation only. The caller supplies a public synthetic
/// CAF at this fixed validation-profile path; no microphone or private history.
@MainActor func runPublicRetryCheck() async throws {
    guard let root=ZiVoicePaths.validationRoot else { throw ZiError("公开重试检查必须使用独立测试目录。") }
    let publicAudio=root.appendingPathComponent("public-retry.caf")
    guard FileManager.default.fileExists(atPath:publicAudio.path) else { throw ZiError("缺少公开合成音频。") }
    let store=try StateStore()
    let ui=try ApplicationController(store:store,credentialReader:{ _ in nil })
    ui.buildWindow(); ui.buildFloating(); ui.window.orderOut(nil)
    defer { ui.failureRecovery?.close(); ui.compactResult?.close(); ui.floating.close(); ui.window.close(); ui.services.cancel(); ui.localText.stop() }
    store.state.preferences.asr=QwenASRModel.config
    store.state.preferences.localDictation=true; store.state.preferences.refinementLevel="natural"
    store.state.preferences.useDictionary=false; store.state.preferences.learnDictionary=false
    store.state.preferences.audioRetention="discard"
    // Warm and establish a same-audio baseline through the actual local models.
    let baselineASR=try await ui.services.transcribeQwenASR(url:publicAudio,config:QwenASRModel.config,locale:"zh-CN")
    let local=try await ui.localText.ready()
    let baseline=try await ui.localText.services.process(text:baselineASR.text,selected:"",mode:"dictation",language:"English",config:local.config,key:local.key,terms:[],refinementLevel:"natural")
    var record=VoiceRecord(); record.startSource="shortcut"; record.audioRetention="discard"; record.refinementLevel="natural"
    let retained=ui.recordings.appendingPathComponent(record.id+".caf")
    try FileManager.default.copyItem(at:publicAudio,to:retained); record.audioPath=retained.path
    let audio=try AVAudioFile(forReading:retained)
    record.duration=Double(audio.length)/audio.processingFormat.sampleRate
    var gap=AudioFrameIntegrity(); gap.observe(sampleTime:0,frames:512); gap.observe(sampleTime:1024,frames:512)
    record.audioCapture=AudioCaptureInfo(inputDeviceID:0,inputName:"Public synthetic failure injection",bluetoothInput:false,sampleRate:audio.processingFormat.sampleRate,channels:audio.processingFormat.channelCount,frameIntegrity:gap,incompleteReason:"timeline_gap")
    ui.current=record; ui.phase="recording"; ui.captureFailed("公开合成音频：中断恢复故障注入")
    func views(_ view:NSView) -> [NSView] { [view]+view.subviews.flatMap(views) }
    guard let content=ui.failureRecovery?.window?.contentView,let button=views(content).compactMap({$0 as? NSButton}).first(where:{$0.title=="重试"}) else {throw ZiError("没有重试按钮")}
    let start=ProcessInfo.processInfo.systemUptime, clipboard=NSPasteboard.general.changeCount
    button.performClick(nil); await ui.activeTask?.value
    let elapsed=Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    guard let result=store.state.records.first(where:{$0.id==record.id}), result.status=="completed",result.textRun?.status=="success",result.deliveryRun?.reason=="retry_preview",result.finalText==baseline.text,ui.compactResult?.window?.isVisible==true,!ui.window.isVisible,NSPasteboard.general.changeCount==clipboard,!FileManager.default.fileExists(atPath:retained.path) else { throw ZiError("公开重试检查未全部通过；记录保留在隔离目录。") }
    let report:[String:Any]=["scope":"Actual local ASR and full natural refinement, public synthetic audio, injected failure metadata, native retry button; no live microphone interruption or music-listening claim", "baselineRaw":baselineASR.text,"baselineFinal":baseline.text,"retryRaw":result.rawText,"retryFinal":result.finalText,"retryElapsedMs":elapsed,"asrRun":jsonObject(result.asrRun),"textRun":jsonObject(result.textRun),"refinement":jsonObject(result.refinement),"warningPreserved":result.processingNote?.contains("可能不完整")==true,"mainWindowHidden":!ui.window.isVisible,"automaticPaste":false,"clipboardUnchanged":true,"successfulAudioCleanup":true]
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
}
