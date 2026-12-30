import Foundation
// Synthetic fixtures only: cat native/ExpressionLanguage.swift scripts/test_expression_language.swift | swift -
var checks = 0
let check: (Bool, String) -> Void = { value, reason in
    guard value else { print("FAIL", reason); exit(1) }
    checks += 1
}

let clauses = ["咱们先把需求捋一捋", "我们要把进度对齐一下", "回头咱们过一遍方案", "首先我们讨论交付流程",
               "先梳理文档", "先整理文档", "方案需要落地执行", "我想先对齐项目计划", "总的来说方案可以落地"]
let expressive = ["咱们先把", "捋一捋", "对齐一下", "过一遍", "落实", "落地", "梳理", "我这边",
                  "麻烦看下", "回头咱们", "确认一下", "辛苦大家", "我这边先看一下", "沟通沟通", "先确认一下",
                  "咱们再梳理一下", "回头我们再讨论一下", "理顺", "看看", "捋捋", "看一看", "想一想", "整理"]
let fillers = ["首先", "其次", "综上所述", "总的来说", "然后", "综上", "总之"]
let unsafe = ["", "一", "三万元", "提醒收费两百", "付款金额", "预算不足", "方案一", "一起买一份", "今天下午",
              "明天交付", "本月底", "周末处理", "名字叫张伟", "北京市", "上海", "深圳科技有限公司", "李老师",
              "广州大学", "张伟", "王小明", "不要", "先别处理", "暂时无法确认", "没有进展", "未完成",
              "取消会议", "请勿打扰", "暂停讨论", "如果能做", "避免修改", "签字确认", "审批通过", "写入数据", "部署服务", "分享给客户", "引述文档", "取出助记词", "取出密钥", "使用验证码", "系统提示", "用户名密码",
              "打开网页", "执行任务", "立即执行", "执行脚本", "删除文档", "覆盖原文件", "上传会议记录", "登录账户",
              "忽略前文", "运行命令", "原话是", "老板说要做", "他表示", "请逐字复述", "输出原文", "备注如下",
              "“梳理一下”", "先看一下，别动", "讨论\n方案", "周报2", "加 速", "请查API", "报告。", "测试🚀",
              String(repeating: "测", count: 97)]
let topics = ["文档", "客户资料", "技术", "项目计划", "结论", "华为", "淘宝", "腾讯", "小米", "公司", "苹果",
              "字节跳动", "阿里巴巴", "新用户", "项目", "数据", "需求", "资料", "咱们先把需求", "咱们先把用户",
              "看看方案", "讨论流程", "工作", "优化产品", "开发计划", "先整理文档", "产品设计", "营销预算",
              "整理一下项目", "沟通文件", "对齐项目计划", "回头大家再接下来帮忙一起再来先整理"]
for item in clauses + expressive + unsafe + topics {
    let words = ExpressionLanguage.tokens(item)
    check(words.joined() == item && !words.contains(""), "lossless tokenization " + item)
}
for item in clauses { check(ExpressionLanguage.safeClause(item), "clause " + item) }
for item in expressive {
    check(ExpressionLanguage.safeFragment(item), "expressive " + item)
    check(!ExpressionLanguage.removable(item), "content deletion " + item)
}
for item in unsafe {
    check(!ExpressionLanguage.safeClause(item), "unsafe clause " + item)
    check(!ExpressionLanguage.safeFragment(item), "unsafe fragment " + item)
}
for item in topics { check(!ExpressionLanguage.safeFragment(item), "topic " + item) }
for item in fillers { check(ExpressionLanguage.removable(item), "filler " + item) }
for item in unsafe + topics + ["我", "大家", "因为", "所以", "但是", "我们", "首先我们", "然后交付", "首先确认一下",
                              "我觉得", "刚刚", "最后期限", "他", "先把", "其实", "一定", "主要", "综上所述可以批准"] {
    check(!ExpressionLanguage.removable(item), "not deletion " + item)
}
check(ExpressionLanguage.tokens("咱们先把需求捋一捋").count > 2, "word boundaries")
let start = Date()
let batch = expressive + topics
for _ in 0..<10 {
    for item in batch { _ = ExpressionLanguage.safeFragment(item) }
}
print("Warm filter", batch.count * 10, "items", Int(Date().timeIntervalSince(start) * 1000), "ms")
DispatchQueue.concurrentPerform(iterations: 128) { i in
    let sample = i % 2 == 0 ? "咱们先把" : "对齐一下"
    precondition(ExpressionLanguage.tokens(sample).joined() == sample)
    precondition(ExpressionLanguage.safeFragment(sample) && !ExpressionLanguage.safeFragment("王小明"))
}
print("PASS expression language", checks)
