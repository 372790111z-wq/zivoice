import Foundation

enum ZiVoicePaths {
    static let previewBundleID = "local.zivoice.b3.music.preview"
    static var isPreviewBuild: Bool { Bundle.main.bundleIdentifier == previewBundleID }
    // The daily app retains its profile, hotkeys and delivery. Share only audio safety.
    static var protectsMusic: Bool { isPreviewBuild || Bundle.main.bundleIdentifier == "com.zivoice.desktop" }
    static var quietUpgrade: Bool { CommandLine.arguments.dropFirst().elementsEqual(["--quiet-upgrade"]) }
    static let upgradeMode = UpgradeMode.resolve(
        quiet: quietUpgrade, daily: Bundle.main.bundleIdentifier == "com.zivoice.desktop" &&
            validationRoot == nil && isSelfUsePackage,
        handoff: ProcessInfo.processInfo.environment["ZIVOICE_UPDATE_HANDOFF"])
    static var confirmUpgradeLogin: Bool { upgradeMode.canAsk }
    static var isSelfUsePackage: Bool { Bundle.main.url(forResource: "self-use-runtime", withExtension: "json") != nil }
    // Explicit validation profile only: never repurpose HOME or touch existing user state.
    static var validationRoot: URL? {
        guard let index = CommandLine.arguments.firstIndex(of: "--validation-data-root") else {
            return isPreviewBuild ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ZiVoice-test-music-1821").standardizedFileURL : nil
        }
        guard index + 1 < CommandLine.arguments.count else { return nil }
        let path = CommandLine.arguments[index+1]
        guard path.hasPrefix("/"), !path.contains("\n"), URL(fileURLWithPath:path).lastPathComponent.hasPrefix("ZiVoice-test-") else { return nil }
        return URL(fileURLWithPath:path).standardizedFileURL
    }
    static var models: URL {
        isPreviewBuild ? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Models") : support.appendingPathComponent("Models")
    }
    static var support: URL { validationRoot ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("ZiVoice") }
    static func prepareValidationProfile() throws {
        guard CommandLine.arguments.contains("--validation-data-root") || isPreviewBuild else { return }
        let flagCount = CommandLine.arguments.filter({ $0 == "--validation-data-root" }).count
        guard let root = validationRoot, (flagCount == 1 || (flagCount == 0 && isPreviewBuild)) else { throw ZiError("无效的独立测试目录；不会使用现有用户数据。") }
        let fm = FileManager.default
        guard root.resolvingSymlinksInPath() == root else { throw ZiError("独立测试目录不能经过符号链接。") }
        let marker = root.appendingPathComponent(".zivoice-validation-profile")
        if fm.fileExists(atPath: root.path) {
            let attributes = try fm.attributesOfItem(atPath: root.path)
            guard attributes[.ownerAccountID] as? UInt32 == getuid(), fm.fileExists(atPath: marker.path), (try marker.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink == false else { throw ZiError("已存在的目录没有测试标记，已保留。") }
            for name in ["state.json", "Recordings", "Models"] {
                let child = root.appendingPathComponent(name)
                if let attributes = try? fm.attributesOfItem(atPath: child.path),
                   attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                    throw ZiError("试用资料不得引用符号链接。")
                }
            }
        } else {
            try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try Data("ZiVoice isolated validation profile\n".utf8).write(to:marker,options:.withoutOverwriting)
        }
    }
}
