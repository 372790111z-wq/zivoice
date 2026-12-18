import Foundation
import NaturalLanguage

extension Preferences {
    var effectiveTranslationMode: String {
        translationMode ?? (targetLanguages == ["English"] && translationTarget == "English" ? "auto" : "fixed")
    }
    var validTranslationSettings: Bool {
        ["auto","fixed"].contains(effectiveTranslationMode) &&
        (1...3).contains(targetLanguages.count) && Set(targetLanguages).count == targetLanguages.count &&
        Set(targetLanguages).isSubset(of: TranslationRoute.languages) && targetLanguages.contains(translationTarget)
    }
    func recognitionLocale(for mode: String) -> String {
        mode == "translation" && effectiveTranslationMode == "auto" &&
            ["whisper","qwen3"].contains(asr.provider) ? "auto" : locale
    }
}

struct TranslationRoute: Codable, Equatable {
    static let zh = "简体中文", en = "English"
    static let languages = [zh,en,"日本語","Français","Deutsch"]
    let mode: String
    let source: String?
    let target: String
    let manual: Bool
    let unchanged: Bool

    static func name(_ value: String) -> String {
        [zh:"中文",en:"英语","日本語":"日语","Français":"法语","Deutsch":"德语"][value] ?? value
    }
    var title: String {
        if let source, source != target { return Self.name(source) + " → " + Self.name(target) }
        return "译为" + Self.name(target)
    }
    static func resolve(_ text: String, preferences: Preferences, choice: String? = nil) throws -> TranslationRoute? {
        guard preferences.validTranslationSettings else { throw ZiError("请在设置中检查翻译模式和目标语言。") }
        let mode = preferences.effectiveTranslationMode
        let source = identify(text)
        if mode == "fixed" {
            let target = preferences.translationTarget
            let scripts = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
            // Only bypass translation for unmixed, confidently identified language.
            // A Traditional Chinese source still needs conversion to simplified Chinese.
            var same = source == target
            if same {
                switch target {
                case zh:
                    same = !text.containsLatin && text.applyingTransform(StringTransform("Traditional-Simplified"), reverse:false) == text
                case en,"Français","Deutsch": same = scripts.allSatisfy { $0.value < 0x0250 }
                case "日本語": same = !text.containsLatin
                default: same = false
                }
            }
            return Self(mode:mode,source:source,target:target,manual:false,unchanged:same)
        }
        if let source, [zh,en].contains(source) {
            return Self(mode:mode,source:source,target:source == zh ? en : zh,manual:false,unchanged:false)
        }
        guard let choice, [zh,en].contains(choice) else { return nil }
        return Self(mode:mode,source:source,target:choice,manual:true,unchanged:false)
    }

    // Reject an obvious echo or a response entirely in the wrong script.
    // Manual and fixed translations may legitimately consist of unchanged identifiers.
    func validateAutomaticResult(_ result: String, original: String) throws {
        guard mode == "auto", !manual else { return }
        let trimmed = result.trimmingCharacters(in:.whitespacesAndNewlines)
        let expectedScript = target == Self.zh ? #"\p{Han}"# : #"\p{Latin}"#
        guard trimmed != original.trimmingCharacters(in:.whitespacesAndNewlines),
              trimmed.range(of:expectedScript, options:.regularExpression) != nil else {
            throw ZiError("模型未返回预期语言的译文，未自动输入。请重试或检查翻译模型。")
        }
    }

    static func identify(_ text: String) -> String? {
        // Remove non-linguistic material before comparing the two scripts.
        let clean = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: #"(?<=\p{Han})(?=[a-zA-Z])|(?<=[a-zA-Z])(?=\p{Han})"#, with:" ", options:.regularExpression)
            .replacingOccurrences(of: #"(?i)(?:https?://|www\.)[^\s\p{Han}，。！？]+|(?:[\w.+-]+@)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?![a-z])(?:/[^\s\p{Han}，。！？]*)?|\b(?:chatgpt|zivoice|github|openai|iphone|macos|gpt-?\d*|p\.?m\.?)\b"#, with:" ", options:.regularExpression)
            .replacingOccurrences(of: #"\b(?!(?:HELLO|HI|THANKS|NO|THANK|YOU|GOOD|MORNING|HELP|YES|PLEASE|HOW|ARE|THE|WHAT|WHERE|WHEN|MEET|ME|WORLD|IS|THIS|THAT|WE|HAVE|TODAY|CAN|WOULD|COULD|DO|NEED|TO|BE|IT)\b)[A-Z]{2,}\d*\b"#, with:" ", options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        // Japanese script extensions include CJK punctuation such as 。 and 、.
        // Test actual kana only, before classifying mixed-language sentences.
        let han = clean.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) || (0x20000...0x323af).contains($0.value) }.count
        let latin = clean.split { !$0.isLetter || !$0.isASCII }.map { $0.lowercased() }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(clean)
        let scores = recognizer.languageHypotheses(withMaximum:5)
        let best = recognizer.dominantLanguage
        let confidence = best.flatMap { scores[$0] } ?? 0
        if clean.range(of:#"[ぁ-ゖァ-ヺ]"#, options:.regularExpression) != nil { return "日本語" }
        if clean.range(of:#"[^\p{Han}\p{Latin}\p{N}\p{P}\p{Z}\p{S}\s]"#, options:.regularExpression) != nil { return nil }
        if han > 0 {
            if latin.isEmpty { return zh }
            if han >= latin.count * 2 + 1 || (han >= 4 && han > latin.count && [.simplifiedChinese,.traditionalChinese].contains(best)) { return zh }
            if latin.count >= max(2,han), best == .english, confidence >= 0.60 { return en }
            return nil
        }
        guard !latin.isEmpty else { return nil }
        if best == .french && confidence >= 0.75 { return "Français" }
        if best == .german && confidence >= 0.75 { return "Deutsch" }
        let common = ["hello","hi","yes","no","thanks","sorry","please","good","morning","welcome","help","bye","thank","you","great","ready","done","tomorrow","today","meeting","time","weather","meet","see","nice","happy"]
        if latin.count <= 3 && latin.contains(where:common.contains) { return en }
        guard latin.count >= 2, best == .english, confidence >= 0.45 else { return nil }
        return en
    }
}
private extension String {
    var containsLatin: Bool { range(of:#"\p{Latin}"#, options:.regularExpression) != nil }
}
