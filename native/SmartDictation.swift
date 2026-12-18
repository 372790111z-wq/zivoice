import Foundation

/// The model's response has already been checked. Never use a rejected
/// candidate as input, even when only its formatting looks useful.
enum SmartDictation {
    static func finish(_ checked: String, plan: RefinementPlan) -> String {
        guard plan.level == .natural, !plan.requiresVerbatim,
              plan.protectedSpeechRanges.isEmpty, plan.ambiguityNote == nil,
              plan.source.range(of: #"[“”‘’「」『』\"‹›\x60{}]|逐字|原样|原封不动|一字不|照录|https?://|原话|引文|不要改|代码"#, options: .regularExpression) == nil
        else { return checked }

        // Keep list boundaries when a model compresses them into ordinary prose.
        // A source with explicit corrections must still use the checked wording.
        let cleaned = clean(checked)
        let arranged = SmartLayout.format(cleaned)
        if arranged != cleaned || checked == plan.source || checked.contains("\n") { return arranged }
        if plan.corrections.isEmpty, plan.source.range(of: #"不对|改成|说错|更正|应该是|取消|改为"#, options: .regularExpression) == nil {
            let original = clean(plan.source)
            let layout = SmartLayout.format(original)
            if layout != original { return layout }
        }
        return cleaned
    }

    private static func clean(_ text: String) -> String {
        var result = text
        func replace(_ pattern: String, _ replacement: String) {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        // Only remove disfluencies at a restart. Preserve intensifiers and
        // temporal 然后 in instructions such as “先审核，然后发布”.
        replace(#"^(?:嗯|呃)[，,]\s*(?=.{4})"#, "")
        replace(#"(^|[，。！？])((?:这个|那个))[，,]\s*\2(?=[\p{Han}])"#, "$1$2")
        replace(#"(今天|明天|昨天|现在)\1(?=先|再|要|可以|我们|我会|需要)"#, "$1")
        replace(#"(^|[。！？])就是(?=会不会|能不能|是不是|有没有|要不要|可不可以)"#, "$1")
        replace(#"([。！？])然后还有(?:就是|就)?(?!是)(?=[^。！？]{2,40}[？?])"#, "$1还有")
        replace(#"([。！？])然后(?=[^。！？]{2,24}的这些[，,][^。！？]{2,28}吗？)"#, "$1")
        replace(#"([它他她]们)自己本身的"#, "$1本身的")
        // Resolve a non-human referent only when explicitly introduced,
        // with no intervening people or competing plural subjects.
        if result.range(of: #"^(?:有些|部分|这些|有的)(软件|应用|程序|插件|设备|工具)"#, options: .regularExpression) != nil,
           result.range(of: #"用户|客户|同事|员工|厂商|朋友|团队|人|公司|开发者|管理员|他们.*他们"#, options: .regularExpression) == nil {
            replace(#"影响他们(?=(?:本身)?的(?:使用|运行|更新|安装|升级))"#, "影响它们")
        }
        // A dangling, parallel follow-up after a question. Don't turn an
        // independent statement or an unfinished single thought into a question.
        replace(#"([？?])(?:然后)?还有(?:就是|就)?([\p{Han}A-Za-z]{2,12})这些[，,]([^。！？\n]{1,22}(?:和|或)[^。！？\n]{1,22})的这些[。.]?$"#, "$1\n\n还有$2$3的这些情况呢？")
        replace(#"([？?]\n\n还有)([^。！？\n]{2,12})(走|用)([^。！？\n]{1,8})和\3([^。！？\n]{1,8})的这些情况呢？$"#, "$1$2$3$4和$5的情况呢？")
        return result
    }
}
