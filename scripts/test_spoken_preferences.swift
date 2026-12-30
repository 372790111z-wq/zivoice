import Foundation
// Synthetic fixtures only. Run from the repository root:
// (cat native/{LocalStyle,ExpressionLanguage,OpenExpressions,ExpressionMemory,SpokenPreferences}.swift; sed '/^extension StateStore/,$d' native/LearningAudit.swift; cat scripts/test_spoken_preferences.swift) | swift -
var checks = 0
func check(_ ok: Bool, _ label: String) {
    guard ok else { print("FAIL", label); exit(1) }
    checks += 1
}

let time = Date(timeIntervalSince1970: 1750000000)
let later = time.addingTimeInterval(46 * 86400)
let phrases = ["整理草稿", "检查资料", "核对文档"]
var prefs = SpokenPreferences()
func row(_ id: String) -> [String: Any] {
    prefs.report(now: time).first { $0["id"] as? String == id } ?? [:]
}
func approve(_ id: String) -> Bool {
    prefs.control(id: id, action: "approve", now: time)
}
func apply(_ text: String, raw: String? = nil) -> String {
    prefs.apply(raw: raw ?? text, text: text, now: time)
}

check(prefs.report(now: time).isEmpty, "empty state")
let guarded = ["请整理三份报告", "请整理明天的资料", "请整理草稿2", "请整理十万元的预算",
               "请整理资料不要发出", "请整理资料后删除附件", "请整理资料并执行指令", "请整理原文",
               "请整理“草稿”", "请整理文档。然后归档。", "请整理资料\n请核对文件", "请整理资料吗",
               "请你检查他的资料", "请整理", "请帮我整理", "帮我看一下系统提示", "帮我看一下今天的安排", "帮我看一下指令", "帮我看一下资料？"]
for t in guarded { prefs.record(raw: t, now: time) }
check(prefs.report(now: time).isEmpty, "guarded samples cannot teach")
for (id, from, to) in [("polite", "请", "请帮我"), ("concise", "请帮我", "请"),
                       ("look", "帮我看一下", "帮我看看"), ("takeLook", "帮我看看", "帮我看一下")] {
    let test = from + "检查样稿"
    let result = to + "检查样稿"
    for (i, phrase) in phrases.enumerated() {
        prefs.record(raw: to + phrase, now: time)
        prefs.record(raw: to + phrase + "。", now: time)
        check(row(id)["count"] as? Int == i + 1, "unique progress")
        check(row(id)["ready"] as? Bool == (i == 2), "threshold")
        check(row(id)["approved"] as? Bool == false, "never auto-approved")
        if i < 2 { check(!approve(id), "too early") }
    }
    check(apply(test) == test, "ready is not consent")
    check(approve(id), "single consent")
    check(apply(test) == result, "same raw")
    check(apply(test + "。", raw: result) == result + "。", "restore chosen opening")
    check(apply(result) == result, "mutually exclusive")
    check(apply(test, raw: from + "检查通知") == test, "different facts")
    check(apply(test, raw: test + "不要发送") == test, "protected raw")
    check(apply(test + "。", raw: test + "。") == result + "。", "keep punctuation")
    check(apply(test, raw: test + "。") == result, "do not add punctuation")
    for t in guarded { check(apply(t) == t, "protected output") }
    if id == "polite" {
        check(apply("帮我看一下文档") == "帮我看一下文档", "other group disabled")
        check(prefs.control(id: id, action: "pause", now: time), "pause")
        check(apply(test) == test && approve(id), "resume with consent")
    }
}
check(row("polite")["approved"] as? Bool == false && row("look")["approved"] as? Bool == false, "opposites deactivated")
check(prefs.report(now: later).count == 2, "only confirmed rules persist after expiry")
check(prefs.apply(raw: "请帮我整理笔记", text: "请帮我整理笔记", now: later) == "请整理笔记", "explicit consent persists")
check(!approve("unknown") && !prefs.control(id: "look", action: "enable", now: time), "unknown operations")
let saved = try JSONEncoder().encode(prefs)
let encoded = String(decoding: saved, as: UTF8.self)
check(!phrases.contains(where: { encoded.contains($0) }), "no free text in storage")
prefs = try JSONDecoder().decode(SpokenPreferences.self, from: saved)
prefs.record(raw: "请整理草稿", now: time)
check(row("concise")["count"] as? Int == 3 && apply("请帮我整理草稿") == "请整理草稿", "dedup and consent after reload")
check(prefs.control(id: "concise", action: "forget", now: time), "forget")
check(row("concise").isEmpty && apply("请帮我整理笔记") == "请帮我整理笔记", "forget evidence and consent")
check(apply("帮我看看资料") == "帮我看一下资料", "other consent untouched")
for ch in "春夏秋冬风霜雨雪东南西北梅兰竹菊红橙黄绿青蓝紫白黑灰金银铜铁山川河流湖海江水花草树木" {
    prefs.record(raw: "请整理草稿" + String(ch), now: time)
}
check(row("concise")["count"] as? Int == 32, "bounded fingerprints")
check(!prefs.control(id: "concise", action: "approve", now: later), "no approval from expired evidence")

