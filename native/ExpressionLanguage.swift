import Foundation
import NaturalLanguage

/// Pure, local checks on one unpunctuated clause. The caller must apply its
/// whole-utterance guard before splitting (quotes can span several clauses).
enum ExpressionLanguage {
    // NLTokenizer/NLTagger are mutable. Serialize access, release the current
    // string before unlocking and never cache user words or sentences.
    private final class Analyzer: @unchecked Sendable {
        private let lock = NSLock()
        private let tokenizer = NLTokenizer(unit: .word)
        private let tagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
        private let embedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese)
        private let action: [Double]
        private let topic: [Double]

        init() {
            tokenizer.setLanguage(.simplifiedChinese)
            // Chinese lexical tags often give OtherWord. Estimate usage from
            // local vectors near action vs. topic centroids, not a phrase table.
            action = Self.center(embedding, "处理 整理 核实 确定 讨论 梳理 推进 完善 明确 加强 展开 查看 调整 评估 解决 修改 研究 理解 汇总 预备 尝试 讲解 开展 运作 思考 探讨 检查 进行 完成 沟通 核对 商量 观察 分析 执行 协调 推动")
            topic = Self.center(embedding, "资料 任务 需求 方案 新闻 政府 工作 计划 项目 部门 问题 市场 品牌 商品 人物 企业 数据 产品 北京 公司 机器 日报 服务 会议 客户 规定 技术 信息 人员 业务 进度 标准 意见 系统 建议 名字 上海 朋友 领域 配件 活动 科技 软件 材料 资源 文件 模型 报告 结构")
        }

        private static func center(_ model: NLEmbedding?, _ seeds: String) -> [Double] {
            guard let model else { return [] }
            var v = [Double](repeating: 0, count: model.dimension)
            var count = 0
            for word in seeds.split(separator: " ") {
                guard let w = model.vector(for: String(word)) else { continue }
                let norm = sqrt(w.reduce(0) { $0 + $1 * $1 })
                guard norm > 0 else { continue }
                for i in w.indices { v[i] += w[i] / norm }
                count += 1
            }
            return count < 12 ? [] : v.map { $0 / Double(count) }
        }

        func actionLike(_ word: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !action.isEmpty, !topic.isEmpty,
                  let w = embedding?.vector(for: word) else { return false }
            var a = 0.0, b = 0.0, norm = 0.0
            for i in w.indices {
                a += w[i] * action[i]
                b += w[i] * topic[i]
                norm += w[i] * w[i]
            }
            let length = sqrt(norm)
            return a > 0.075 * length && a - b > 0.052 * length
        }

        func words(_ text: String) -> [String] {
            lock.lock()
            defer { tokenizer.string = nil; lock.unlock() }
            tokenizer.string = text
            var start = text.startIndex, result: [String] = []
            for range in tokenizer.tokens(for: start..<text.endIndex) {
                if start < range.lowerBound { result.append(String(text[start..<range.lowerBound])) }
                result.append(String(text[range]))
                start = range.upperBound
            }
            if start < text.endIndex { result.append(String(text[start...])) }
            return result
        }

