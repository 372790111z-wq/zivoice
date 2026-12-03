import Foundation
import NaturalLanguage

/// Two conversational constructions that span complete utterances. Subject,
/// addressee, option names, and embedded identifiers are always source text.
enum NaturalTechnicalSpeech {
    private struct Part {
        let words: String
        let stop: String
        var original: String { words + stop }
    }
    private static let pause = ["，", ","]
    private static let ask = ["？", "?"]
    private static let literal = #"[“”‘’「」『』《》\x22\x60<>【】\n]|转述|逐字|台词|照抄|按原样|前面这句话|占位符|代称|外号|绰号|名叫|两个谁|反问|双关"#
    private static func capture(_ words:String, _ regex:String) -> [String]? {
        guard let pattern = try? NSRegularExpression(pattern:regex),
              let hit = pattern.firstMatch(in:words,range:NSRange(words.startIndex...,in:words)) else { return nil }
        let ns = words as NSString
        return (0..<hit.numberOfRanges).map { hit.range(at:$0).location == NSNotFound ? "" : ns.substring(with:hit.range(at:$0)) }
    }
    static func rewrite(_ source: String) -> String? {
        guard (22...650).contains(source.count), capture(source, literal) == nil else { return nil }
        var parts:[Part] = [], pending = ""
        for ch in source {
            if "，,。；;！!？?".contains(ch) {
                guard !pending.isEmpty else { return nil }
                parts.append(Part(words:pending,stop:String(ch)))
                pending = ""
            } else { pending.append(ch) }
        }
        if !pending.isEmpty { parts.append(Part(words:pending, stop:"")) }
        return relatedQuestions(parts) ?? identifyResult(parts)
    }