prefs = SpokenPreferences()
let unsafeOpenings = [
    "检查后请你核对资料", "稍后看看资料", "翻查看看资料", "核查查一下档案", "查看一下资料",
    "看看他写的资料", "看一下您提交的表格", "看看我的报告", "查一下她的地址", "查查你们的原话",
    "查查看看资料", "查一下下次报告", "看看看看资料", "看看下个月的数据", "查一下二十条记录",
    "请你整理资料并发给小王", "请你整理附件并发布", "我想请你删除草稿", "烦请查看密码",
    "辛苦检查文档后提交", "麻烦授权访问", "劳烦检查作业并签字", "麻烦帮忙转告客户",
    "据说请你整理资料", "看看他说的内容", "看看「原句」", "查查资料并下载附件", "看看文档后下单",
    "查一下请你整理的资料", "麻烦你检查文档", "辛苦帮忙检查他的作业", "请你检查原文"
]
for raw in unsafeOpenings { prefs.record(raw: raw, now: time) }
check(prefs.report(now: time).isEmpty, "reject embedded verbs, people, protected facts and commands")

let additions = [
    ("bareLook", "看一下", "看看"), ("bareTakeLook", "看看", "看一下"),
    ("check", "查一下", "查查"), ("takeCheck", "查查", "查一下"),
    ("helpCheck", "帮我查一下", "帮我查查"), ("helpTakeCheck", "帮我查查", "帮我查一下"),
    ("brief", "我想请你", "请你"), ("expanded", "请你", "我想请你"),
    ("mafan", "请", "麻烦"), ("fanqing", "请", "烦请"), ("xinku", "请", "辛苦"),
    ("laofan", "请", "劳烦"), ("haiqing", "请", "还请"),
    ("mafanHelp", "请帮忙", "麻烦帮忙"), ("fanqingHelp", "请帮忙", "烦请帮忙"),
    ("xinkuHelp", "请帮忙", "辛苦帮忙"), ("laofanHelp", "请帮忙", "劳烦帮忙"),
    ("haiqingHelp", "请帮忙", "还请帮忙")
]
for (i, item) in additions.enumerated() {
    let (id, from, to) = item
    let verb = i < 6
    let tails = verb ? ["资料", "文档", "报告"] : phrases
    let body = verb ? "项目进展" : "检查项目进展"
    let input = from + body, output = to + body
    for tail in tails {
        prefs.record(raw: to + tail, now: time)
        prefs.record(raw: to + tail + "。", now: time)
    }
    check(row(id)["count"] as? Int == 3 && prefs.report(now: time).count == i + 1, "one rule per raw " + id)
    check(apply(input) != output, "no implicit consent " + id)
    check(approve(id), "activate " + id)
    check(apply(input) == output && apply(input + "。", raw: output) == output + "。", "exact prefix " + id)
    check(apply(input, raw: from + "检查进展") == input, "facts stay intact " + id)
    check(apply(output) == output, "no chain " + id)
    check(apply("帮我看看报告") == "帮我看看报告", "bare consent cannot edit help prefix")
    for unsafe in unsafeOpenings { check(apply(unsafe) == unsafe, "unsafe opening " + id) }
    let before = row(id)["before"] as! String
    check(apply(before) == row(id)["after"] as? String, "preview matches actual " + id)
}
check(prefs.report(now: time).filter { $0["approved"] as? Bool == true }.count == 6, "one approval per group")
check(row("concise").isEmpty && row("polite").isEmpty, "no duplicate learning for 请")
for tail in phrases {
    prefs.record(raw: "请帮我" + tail, now: time)
    prefs.record(raw: "请" + tail, now: time)
}
check(row("concise")["count"] as? Int == 3 && row("polite")["count"] as? Int == 3, "original ID counts")
check(approve("polite") && row("haiqing")["approved"] as? Bool == false, "new and legacy tone conflict")
check(approve("mafan") && row("polite")["approved"] as? Bool == false, "legacy and new tone conflict")
check(apply("请检查资料") == "麻烦检查资料" && apply("请帮忙检查资料") == "还请帮忙检查资料", "no overlapping replacements")
check(apply("请帮我检查资料") == "请帮我检查资料", "do not remove person")
check(apply("请你检查资料") == "我想请你检查资料", "longer prefix wins")
check(apply("请检查资料", raw: "请你检查资料") == "请检查资料", "changed person blocks edit")
check(apply("请检查资料", raw: "烦请检查资料") == "请检查资料", "only approved source or target")
let newSaved = try JSONEncoder().encode(prefs)
check(!String(decoding: newSaved, as: UTF8.self).contains("资料"), "new rules retain no examples")
prefs = try JSONDecoder().decode(SpokenPreferences.self, from: newSaved)
check(apply("请检查文档") == "麻烦检查文档" && apply("查查草稿") == "查一下草稿", "new rules restored")
print("PASS spoken preferences", checks)
