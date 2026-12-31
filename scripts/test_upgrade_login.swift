// Build with native/*.swift excluding main.swift. No system prompt, live profile or network.
import AppKit

private struct Offline: AccountTransport {
    func request(_ route: String, _ body: [String:Any], _ bearer: String?) async throws -> Data {
        fatalError("unexpected network")
    }
}

private final class Vault: UpgradeVault {
    var upgradeMode: UpgradeMode = .managed
    var choice: Bool? = true
    var denied = true
    var session: Login?
    var reads = 0, confirmations = 0, questions = 0
    var onQuestion: (() -> Void)?
    func load() throws -> Login? {
        reads += 1
        if denied { throw VaultReadFailure.userPermission }
        return session
    }
    func save(_ value: Login?) throws { fatalError("unexpected write") }
    @MainActor func ask(seconds: Int, valid: () -> Bool) async -> Bool? {
        questions += 1
        precondition(valid() && seconds == (upgradeMode == .managed ? 90 : 20))
        onQuestion?()
        return choice
    }
    func confirmSavedLogin() throws -> Login? {
        confirmations += 1
        return session
    }
}

@main struct UpgradeFixtures {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(UpgradeMode.resolve(quiet: false, daily: true, handoff: "switch") == .off)
        precondition(UpgradeMode.resolve(quiet: true, daily: false, handoff: nil) == .off)
        precondition(UpgradeMode.resolve(quiet: true, daily: true, handoff: "recover") == .recovery)
        precondition(UpgradeMode.resolve(quiet: true, daily: true, handoff: nil) == .legacy)
        precondition(UpgradeMode.resolve(quiet: true, daily: true, handoff: "switch") == .managed)
        precondition(UpgradeMode.legacy.startupSeconds(asked: true) + 7 + 2 < 60)
        precondition(UpgradeMode.managed.startupSeconds(asked: false) == 45)
        precondition(UpgradeMode.managed.startupSeconds(asked: true) < 185)
        let blocks: [UpgradeBlock] = [.account,.shortcuts,.fn,.models,.input,.music,.edition]
        for i in 0...blocks.count {
            var inputChecks = 0
            func input() -> Bool { inputChecks += 1; return i != 4 }
            let reason = UpgradeBlock.first(login: i == 0 ? .account : nil, shortcuts: .init(
                bindings: ["dictation":["Fn"]], eventTap: i != 1, hardwareFn: i != 2),
                permission: true, recording: nil, models: i != 3, input: input(), music: i != 5, daily: i != 6)
            precondition(reason == (i == blocks.count ? nil : blocks[i]))
            precondition(inputChecks == (i < 4 ? 0 : 1))
        }
        let causes: [(FnGate.Reason?,UpgradeBlock)] = [
            (.setupIncomplete,.setup), (.permissionMicrophone,.microphonePermission),
            (.permissionAccessibility,.accessibility), (.permissionInputMonitoring,.inputMonitoring),
            (.modelFailed,.models), (.modelWarmingASR,.models), (.modelWarmingText,.models),
            (.modelChecking,.models), (nil,.inputMonitoring)]
        for (gate,cause) in causes {
            let block = UpgradeBlock.first(login: nil, shortcuts: .init(bindings: [:], eventTap: false, hardwareFn: false),
                permission: false, recording: gate, models: true, input: true, music: true, daily: true)
            precondition(block == cause)
        }
        for approve in [false, true] {
            let notice = UpgradeNotice()
            notice.alert.layout()
            let buttons = notice.alert.buttons
            precondition(buttons.count == 2 && buttons[1].keyEquivalent.isEmpty)
            precondition(!buttons[0].frame.intersects(buttons[1].frame))
            buttons[approve ? 1 : 0].performClick(nil)
            buttons[approve ? 0 : 1].performClick(nil)
            precondition(notice.answer == approve)
        }
        let failure = UpgradeNotice(failure: .input)
        failure.alert.layout()
        precondition(failure.alert.informativeText.contains("麦克风") && failure.alert.buttons.count == 1)
        precondition(NSApp.windows.allSatisfy { !$0.isVisible } && !NSApp.isActive)
        print("PASS modes, deadlines, readiness causes, offscreen buttons and first choice")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var clients = [String:(AccountSync,Vault)]()
        for name in ["normal","recovery","missing","silent","allowed","legacy","declined","expired","denied","switched","wrong","signedOut","revoked"] {
            let store = try StateStore(directory: root.appendingPathComponent(name))
            let vault = Vault(), uid = UUID()
            var owner = SyncOwner(user: uid, project: "fixture")
            if name == "signedOut" { owner.signedOut = true }
            if name == "revoked" { owner.loginInvalidated = true }
            store.state.syncLedger = try JSONEncoder().encode(owner)
            vault.session = Login(user: .init(id: name == "wrong" ? UUID() : uid, email: "fixture@example.invalid"),
                                  access_token: "", refresh_token: "", expires_at: 0)
            switch name {
            case "normal": vault.upgradeMode = .off
            case "recovery": vault.upgradeMode = .recovery
            case "legacy": vault.upgradeMode = .legacy
            case "missing": vault.denied = false; vault.session = nil
            case "silent": vault.denied = false
            case "declined": vault.choice = false
            case "expired": vault.choice = nil
            case "denied": vault.session = nil
            case "switched": vault.onQuestion = { store.state.syncLedger = try? JSONEncoder().encode(SyncOwner(user: UUID(), project: "fixture")) }
            default: break
            }
            let client = AccountSync(store: store, project: "fixture", api: SyncAPI(transport: Offline(), device: name), vault: vault)
            client.idle = { false }
            clients[name] = (client,vault)
            client.activate()
        }
        for _ in 0..<100 {
            if clients.values.allSatisfy({ $0.0.canSwitchVersion }) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        for (name, (client,vault)) in clients {
            precondition(client.canSwitchVersion, name)
            let success = ["silent","allowed","legacy","signedOut","revoked"].contains(name)
            precondition(client.restoredForUpgrade == success, name)
            let read = ["allowed","legacy","wrong","denied"].contains(name)
            let ask = read || ["declined","expired","switched"].contains(name)
            precondition(vault.confirmations == (read ? 1 : 0) && vault.questions == (ask ? 1 : 0), name)
            precondition(vault.reads == (["signedOut","revoked"].contains(name) ? 0 : name == "silent" ? 1 : 5), name)
            let reason: [String:UpgradeBlock] = ["denied":.permission, "declined":.declined, "expired":.expired]
            precondition(client.loginBlock == reason[name], name)
        }
        print("PASS", clients.count, "isolated account recovery cases")
    }
}