    private static func relatedQuestions(_ parts:[Part]) -> String? {
        // A deictic topic, direct questions, an interrupted manner question
        // resumed as an actor question, and the speaker's distributive recap.
        guard parts.count == 6, pause.contains(parts[0].stop),
              let topic = capture(parts[0].words,#"^(?:那么|那)?((?:这|那)(?:一)?(?:块|部分|方面|件事|个问题|一段|个环节))(?:的话|呢|啊)?$"#),
              ask.contains(parts[1].stop), ask.contains(parts[2].stop),
              pause.contains(parts[3].stop), ask.contains(parts[4].stop),
              ["。","？","?",""].contains(parts[5].stop),
              let summary = capture(parts[5].words,#"^分别是(?:什么样的|怎样的)(?:这样)?(?:的)?(?:一个)?(逻辑|流程|机制|规则|步骤|安排|过程)$"#),
              // The preceding turns must themselves be direct questions,
              // rather than a quote, the speaker's own rejection or an example.
              capture(parts[1].words,#"^[^，。？！]{1,24}是(?:怎么|怎样|如何)[^，。？！]{1,18}的$"#) != nil,
              !hasSpeechOrScope(parts[1].words),
              let change = capture(parts[2].words,#"^((?:改成|换成|替换成|切换到|迁到|移到|调整为|设成|配置为|升级到|交给|换为|调成)(.{1,28}?))(是)((?:哪(?:一)?(?:块|个环节|个小组|个模块|个团队|一步|个部门|个岗位|个人)|谁)(?:去|来|负责)?[^，。？！]{1,14}的)$"#),
              !hasSpeechOrScope(change[1]), !hasSpeechOrScope(change[4]),
              capture(change[2],#"吗|是不是|能不能|哪|谁|时才|的话|之后|之前|以后|完成|的时候|方案的|步骤的|谁的"#) == nil,
              let resumed = capture(parts[3].words,#"^([^，。？！]{1,12}?)(完|完成|结束)(?:了)?(?:是|具体是)(?:怎么|怎样|怎么样)$"#),
              !hasSpeechOrScope(resumed[1]), onlyOperation(resumed[1]),
              let actor = capture(parts[4].words,#"^谁谁(.{1,20}?)(的)?$"#),
              !hasSpeechOrScope(actor[1]), !actor[1].hasPrefix("都"), !actor[1].hasPrefix("也"),
              !actor[1].hasPrefix("说"), !actor[1].hasPrefix("是"),
              actor[1].range(of:#"^(?:负责|确定|决定|确认|签字|审批|验收|复核|拍板|跟进|通知|登记|放行|核对|接手|安排|执行|交接|来(?:处理|做|定)|判断)"#, options:.regularExpression) != nil else { return nil }
        // Make each question's object explicit, but never assign validation
        // to the named destination: “改成 X” stays the change being checked.
        let header = "关于" + topic[1] + "，想分别弄清楚这几个问题的" + summary[1] + "："
        let second = change[1] + "这件事，" + change[3] + change[4] + parts[2].stop
        // Keep both interrogatives. The raw “怎么” is incomplete: do not
        // invent a procedure or assert that the following actor has approved it.
        let last = resumed[1] + resumed[2] + "后具体怎么做，" +
            (actor[2].isEmpty ? "由谁" + actor[1] : "是谁" + actor[1] + actor[2]) + parts[4].stop
        return header + parts[1].original + second + last
    }

    private static func hasSpeechOrScope(_ text:String) -> Bool {
        capture(text,#"不是|并非|不能|不要|不需要|没有|否认|假如|假设|如果|除非|要不是|才是|听说|据说|表示|声称|提到|让人|告诉|叫做|名字|谁的|也不|未必|没说|没问|(?:我|他|她|你|有人|他们|她们|我们)(?:之前|刚才)?(?:问|说|以为|猜|认为)|第.{1,2}遍"#) != nil
    }

    private static func onlyOperation(_ text:String) -> Bool {
        guard (1...7).contains(text.count), capture(text,#"^[\p{Han}]+$"#) != nil else { return false }
        let tagger = NLTagger(tagSchemes:[.lexicalClass]); tagger.string = text
        let range = text.startIndex..<text.endIndex
        tagger.setLanguage(.simplifiedChinese,range:range)
        let (tag,span) = tagger.tag(at:text.startIndex,unit:.word,scheme:.lexicalClass)
        // Many written Chinese operation names are tagged as both verb and
        // noun depending on their context. Keep this closed to one full word.
        return span == range && (tag == .verb || tag == .noun)
    }

    private static func identifyResult(_ p:[Part]) -> String? {
        guard p.count == 4, pause.contains(p[0].stop), pause.contains(p[1].stop),
              pause.contains(p[2].stop), ["。","！","!",""].contains(p[3].stop),
              let setup = capture(p[0].words,#"^((?:我|我们)(?:发现|注意到|观察到))((?:我|我们)(?:现在|刚刚|目前|这次)(?:用|选|打开|勾选|设置)的(?:是|还是).{2,44})$"#),
              !hasSpeechOrScope(p[0].words), !hasSpeechOrScope(p[1].words),
              let result = capture(p[1].words,#"^(但是|但|可是|不过)(它|它们|这个工具|这个程序|这个应用|这台设备)(出来的|给出的|给出来的|输出的|生成的|显示的|打印的|呈现的|导出的|画出来的|印出来的)(好像|似乎|看起来|大概|可能)?(还是|仍然是|仍是|依旧是)(?:原来的|原先的)(那个|那份|那张|那段|那句话)$"#),
              // The apposition must itself name original material and its
              // provenance. Other objects or a date such as 昨天 remain literal.
              let material = capture(p[2].words,#"^((?:我|我们|你|你们|她|他|他们|她们)(?:(?:刚才|刚刚|之前|原先|自己|亲口|亲自|昨天|当天|上周))?(说|讲|写|传|上传|提交|提供|发|寄|交|画|拍|录|输入|口述|念)(?:上去|过去|来|去)?的)(原话|原文|原稿|原件|原图|原片|原声|原版|原始文件|原始录音|原始图片|原始内容)$"#),
              // A noun followed by a new claim (“我的原稿，根本没传进去”)
              // is a separate topic, not proof it was the tool's output. The
              // closing predicate must actually concern editing that material.
              capture(p[3].words,#"^(?:根本|完全|一点|压根|压根儿|一直)(?:就|都|也)?(?:没有|没|未)(?:经过|被)?(?:整理|编辑|排版|修改|改写|重排|校对|润色|裁剪|裁切|调色|降噪|转写|翻译|重绘|标注|修整|修复|压缩)(?:过|好|完)?$"#) != nil,
              capture(p[3].words,#"我说的|不是指|不指|指的是|转述|其实是另|另一个才是|是猜的"#) == nil else { return nil }
        // “它出来的” can concern a physical product. Give it the clearer
        // textual verb only when both the configured setting and the resulting
        // material establish a text/image/audio output context.
        var verb = result[3]
        if verb == "出来的" {
            guard capture(setup[2],#"模式|功能|软件|工具|程序|接口|系统|版本|设置|选项|档位"#) != nil else { return nil }
            verb = "输出的"
        }
        let contrast = result[1] == "但是" ? "但" : result[1]
        return setup[1] + "，" + setup[2] + "，" + contrast + result[2] + verb + result[4] + result[5] +
            material[1] + material[3] + "，" + p[3].original
    }
}
