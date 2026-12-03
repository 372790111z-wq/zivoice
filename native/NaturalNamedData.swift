import Foundation

/// Words that are normally interchangeable can themselves be a recorded value:
/// “看一眼” may be an account name or a button caption. Preserve the wording of
/// each such field before applying any conversational equivalence.
enum NaturalNamedData {
    private static let labels = try! NSRegularExpression(pattern:
        #"(?:栏目名|节目名|店名|群名|书名|歌名|文件名|项目名|姓名|名字|昵称|网名|用户名|账号|帐号|账号名|口令|密码|编号|代号|标识符|关键字|关键词|命名为|取名为|名叫|字样|用词|(?:这一栏|那一栏|第[零一二两三四五六七八九十0-9]+栏)(?:里|上)?(?:填|写)|点击|单击|双击|按钮|菜单项)"#)
    private static let separator = CharacterSet(charactersIn: "，,。；;！？!?\n")
    private static func fieldClauses(_ s: String) -> [String] {
        s.components(separatedBy: separator).compactMap { clause in
            let full = NSRange(clause.startIndex..., in: clause)
            guard let match = labels.firstMatch(in: clause, range: full),
                  let label = Range(match.range, in: clause) else { return nil }
            // Captions can precede a noun (“取消按钮”). Fold a demonstrative
            // restart only when it is the entire prefix of a generic control.
            if ["按钮", "菜单项"].contains(String(clause[label])) {
                let prefix = String(clause[..<label.lowerBound])
                if prefix.range(of: #"^(?:那那?个|这这?个|哪哪?个)$"#, options: .regularExpression) != nil {
                    return String(prefix.suffix(2)) + clause[label.lowerBound...]
                }
            }
            return clause
        }
    }
    static func changed(in source: String, proposal: String) -> Bool {
        guard source != proposal else { return false }
        return fieldClauses(source) != fieldClauses(proposal)
    }
}
