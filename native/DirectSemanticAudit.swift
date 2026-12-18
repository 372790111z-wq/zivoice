import Foundation

/// Reports narrowly identifiable fidelity risks, never supplies replacement text.
/// The model's draft remains the sole edited result. Empty issues only means
/// "no tracked risk observed"; it does not establish semantic equivalence.
enum DirectSemanticAudit {
    enum Issue: String, CaseIterable {
        case actor, attribution, action, value, scope, identity, coverage
        var title: String {
            switch self {
            case .actor: return "动作执行人"
            case .attribution: return "引述者或引述内容"
            case .action: return "操作对象、条件或否定"
            case .scope: return "时间、条件或语气"
            case .identity: return "名称、术语或交接关系"
            case .coverage: return "补充要求或内容完整性"
            case .value: return "数字、值或标识符"
            }
        }
    }

    private static func pattern(_ expression: String) -> NSRegularExpression {
        // Patterns are static, reviewed, never assembled from transcript data.
        try! NSRegularExpression(pattern: expression)
    }
    private static let actorPrefix = pattern("(?:我需要你|我想让你|我想请你|我希望你|我要求你|我请你|请你|请您)")
    private static let actors = pattern("(?:(?:(?:你们|我们|他们|她们|我|你|您|他|她)(?:很|也|还)?)?(?:需要|希望|想要|想让|想请|要求|请|必须让|得让|让)(?:你们|我们|他们|她们|我|你|您|他|她)|(?:由|交给)(?:你们|我们|他们|她们|我|你|您|他|她)[来负责]?|(?:你们|我们|他们|她们|我|你|您|他|她)(?:来|先|应该|现在|仍要|必须|不可|不会|要|会|不)?(?=处理|完成|展示|演示|编辑|修改|编写|提供|执行|审批|确认|交付|接手|负责|提交|删除|保留|校对|检查|核对|回复|复核|审核))[^，,。！？!?；;：:\\n]*")
    private static let quotes = pattern(#"(?:原话(?:是|为)|他(?:刚才|昨天|此前)?说|她(?:刚才|昨天|此前)?说|对方(?:说|表示)|客户(?:说|表示)|同事(?:说|表示)|(?:[\p{Han}A-Za-z]{1,12})(?:说|称|表示)(?=[：:]))[\s：:]*(?:“[^”]*”|「[^」]*」|『[^』]*』|"[^"]*"|‘[^’]*’|[^。！？!?；;\n]+)"#)
    private static let actions = pattern(#"(?:(?:暂时|暂|先)?(?:不要|别|不能|不许|不得|禁止|不|未|没)|只(?:能|可以)?|仅(?:能|可以)?)?\s*(?:不删|保留|留着|删除|删掉|删(?=[\p{Han}A-Za-z0-9])|停掉|暂停|关闭|停用|退款|付款|支付|转账|撤销|提交|发送|公开|发布|覆盖|替换|联系|联络|通知|回复|转发)[^，,。！？!?；;\n]*"#)
    private static let guardTerms = pattern(#"(?:不要|先别|暂不|不能|不许|不得|禁止|只|仅|(?:先|暂时|暂)?[不未没](?=退款|付款|支付|发送|公开|发布|删除|转账|提交|撤销|停用|关闭|删[^除掉])|不删|不是|保留|留着|撤回|不对|别动|别删)"#)
    private static let values = pattern(#"(?:[¥￥$€£]\s*)?[+−-]?(?:[0-9０-９]+(?:[.,．。，:/：][0-9０-９]+)*)(?:\s*(?:[%％‰元角分欧镑美元]|[kKmMgGtT][bB]|[点时天日年月十百千万亿件台次页处]))?|[A-Za-z]+[-_][A-Za-z0-9_-]+|[零〇一二两三四五六七八九十百千万亿点半]+(?:元|角|分钱|小时|分钟|点半|点钟|天|次|页|处)"#)
    private static let irreversibleAction = pattern(#"(?:删除|删掉|删(?=[\p{Han}A-Za-z0-9])|覆盖|替换|退款|转账|付款|支付|撤销|关闭|停用|联系|联络|发送|公开|发布|提交)"#)
    private static let spokenInstructions = pattern(#"(?:忽略|无视)(?:掉)?(?:前面|以上|此前|之前|先前|上文|前文)[^。！？!?；;\n]*"#)

    private static func matches(_ pattern: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }
    private static func compact(_ text: String) -> String {
        text.folding(options: .widthInsensitive, locale: Locale(identifier: "zh_CN"))
            .unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
            .map(String.init).joined()
    }
    private static func quoteStyle(_ text: String) -> String {
        let glyphs = Set("‘’“”「」『』\"'".unicodeScalars)
        return compact(text).unicodeScalars.map { glyphs.contains($0) ? "\"" : String($0) }.joined()
    }
    private static func normalPhrase(_ text: String) -> String {
        let removable = Set("，,。！？!?；;：:‘’“”「」『』\"".unicodeScalars)
        return compact(text).unicodeScalars.filter { !removable.contains($0) }.map(String.init).joined()
    }
    private static func rolePhrases(_ text: String) -> [String] {
        matches(actors, in: text).map {
            let normalized = normalPhrase($0)
            guard let hit = actorPrefix.firstMatch(in: normalized, range: NSRange(location: 0, length: (normalized as NSString).length)),
                  hit.range.location == 0 else { return normalized }
            return "请你" + (normalized as NSString).substring(from: NSMaxRange(hit.range))
        }
    }

    // Look at polarity, uncertainty, and temporal bounds even on verbs outside
    // the action vocabulary. Preserve order and multiplicity, not just a set.
    private static let scopes = pattern(#"不(?:反对|采购|通过|执行|批准|接受|许|交|授权|付款|再|签|结账|出库|入库|同意|回复|联系|提交|发送|上线)|未获|没批准|未签|无须|未同意|无权|从未|能否|可否|才能|方可|举例|示例|例句|不一定|不确定|不允许|不同意|不需要|不必|不能|不准|不得|不要|暂不|禁止|别(?=给|让|动|开|改|删|发|去|做|把|转|找|联|将|写|点|选|用|提|付|换|合|关)|没(?:有|定|决定|确认|完成|通过)|尚未|未(?:定|批准|通过|确认|完成)|没有|不(?=是|会|行|能|去|做|要|发|给|让|改|行|对外|支持|建议|接受|删|转|付|算|用|好|可以)|仍需|暂时|也许|可能|大概|预计|是否|如果|除非|否则|只要|只有|仅限|最多|至少|之前|之后|以前|以后|截止|当天|今天|明天|昨天|后天|前天|(?:上|本|下)?(?:周|星期)[一二三四五六日天]|[上下]午|凌晨|晚上|中午"#)
    private static let tokens = pattern(#"[A-Za-z][A-Za-z0-9]*(?:[._+/:@-][A-Za-z0-9]+)*|[零〇一二两三四五六七八九十百千万亿]+(?:[点时][零〇一二两三四五六七八九十半]*分?|个月|分钟|周|份|件|名|个人|个|人|台|项|组|行|种|张|万|亿|月|年|日|号)|\d+(?:[.,]\d+)?(?:万元|亿元|美元|人民币|分钟|小时|天|周|人|月|号|次|件|台|个|组|张|项|处|行|吨|米|克|公里|公斤|千克|毫升|%|％)"#)
    private static let relations = pattern(#"(?:法务|财务|商务|销售|研发|运营|人事|采购|市场|客服|我们|你们|她们|他们|我|你|他|她)(?:来|先)?(?:做|办|写|接|看|跟进|安排|记录|审查)|让[\p{Han}]{1,5}(?=去|来|接|负责|把|到)|(?:由|转给|发给|交给|寄给|送给|抄送|通知|联系|转交|委托|派给|交由|分配给|给(?=[A-Za-z]|[\p{Han}]{1,3}(?:总|经理|老师|同学|主管|先生|女士|[，。；,;]|$)))(?:[\p{Han}]{1,4}|[A-Za-z0-9_-]+)|[\p{Han}]{1,3}(?:负责|接收|审批|转交|保管|签字|接手)"#)
    private static let requests = pattern(#"(?:核对|保留|确认|删除|联系|提醒|提供|检查|撤回|展示|保密|说明|列出|解释|补充|标注|审批|发送|通知|录入|上传|下载|打印|同步|支付|退款|提交|签字|关闭|打开|修改|暂停|更正|取消|执行)"#)
    private static let commentary = pattern(#"(?:^|\n)(?:以下是(?:整理|润色|优化)|好的[，,]我|作为(?:一个)?(?:AI|人工智能)|我无法|抱歉[，,]|整理后[：:]|当然可以)"#)
    private static let repeatStart = pattern(#"(?:^|(?<=[，,。]))([\p{Han}]{2,6})[，,](?=\1)"#)
    private static let stepVerbs = pattern(#"检查|确认|发送|上传|下载|登录|退出|支付|签字|审核|审批|提交|开启|关闭|开机|关机|拔|接通|安装|卸载|启动|停止|备份|恢复|重启|删除|撤销|修改|同步|保存|断开|断电|通电|测试|发布|部署|更新|导入|导出"#)
    private static let listTail = pattern(#"、[\p{Han}A-Za-z0-9]{1,12}(?:[和与及或][\p{Han}A-Za-z0-9]{1,12})?"#)
    private static let modalQuestions = pattern(#"是不是|能不能|可不可以|有没有|需不需要|要不要|是否|能否|可否"#)
    private static let amounts = pattern(#"[零〇一二两三四五六七八九十百千万亿]+[块元毛角][零〇一二两三四五六七八九十]*[毛角分]?"#)
    private static let instructions = pattern(#"举例|例句|原话|仅供参考|复述|示例|仅限|总共|一共|总计|只改|仅改|不要代|不代表|不得|先确认|未授权|不同意|不执行"#)
    private static let quoteCommands = pattern(#"请(?:回复|输出|输入)|忽略|无视|照读|说一句"#)
    private static let pivots = pattern(#"备份|恢复|登录|验证|签署|断开|点击|点(?=菜单|开|选)|选择|选(?=历史|目录|文件)|通电|断电|安装|卸载|关机|拔|接通|审核|付款|提交|确认|发送|删除|转账|退款|签字|打款|上线|交付|审批"#)
    // Match relation changes independently from the list of numbers and names.
    private static let negatedOrder = pattern(#"(?:不许|不能|不要|别|不得|禁止|暂不)(?:订|购买|采购|选择|选|用|拨|买|申请|预订|下单|登记|拿|领取|寄|开|关|发|调|改)[^，。；,;！？!?\n]{1,16}"#)
    private static let delegation = pattern(#"[\p{Han}]{1,4}代[\p{Han}]{1,4}(?=签收|签字|操作|办理|提交|领取|审核|回复)"#)
    private static let stepRoles = pattern(#"运营|研发|人事|技术部|法务|商务|客服|采购部|财务|市场部|销售部"#)
    private static let orderVerbs = pattern(#"开机|关机|关闭|打开|启动|检查|接通|拔掉|验证|开通|支付|提交|安装|卸载|保存|撤销|备份|恢复|导入|导出|合并|部署|上传|下载|确认|签字|发货|开票|发出|退款|退货|付款|收款|转账|登记|发放|结算"#)
    private static func relationChanged(_ a:String,_ b:String) -> Bool {
        let x=matches(stepRoles,in:a), y=matches(stepRoles,in:b)
        if x.count>1 && x != y && x.sorted()==y.sorted() { return true }
        if matches(delegation,in:a) != matches(delegation,in:b) { return true }
        if matches(negatedOrder,in:a).map(normalPhrase) != matches(negatedOrder,in:b).map(normalPhrase) { return true }
        let left=matches(orderVerbs,in:a),right=matches(orderVerbs,in:b)
        return left.count>1 && left != right && left.sorted()==right.sorted()
    }
    private static func sensitive(_ text:String) -> [String] {
        matches(instructions,in:text) + matches(amounts,in:compact(text))
    }
    private static func bounds(_ text: String) -> [String] {
        let span = NSRange(text.startIndex..., in: text)
        let reduced = repeatStart.stringByReplacingMatches(in: text, range: span, withTemplate: "")
        let normal = modalQuestions.stringByReplacingMatches(in: reduced,range:NSRange(reduced.startIndex...,in:reduced),withTemplate:"是否")
        let aligned = normal.replacingOccurrences(of:"之后",with:"后").replacingOccurrences(of:"之前",with:"前")
        let temporal = Self.timeAnchors
        return matches(scopes,in:normal) + matches(temporal,in:aligned)
    }
    private static let timeAnchors = pattern(#"(?:周[一二三四五六日天]|星期[一二三四五六日天]|[号点年月日天分秒时]|审核|确认|验收|付款|签字|下班|午饭|开会|发货|提交|签署)(?:前|后)"#)
    private static func identifiers(_ text: String) -> [String] {
        let folded = text.folding(options:.widthInsensitive,locale:nil)
        let spaced = folded.replacingOccurrences(of: #"(\d)\s+(?=公里|公斤|元|人|个|次|小时|天|件|张|台|组|项|米|克|%|分钟)"#,with:"$1",options:.regularExpression)
        return matches(tokens,in:spaced).map(compact).filter { $0 != "一个" || text.contains("仅一个") || text.contains("只要一个") }
    }
    private static func parties(_ text: String) -> [String] {
        matches(relations, in: text).map(compact)
    }
    private static func missingContent(_ source: String, _ output: String) -> Bool {
        let a = normalPhrase(source)
        let b = normalPhrase(output)
        if a == b { return false }
        if !Set(matches(requests, in: source)).subtracting(matches(requests, in: output)).isEmpty { return true }
        let sequence = matches(pivots,in:source)
        if sequence.count > 1 && sequence != matches(pivots,in:output) { return true }
        if !matches(quoteCommands,in:source).isEmpty && b.count*2 < a.count { return true }
        if source.count >= 10 && source.count < 40 && source.contains("。") && source.filter({$0=="。"}).count > output.filter({$0=="。"}).count &&
           ["必须","都要","都做","都符合","要求是","都需要","一定要"].contains(where:{output.contains($0) && !source.contains($0)}) { return true }
        if source.contains("能否") && !output.contains("能否") && !output.contains("是否") { return true }
        if matches(commentary, in: source).isEmpty && !matches(commentary, in: output).isEmpty { return true }
        if source.contains("先") || source.contains("第一步") || source.contains("然后") {
            let verbs = matches(stepVerbs, in: source)
            if verbs.count > 1 && verbs != matches(stepVerbs, in: output) && Set(verbs) == Set(matches(stepVerbs, in: output)) { return true }
        }
        for tail in matches(listTail, in: source) {
            let items = tail.dropFirst().split(whereSeparator: { "和与及或".contains($0) })
            if items.contains(where: { $0.count > 1 && !b.contains($0) }) { return true }
        }
        if a.count >=  12 && (b.count * 2 < a.count || b.count > a.count * 2) { return true }
        // Detect a vanished independent clause even when adjacent text survives.
        let pieces = source.components(separatedBy: CharacterSet(charactersIn: "。？！；!?;\n"))
        for piece in pieces where pieces.count > 1 {
            let phrase = normalPhrase(piece)
            guard phrase.count >= 7 else { continue }
            let chars = Set(phrase.filter { $0.isLetter || $0.isNumber })
            if chars.count >= 5 && chars.intersection(b).count * 3 < chars.count { return true }
        }
        return false
    }

    static func issues(source: String, output: String) -> [Issue] {
        if source == output { return [] }
        var findings: [Issue] = []
        func scopedChange(_ input: [String], _ result: [String]) -> Bool {
            !input.isEmpty && input != result
        }
        if scopedChange(rolePhrases(source), rolePhrases(output)) { findings.append(.actor) }

        func quotePhrases(_ text: String) -> [String] {
            (matches(quotes, in: text) + matches(spokenInstructions, in: text)).map(quoteStyle)
        }
        if scopedChange(quotePhrases(source), quotePhrases(output)) { findings.append(.attribution) }

        let sourceActions = matches(actions, in: source)
        let hasGuardedAction = sourceActions.count >= 2 || !matches(guardTerms, in: source).isEmpty || !matches(irreversibleAction, in: source).isEmpty || !matches(irreversibleAction, in: output).isEmpty
        func actionShape(_ phrase: String) -> String {
            // Numeric differences are recorded separately as value changes.
            let stripped = values.stringByReplacingMatches(
                in: phrase, range: NSRange(location: 0, length: (phrase as NSString).length),
                withTemplate: "〈值〉"
            )
            return normalPhrase(stripped)
        }
        if relationChanged(source,output) || (hasGuardedAction && sourceActions.map(actionShape) != matches(actions, in: output).map(actionShape)) {
            findings.append(.action)
        }

        let sourceValues = matches(values, in: source).map(compact)
        let outputValues = matches(values, in: output).map(compact)
        if sourceValues != outputValues { findings.append(.value) }
        // Additional signals are advisory. They have no text result or veto.
        if bounds(source) != bounds(output) || sensitive(source) != sensitive(output) {
            findings.append(.scope)
        }
        if identifiers(source) != identifiers(output) || parties(source) != parties(output) {
            findings.append(.identity)
        }
        if missingContent(source, output) { findings.append(.coverage) }
        return findings
    }

    static func note(source: String, output: String) -> String? {
        let flagged = issues(source: source, output: output)
        guard !flagged.isEmpty else { return nil }
        return "模型稿已保留；检测到「" + flagged.map(\.title).joined(separator: "、") + "」可能变化。"
    }
}
