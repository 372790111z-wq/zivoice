import Foundation

func smartDictationChecks() throws -> [String] {
    var passed: [String] = []
    let cases: [(String,String,String?)] = [
        ("ordered", "第一，检查原型，第二，修改文案，第三，安排测试。", "1. 检查原型。\n2. 修改文案。\n3. 安排测试。"),
        ("bare", "第一检查原型，第二修改文案，第三安排测试。", "1. 检查原型。\n2. 修改文案。\n3. 安排测试。"),
        ("unpunctuated", "第一检查原型第二修改文案第三安排测试", "1. 检查原型。\n2. 修改文案。\n3. 安排测试。"),
        ("action", "第一点开菜单，第二点击保存。", "1. 点开菜单。\n2. 点击保存。"),
        ("lead", "比如说第一什么什么样，第二什么什么样，第三什么什么样，这些理论上都应该是整理后的。", "比如说：\n1. 什么什么样。\n2. 什么什么样。\n3. 什么什么样。\n这些理论上都应该是整理后的。"),
        ("heading", "背景，用户反馈录入不方便。问题，长句没有分段。改进建议，按条目换行。", "背景：用户反馈录入不方便。\n问题：长句没有分段。\n改进建议：按条目换行。"),
        ("negation", "有两点，第一，不要在 9:30 前提交，第二，费用不能超过 50 元。", "有两点：\n1. 不要在 9:30 前提交。\n2. 费用不能超过 50 元。"),
        ("version", "第一版和第二版都保留，第三版暂时不要发布。", nil),
        ("gap", "第一，核对配置，第三，安排测试。", nil),
        ("date", "第一天开会，第二天休息。", nil),
        ("quote", "他问：“第一，能否修改？第二，如何验证？”", nil),
        ("verbatim", "逐字记录，第一，保留文案，第二，保留断句。", nil),
        ("sequence", "先提交，然后等通知。", nil),
        ("emphasis", "非常非常重要，不要删。", nil),
        ("follow-up", "需要配置吗？然后还有就移动端这些，走国内和走国外的这些。", "需要配置吗？\n\n还有移动端走国内和国外的情况呢？"),
        ("human", "有些软件是同事推荐的。会不会影响他们的使用？", nil),
        ("question", "需要确认吗？就是会不会影响使用？", "需要确认吗？会不会影响使用？"),
        ("repeat", "嗯，这个，这个方案我们今天今天先评审，评审完再提交。", "这个方案我们今天先评审，评审完再提交。")
    ]
    for (name, input, expected) in cases {
        let plan = try RefinementPlan(source: input, level: .natural)
        let output = SmartDictation.finish(input, plan: plan)
        guard output == (expected ?? input), SmartDictation.finish(output, plan: plan) == output else {
            throw ZiError("智能整理测试失败 \(name) \(output)")
        }
        passed.append("smart-dictation-" + name)
    }
    for level in [RefinementLevel.punct, .light, .written] {
        let input = cases[0].1
        let plan = try RefinementPlan(source: input, level: level)
        guard SmartDictation.finish(input, plan: plan) == input else { throw ZiError("整理权限越界") }
        passed.append("smart-leaves-legacy-" + level.rawValue)
    }
    return passed
}
