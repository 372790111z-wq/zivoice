import AppKit
import ServiceManagement

struct LoginItemState: Codable {
    var status: String
    var eligible: Bool
    var message: String
    var error: String?
}

@MainActor final class LoginItemController {
    var lastError: String?
    let bundleURL: URL
    let home: URL
    let readStatus: () -> SMAppService.Status
    let register: () throws -> Void
    let unregister: () throws -> Void
    init(bundleURL: URL = Bundle.main.bundleURL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         readStatus: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
         register: @escaping () throws -> Void = { try SMAppService.mainApp.register() },
         unregister: @escaping () throws -> Void = { try SMAppService.mainApp.unregister() }) {
        self.bundleURL = bundleURL; self.home = home; self.readStatus = readStatus
        self.register = register; self.unregister = unregister
    }
    static func installed(_ url: URL, home: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let parents = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        return resolved.pathExtension == "app" && parents.contains { resolved.deletingLastPathComponent().path == $0.resolvingSymlinksInPath().standardizedFileURL.path }
    }
    var snapshot: LoginItemState {
        let eligible = Self.installed(bundleURL, home: home), status = readStatus()
        let description: (String, String)
        switch status {
        case .notRegistered: description = ("not_registered", "未启用")
        case .enabled: description = ("enabled", "系统已启用；真实登录启动仍需验证")
        case .requiresApproval: description = ("requires_approval", "待系统批准；也可能是用户已撤销批准")
        case .notFound: description = ("not_found", "系统未找到可注册的应用服务")
        @unknown default: description = ("unknown", "系统状态未知")
        }
        return LoginItemState(status: description.0, eligible: eligible,
            message: eligible ? description.1 : "请先安装到 /Applications 或用户 Applications。当前为开发、临时或非稳定位置；不会在此注册。系统查询：" + description.1,
            error: lastError)
    }
    func setEnabled(_ enabled: Bool) throws {
        guard Self.installed(bundleURL, home: home) else { throw ZiError(snapshot.message) }
        do {
            if enabled { try register() } else { try unregister() }
            lastError = nil
        } catch { lastError = "登录启动操作失败：" + error.localizedDescription; throw ZiError(lastError!) }
    }
    static func backgroundLaunch(event: NSAppleEventDescriptor?) -> Bool {
        guard let code = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue else { return false }
        return code == keyAELaunchedAsLogInItem || code == keyAELaunchedAsServiceItem
    }
}

enum HistoryCopy {
    static func content(_ record: VoiceRecord) throws -> (text: String, source: String) {
        guard !record.deleted else { throw ZiError("请先恢复这条记录，再复制。") }
        guard !["starting", "recording", "processing_asr", "processing_text", "delivering"].contains(record.status) else { throw ZiError("此会话尚未结束，暂不可复制。") }
        let final = !record.finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let text = final ? record.finalText : record.rawText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ZiError("这条记录没有可复制的文字。") }
        return (text, final ? "final" : "raw")
    }
    @discardableResult static func write(_ record: VoiceRecord, to board: NSPasteboard = .general) throws -> String {
        let value = try content(record)
        board.clearContents()
        guard board.setString(value.text, forType: .string) else { throw ZiError("剪贴板写入失败，文字仍在历史中，请重试。") }
        return value.source
    }
}

enum SettingsCredentialTransaction {
    // No Keychain read at all when the user left both key inputs empty.
    static func perform(keys: [String:String], read: (String) throws -> String?, write: (String,String) throws -> Void,
                        remove: (String) throws -> Void, commit: () throws -> Void) throws {
        let updates = keys.filter { !$0.value.isEmpty }
        guard updates.keys.allSatisfy({ ["asr","text"].contains($0) }) else { throw ZiError("无效的凭据用途。") }
        var before: [String:String] = [:], absent = Set<String>(), attempted: [String] = []
        for account in updates.keys.sorted() {
            if let value = try read(account) { before[account] = value } else { absent.insert(account) }
        }
        do {
            for account in updates.keys.sorted() { attempted.append(account); try write(account,updates[account]!) }
            try commit()
        } catch {
            var rollbackFailed = false
            for account in attempted.reversed() {
                do { if let value = before[account] { try write(account,value) } else if absent.contains(account) { try remove(account) } }
                catch { rollbackFailed = true }
            }
            if rollbackFailed { throw ZiError("设置未保存；部分密钥恢复失败，请在本页重新填写对应密钥并保存。") }
            throw error
        }
    }
}