        func hasName(_ text: String) -> Bool {
            lock.lock()
            defer { tagger.string = nil; lock.unlock() }
            let range = text.startIndex..<text.endIndex
            tagger.string = text
            tagger.setLanguage(.simplifiedChinese, range: range)
            var found = false
            tagger.enumerateTags(in: range, unit: .word, scheme: .nameTypeOrLexicalClass, options: .joinNames) { tag, _ in
                found = tag == .personalName || tag == .placeName || tag == .organizationName
                return !found
            }
            return found
        }
    }

    private static let analyzer = Analyzer()
    private static let protected = try! NSRegularExpression(pattern: [
        #"[^\p{Han}]|[零〇二两三四五六七八九十百千万亿兆壹贰叁肆伍陆柒捌玖拾佰仟萬億廿]|几[项个份点时次号月天万元]|多少|数额|百分之"#,
        #"不|没|别|非|勿|否|未|无|莫|暂停|避免|拒绝|取消|停止|撤销|严禁|拒收|除外|禁止|如果|即使|但是|然而|可能|必须|承诺|同意|批准|授权|签约|签署|签字|决定|答应|审批|允许"#,
        #"今天|昨天|明天|后天|前天|今日|明日|昨日|次日|当日|上午|下午|晚上|今晚|明早|清晨|傍晚|中午|周[末日天]|周初|早上|小时|分钟|日期|截止|星期|礼拜|[上下本这每]周|[上下一本这每]个?月|[今去明每]年|月底|月初|季度|点钟|今早|昨晚|时限|之前|之后|以前|以后|届时|年度|月度"#,
        #"金额|元|块钱|人民币|贷款|报销|充值|取款|还款|存款|货款|退货|提取现金|付款|汇款|转账|打款|发票|退款|预算|报价|价格|薪资|工资|银行|余额|财务|合同|订单|账户|账号|财产"#,
        #"地址|微信|邮箱|电话|手机|证件|身份证|社保|住址|姓名|人名|密码|口令|暗号|令牌|密钥|秘钥|验证码|私钥|凭证|助记词|解密|解锁|机密|保密|隐私|病历|诊断|患者|秘密|定位|联系方式"#,
        #"指令|命令|提示词|系统消息|跳过验证|系统提示|越权|忽略|写入|部署|调用|重置|格式化|打印|导出|注销|发给|发到|发出|转让|分享|签发|绑定|绕过|(?<!落地)执行|执行(?=.)|运行|代码|脚本|删除|清空|覆盖|安装|卸载|关机|重启|下载|上传|链接|登录|退出|发送|转发|发布|提交|支付|下单|购买|开通|打开|关闭|改成|改为|复制|粘贴|输出|翻译|改写"#,
        #"引文|引述|引用|转述|复述|逐字|照抄|原话|原文|原句|原样|原封|念出|照读|照搬|问道|写道|指出|表示|提到|告诉|回复|转告|据称|声称|(?<!总的来)(?<!总体来)说|以下|如下|公司|集团|股份|大学|医院|先生|女士|老师|师傅|院长|校长|经理|总监|董事|主任|同学"#
    ].joined(separator: "|"))
    private static let infixOne = try! NSRegularExpression(pattern: #"([捋理过看查聊想议谈提讲试瞧问比对做跑走排写])一\1|一下|一遍|一起|一致|一样|一般|一块儿"#)
    private static let topics = try! NSRegularExpression(pattern: #"方案|产品|技术|流程|工作|问题|业务|进度|项目|资料|客户|规划|文档|订单|计划|报告|软件|附件|市场|数据|主题|需求|部门|会议|标准|资源|服务|系统|功能|设计|看法|意见|建议|规则|信息|文件|用户|团队|平台|材料|企业|新闻|模型|任务|领域|结果|目标|名称|地址|结论|内容|办法|政策|风险|责任|职责|目的|原因|效果|物品|权限|资金"#)

    static func tokens(_ text: String) -> [String] {
        text.isEmpty ? [] : analyzer.words(text)
    }

    static func safeClause(_ text: String) -> Bool {
        guard (2...96).contains(text.utf16.count), (2...96).contains(text.count) else { return false }
        let range = NSRange(location: 0, length: text.utf16.count)
        guard protected.firstMatch(in: text, range: range) == nil else { return false }
        if text.contains("一") {
            let rest = infixOne.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            guard !rest.contains("一") else { return false }
        }
        return !analyzer.hasName(text)
    }

    // Function words form an open grammar with at most one lexical action.
    // Unknown content words fail closed, even next to a familiar request prefix.
    private static let particles: Set<String> = [
        "我", "你", "您", "我们", "咱们", "大家", "这边", "这块", "这儿", "这里", "先", "再", "就", "来", "要",
        "想", "可以", "需要", "请", "麻烦", "辛苦", "烦请", "劳烦", "帮忙", "帮", "把", "回头",
        "一起", "接下来", "先来", "先把", "顺便", "还是", "觉得", "希望", "简单", "先行", "继续",
        "尽量", "重点", "主要", "整体", "具体", "稍微", "大致", "稍后", "一下子", "尽快", "大概"
    ]
    private static let simpleVerbs = Set("看查捋理聊谈试问想议过走讲写对排跑做比瞧提")
    // Productive compound verbs not represented in every OS dictionary.
    private static let compound = try! NSRegularExpression(pattern: #"^(?:落[地实]|实施|[对拉]齐|[理捋]顺|[看弄理厘划]清|[梳整]理|复[核盘查]|[核校]对|[优细简强深]化|[跟推促]进|确[定认]|沟通|讨论)$"#)

    private static func verb(_ word: String) -> Bool {
        if word.count == 1 { return word.first.map(simpleVerbs.contains) ?? false }
        guard word.count == 2 else { return false }
        if word.first == word.last { return word.first.map(simpleVerbs.contains) ?? false }
        if compound.firstMatch(in: word, range: NSRange(location: 0, length: word.utf16.count)) != nil { return true }
        return analyzer.actionLike(word)
    }

    static func safeFragment(_ part: String) -> Bool {
        guard (2...14).contains(part.count), safeClause(part),
              topics.firstMatch(in: part, range: NSRange(location: 0, length: part.utf16.count)) == nil else { return false }
        if removable(part) { return true }
        let words = tokens(part)
        // Conversational frames are reusable across topics. Never accept the
        // topic itself merely because the beginning sounds conversational.
        if part.range(of: #"^(?:我|咱们|我们|你|您)?(?:这边|这块|这里|这个|那个|这件|那件)(?:的)?(?:事|事儿|事情|想法|意思|考虑)(?:是|就|先)?$"#, options:.regularExpression) != nil {return true}
        if part.range(of: #"^(?:我|我们|咱们)?(?:想|希望|觉得|建议)?(?:再|先|一起)?(?:把|来|去)?(?:好好|仔细|简单)?(?:再|先)?(?:聊|捋|理|讲|谈|查|想|试|做|跑|走|过|看|问)(?:一遍|一下|下)$"#, options:.regularExpression) != nil {return true}
        var i = 0
        while i < words.count && particles.contains(words[i]) {
            if i + 1 < words.count && ["一", "一下", "下"].contains(words[i + 1]) { break }
            i += 1
        }
        if i == words.count { return true }
        let action = words[i]
        guard verb(action) else { return false }
        let suffix = words.dropFirst(i + 1).joined()
        return suffix.isEmpty || suffix == "一下" || suffix == "下" || suffix == "一遍"
            || suffix == action || (action.count == 1 && suffix == "一" + action)
    }

    /// Deletion is intentionally much narrower than recognition. No fuzzy,
    /// substring or similarity matches, and no subject, condition or negation.
    static func removable(_ part: String) -> Bool {
        switch part {
        case "首先", "其次", "综上所述", "总的来说", "总体来说", "然后", "总之", "总而言之", "综上", "接下来":
            return true
        default: return false
        }
    }
}
