import AppKit
import ServiceManagement
import WebKit

@MainActor func settingsIntegrationTests() throws -> [String] {
    var passed: [String] = []
    func check(_ ok: Bool, _ name: String) throws { guard ok else { throw ZiError("设置断言失败：" + name) }; passed.append(name) }
    let home = URL(fileURLWithPath:"/Users/fixture")
    try check(LoginItemController.installed(URL(fileURLWithPath:"/Applications/ZiVoice.app"),home:home),"login-stable-system-applications-path")
    try check(LoginItemController.installed(home.appendingPathComponent("Applications/ZiVoice.app"),home:home),"login-stable-user-applications-path")
    try check(!LoginItemController.installed(URL(fileURLWithPath:"/Volumes/Test/Applications/ZiVoice.app"),home:home) && !LoginItemController.installed(home.appendingPathComponent("Projects/build/ZiVoice.app"),home:home),"login-dmg-and-development-paths-blocked")
    var status: SMAppService.Status = .notRegistered, operations = 0
    let login = LoginItemController(bundleURL:URL(fileURLWithPath:"/Applications/ZiVoice.app"),home:home,readStatus:{status},register:{operations += 1;status = .requiresApproval},unregister:{operations += 1;status = .notRegistered})
    _ = login.snapshot; try check(operations == 0,"login-reading-never-registers")
    try login.setEnabled(true); try check(login.snapshot.status == "requires_approval","login-register-return-is-not-enabled-state")
    status = .enabled; try check(login.snapshot.status == "enabled","login-state-follows-system-readback")
    status = .requiresApproval; try check(login.snapshot.status == "requires_approval","login-revocation-is-not-cached-enabled")
    try login.setEnabled(false); try check(login.snapshot.status == "not_registered" && operations == 2,"login-disable-reads-unregistered-state")
    let dev = LoginItemController(bundleURL:home.appendingPathComponent("build/ZiVoice.app"),home:home,readStatus:{.notRegistered},register:{operations += 1},unregister:{operations += 1})
    do { try dev.setEnabled(true); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("login-developer-path-cannot-mutate-system") }
    try check(operations == 2,"login-ineligible-does-not-call-system-registration")
    let failing = LoginItemController(bundleURL:URL(fileURLWithPath:"/Applications/ZiVoice.app"),home:home,readStatus:{.notRegistered},register:{throw ZiError("fixture")})
    do { try failing.setEnabled(true); throw NSError(domain:"assert",code:1) } catch is ZiError { try check(failing.snapshot.error != nil && failing.snapshot.status == "not_registered","login-failure-keeps-real-state-with-error") }
    let event = NSAppleEventDescriptor(eventClass:AEEventClass(kCoreEventClass),eventID:AEEventID(kAEOpenApplication),targetDescriptor:nil,returnID:AEReturnID(kAutoGenerateReturnID),transactionID:AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(enumCode:keyAELaunchedAsLogInItem),forKeyword:keyAEPropData)
    try check(LoginItemController.backgroundLaunch(event:event) && !LoginItemController.backgroundLaunch(event:nil),"login-launch-classification-does-not-hide-normal-launch")
    var record = VoiceRecord(); record.status = "completed"; record.rawText = "识别原文"; record.finalText = " 预算一千零八元零六分。\n请不要转账。 "
    let board = NSPasteboard(name:NSPasteboard.Name("ZiVoice-fixture-"+UUID().uuidString))
    defer { board.releaseGlobally() }
    let source = try HistoryCopy.write(record,to:board)
    try check(source == "final" && board.string(forType:.string) == record.finalText,"copy-native-pasteboard-complete-final-including-whitespace-and-newlines")
    record.finalText = ""; try check(try HistoryCopy.write(record,to:board) == "raw" && board.string(forType:.string) == record.rawText,"copy-native-pasteboard-raw-fallback-explicit")
    for mode in ["deleted","processing","empty"] {
        var invalid = record
        if mode == "deleted" { invalid.deleted = true }
        if mode == "processing" { invalid.status = "processing_text" }
        if mode == "empty" { invalid.rawText = " \n" }
        do { _ = try HistoryCopy.write(invalid,to:board); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("copy-rejects-"+mode+"-without-changing-pasteboard") }
        try check(board.string(forType:.string) == record.rawText,"copy-invalid-"+mode+"-preserves-clipboard")
    }
    var muted: Bool? = false, writes: [Bool] = [], observed: (() -> Void)?, stopped = 0
    let mute = OutputMuteLease(read:{_ in muted},write:{_,value in muted=value;writes.append(value);return true},observe:{_,changed in observed=changed;return {stopped += 1}})
    try check(writes.isEmpty && observed == nil,"default-mute-lease-has-no-hardware-effects")
    mute.begin(deviceID:42); observed?();try check(mute.result.status == "muted" && writes == [true],"optional-mute-only-after-confirmed-write")
    mute.end();try check(writes == [true,false] && mute.result.status == "restored" && stopped == 1,"optional-mute-restores-owned-state")
    writes=[]; muted=true;mute.begin(deviceID:42);mute.end();try check(writes.isEmpty && mute.result.status == "already_muted","optional-mute-never-unmutes-preexisting-user-mute")
    muted=false;mute.begin(deviceID:42);observed?();muted=false;observed?();muted=true;observed?();mute.end()
    try check(writes == [true] && muted == true && mute.result.status == "user_changed","optional-mute-user-off-on-revokes-ownership")
    let unsupported = OutputMuteLease(read:{_ in false},write:{_,_ in false},observe:{_,_ in {}})
    unsupported.begin(deviceID:9);unsupported.end();try check(unsupported.result.status == "unsupported","optional-mute-refusal-never-reports-success")
    let unobserved = OutputMuteLease(read:{_ in false},write:{_,_ in writes.append(true);return true},observe:{_,_ in nil})
    writes=[];unobserved.begin(deviceID:9);try check(writes.isEmpty && unobserved.result.status == "unsupported","optional-mute-without-user-change-observation-never-writes")
    var credentials = ["text":"old-key"], reads = 0
    try SettingsCredentialTransaction.perform(keys:[:],read:{_ in reads += 1;return nil},write:{_,_ in},remove:{_ in},commit:{})
    try check(reads == 0,"preferences-with-empty-key-inputs-never-read-keychain")
    do {
        try SettingsCredentialTransaction.perform(keys:["text":"new-key","asr":"new-asr"],read:{credentials[$0]},write:{credentials[$0]=$1},remove:{credentials.removeValue(forKey:$0)},commit:{throw ZiError("fixture disk failure")})
        throw NSError(domain:"assert",code:1)
    } catch is ZiError { try check(credentials == ["text":"old-key"],"failed-preference-commit-restores-old-key-and-removes-only-new-transaction-item") }
    do {
        try SettingsCredentialTransaction.perform(keys:["text":"new-key"],read:{_ in throw ZiError("fixture locked")},write:{credentials[$0]=$1},remove:{_ in},commit:{throw NSError(domain:"must-not-commit",code:1)})
        throw NSError(domain:"assert",code:1)
    } catch is ZiError { try check(credentials == ["text":"old-key"],"denied-keychain-read-does-not-start-settings-transaction") }
    var commits = 0
    try SettingsCredentialTransaction.perform(keys:["text":"new-key"],read:{credentials[$0]},write:{credentials[$0]=$1},remove:{_ in},commit:{commits += 1})
    try check(commits == 1 && credentials["text"] == "new-key","credential-transaction-commits-once-after-valid-key-write")
    return passed
}

