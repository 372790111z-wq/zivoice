import AppKit

@MainActor enum ZiVoiceBrand {
    static func menuIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "ZiVoiceMenu", withExtension: "pdf"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 20 * 54 / 84, height: 20)
        image.isTemplate = true
        image.accessibilityDescription = "ZiVoice"
        return image
    }
    static func installApplicationIcon() {
        if let url = Bundle.main.url(forResource: "ZiVoice", withExtension: "icns"),
           let image = NSImage(contentsOf: url) { NSApp.applicationIconImage = image }
    }
}
