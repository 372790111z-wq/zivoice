# 首句机器回读确认（2026-10-29）

目标：解决203真人首句实际已自动输入但机器持续unexpected_value_change，保留已验收识别与完整整理、速度及音乐/HUD。该次首句534ms识别、610ms完整整理、346ms回读，含2461ms诊断共4023ms；第二句普通流程836ms且机器确认，用户确认两句实际输入和AirPods音乐/HUD正常。

当前已知：203延长到完整9轮读取仍未确认，仅延时不足以解决；原记录没有输入框快照，不能断言根因。假设AXValue的显示表示与可编辑文本范围不一致，新增严格一致性读法和无正文标量证据来验证。

最小变更：Focus.swift原一次AX批量读取加AXNumberOfCharacters和AXPlaceholderValue；一致的AXValue直接使用，不增加范围查询。矛盾时只接受独立参数化完整文本范围、声明字符数、UTF16选区全部自洽的结果。非空AXValue只有同时匹配占位符、零字符、零选区和成功空范围读取才可视为空。真实同名正文、缺失字符数、空范围本身、截断、未知均不可作为丢弃正文的理由。焦点、一次粘贴、原有限等待与取消不放宽。

新增deliveryRun.readback可选整数映射，只有长度、选区、来源编码和布尔证明，不存AX正文、占位符或正文哈希；旧记录向后兼容。快照相等只比较可编辑值/选区/可核验性，不因诊断字段变化误报用户编辑。

41项输入专项通过；新边界测试发现Swift空Range可落在半个surrogate，因此统一显式UTF16边界校验后才继续。拒绝的候选未启用。ASR、完整整理、采集、HUD和App流程源码逐字保持203不变。

215项整包自检通过，固定签名DR与203一致，严格签名、冻结源码、4份web/Python资源及14份PRD全文一致性通过。用户已明确允许取消原会话并切换。当前核对原会话已标记cancelled，退出旧版后按既有策略清理临时音频；215版已换入build/ZiVoice.app。取消记录仅导出状态元数据，不导出正文。真实重启首句机器确认与速度仍待验收，不能用夹具宣称已修复。

性能核验：1000次CPU-only短文本快照/预期值计算平均2.28微秒，4096 UTF16单元66.15微秒，正常快照额外范围查询0；不代表AX跨进程或真人总耗时。当前203已只读备份并严格验签至build/previous/ZiVoice-before-first-readback-20261029.app，在用户确认后才退出并切换；稳定路径原203同时保留于build/first-readback-20261029/replaced203.app。


恢复方式：正常退出215，保留当前包后将build/previous/ZiVoice-before-first-readback-20261029.app复制回稳定路径；配置无须改变。源码前快照build/first-readback-20261029/before，冻结哈希、签名和测试保留。PRD及20261026标注版本不变，14份全文核对通过。无Git仓库、无远端写入或发布，未安装额外依赖或改变权限。

当前真人验收待重启首句。215只修正表示一致性核验，并追加标量证据；尚不能把占位符假设写成已确定根因，也不能把夹具通过写成本人输入通过。

证据：build/first-readback-20261029/self-test.json（215项）、delivery-probe.json（41项）、readback-performance.json（CPU-only）、validation.json、activation.json、cancelled-session.json、frozen-source-sha256.json。审查：/Users/muyz/.codex/reviews/20261029-184211-049-zivoice-first-readback-canonical-snapshot.md。

运行核验：稳定路径215已启动，真实设置页确认识别和完整整理均就绪、麦克风/辅助功能/输入监控均已授权。额外识别对照关闭，主窗口已关闭，尚无重启后新记录。配置、既有记录ID及词典回读保留，已取消会话的自有临时音频不存在。下一条作为普通速度和首次机器回读验收。

2026-10-29收工：用户明确明天再测，215真人首句验收仍pending。源码与脱敏自动检查证据同步计划见docs/HANDOFF.md；旧叙述“无Git仓库/无远端写入”指本轮修复执行时的历史状态，GitHub同步另行授权并单独记录。