@MainActor func settingsPageChecks(_ web: WKWebView) async throws -> [String] {
    var passed: [String] = []
    func check(_ code: String, _ name: String) async throws {
        guard (try await web.evaluateJavaScript(code)) as? Bool == true else { throw ZiError("设置页面断言失败："+name) }
        passed.append(name)
    }
    _ = try await web.evaluateJavaScript("editing=false;settingsOpen('模型与服务')")
    try await check("document.querySelectorAll('[data-purpose]').length===3&&document.querySelector('[data-purpose=refinement] [data-annotation-id=zv-refinement-levels]')!==null&&document.querySelectorAll('#saveSettings,#settingsCancel,#refinementDiscard').length===0", "model-three-purposes-no-manual-save")
    try await check("document.querySelectorAll('#smartDictation').length===1&&document.querySelectorAll('input[name=refinementLevel]').length===0", "model-layout-single-smart-toggle")
    _ = try await web.evaluateJavaScript("document.querySelector('#asrProvider').value='remote';document.querySelector('#asrProvider').dispatchEvent(new Event('change'));document.querySelector('#asrEndpoint').value='https://example.invalid/v1';document.querySelector('#asrModel').value='fixture-one';document.querySelector('#asrConsent').checked=true;document.querySelector('#asrModel').value='fixture-two';document.querySelector('#asrModel').dispatchEvent(new Event('input'))")
    try await check("!document.querySelector('#asrConsent').checked&&editing", "model-identity-change-revokes-draft-remote-consent")
    func waitSaved() async throws {
        for _ in 0..<150 {
            if try await web.evaluateJavaScript("!settingsSaving") as? Bool == true { return }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw ZiError("设置未完成")
    }
    _ = try await web.evaluateJavaScript("""
        document.querySelector('[data-settings-tab=设置]').click()
        const savedTheme=state.preferences.theme
        const otherTheme=savedTheme==='light'?'dark':'light'
        const themeField=document.querySelector('#theme')
        themeField.value=otherTheme;themeField.dispatchEvent(new Event('change'))
        document.querySelector('[data-settings-tab=模型与服务]').click()
        """)
    try await waitSaved()
    try await check("state.preferences.theme===otherTheme && document.querySelector('#asrModel').value==='fixture-two' && state.preferences.asr.model!=='fixture-two'", "theme-saved-independently-from-incomplete-model")
    _ = try await web.evaluateJavaScript("close('#settingsModal');settingsOpen('设置')")
    try await check("!editing&&document.querySelector('#theme').value===otherTheme", "general-navigation-shows-saved-value")
    _ = try await web.evaluateJavaScript("""
        const restoreTheme=document.querySelector('#theme')
        for(const value of [savedTheme,otherTheme,savedTheme]){
          restoreTheme.value=value;restoreTheme.dispatchEvent(new Event('change'))
        }
        """)
    try await waitSaved()
    try await check("state.preferences.theme===savedTheme && document.querySelector('#theme').value===savedTheme","rapid-saves-last-value-wins")
    _ = try await web.evaluateJavaScript("document.querySelector('#theme').add(new Option('Invalid','invalid'));document.querySelector('#theme').value='invalid';document.querySelector('#theme').dispatchEvent(new Event('change'))")
    try await waitSaved()
    try await check("!document.querySelector('#settingsError').hidden && state.preferences.theme===savedTheme && document.querySelector('#theme').value===savedTheme","invalid-autosave-rolls-back")
    try await check("state.loginItem.eligible||document.querySelector('[data-login-enable]').disabled", "development-login-path-is-not-presented-as-actionable")
    _ = try await web.evaluateJavaScript("state.phase='processing_text';refreshRefinementLock()")
    try await check("document.querySelector('#theme').disabled&&document.querySelector('#translationMode').disabled", "general-settings-lock-during-task")
    _ = try await web.evaluateJavaScript("state.phase='idle';refreshRefinementLock();editing=false;navigate('history');state.records=[{id:'public-copy-final',deleted:false,createdAt:new Date().toISOString(),mode:'dictation',status:'completed',delivery:'unconfirmed',duration:1,rawText:'识别原文',finalText:'请不要转账。'},{id:'public-copy-raw',deleted:false,createdAt:new Date().toISOString(),mode:'dictation',status:'failed',duration:1,rawText:'保留原文',finalText:''},{id:'public-copy-empty',deleted:false,createdAt:new Date().toISOString(),mode:'dictation',status:'failed',duration:1,rawText:'',finalText:''}];document.querySelector('#historySearch').value='';document.querySelector('#showDeleted').checked=false;renderHistory()")
    try await check("document.querySelectorAll('.history-copy').length===3&&document.querySelector('.history-copy[data-copy=public-copy-raw]').getAttribute('aria-label')==='复制原文'&&document.querySelector('.history-copy[data-copy=public-copy-raw] svg')!==null&&document.querySelector('.history-copy[data-copy=public-copy-raw]').textContent===''&&document.querySelector('.history-copy[data-copy=public-copy-empty]').disabled", "history-copy-icon-with-accessible-raw-label-and-disabled-empty-branch")
    _ = try await web.evaluateJavaScript("state.retryableRecordIDs=['public-copy-empty'];renderHistory()")
    try await check("document.querySelectorAll('.history-retry').length===1&&document.querySelector('.history-meta>.history-retry[data-retry=public-copy-empty]:enabled svg')!==null&&document.querySelector('.record-menu [data-retry]')===null", "history-retry-is-direct-and-only-for-native-confirmed-recovery-source")
    _ = try await web.evaluateJavaScript("historyRetryPending='public-copy-empty';renderHistory()")
    try await check("document.querySelector('.history-retry:disabled')!==null&&document.querySelector('[data-history-id=public-copy-empty] .record-status').textContent==='正在重试'", "history-retry-pending-prevents-double-click-and-shows-progress")
    _ = try await web.evaluateJavaScript("historyRetryPending=null;state.retryableRecordIDs=[];renderHistory()")
    try await check("document.querySelector('[data-history-id=public-copy-final]').textContent.includes('未能核验')&&!document.querySelector('[data-history-id=public-copy-final]').textContent.includes('已输入')", "history-completed-processing-never-means-confirmed-delivery")
    _ = try await web.evaluateJavaScript("document.querySelector('#historySearch').value='不要转账';renderHistory()")
    try await check("document.querySelectorAll('.history-copy').length===1&&document.querySelector('.history-copy').dataset.copy==='public-copy-final'", "history-filter-preserves-stable-copy-record-identity")
    return passed
}

@MainActor func backgroundSetupCheck(root: URL) async throws -> [String] {
    let store = try StateStore(directory:root)
    store.state.needsAutomaticLocalSetup = true
    try store.save()
    let owner = try ApplicationController(store:store)
    let setup = FirstRunSetup(owner:owner)
    setup.startExistingOnly()
    defer { setup.stop() }
    for _ in 0..<500 {
        if setup.phase == "error" { break }
        try await Task.sleep(nanoseconds:20_000_000)
    }
    guard setup.phase == "error", !setup.modelsReady, owner.services.qwenASRRuntime == nil,
          owner.localText.status == "未启动", owner.current == nil, owner.window == nil,
          store.state.needsAutomaticLocalSetup == true,
          !FileManager.default.fileExists(atPath:root.appendingPathComponent("Models").path),
          !FileManager.default.fileExists(atPath:root.appendingPathComponent("Downloads").path) else {
        throw ZiError("登录后台准备不得自动完成新用户配置、加载缺失模型或下载资源。")
    }
    return ["background-login-unfinished-profile-fails-offline-without-download-capture-window-or-profile-migration"]
}
