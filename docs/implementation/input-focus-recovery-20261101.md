# ZiVoice 输入焦点读取恢复（2026-11-01）

后续交付：本轮源码与同一冻结应用的自用DMG已同步原私有GitHub，详见[最新P0补验与回执](../validation/20261101/p0-completion/README.md)。本文保留该实现阶段当时的状态，不以旧“未推送/待确认”覆盖后续实证。

用户报告Codex中有时识别后文字未出现，不确定是否点击过别处。此项按既有已确认PRD的自动输入缺陷修正，不改ASR/完整整理/音频/HUD/剪贴板来源标记/严格文字匹配，也不重新定义输入安全规则。

## 证据与边界

本机v0.3-8一条Codex记录模型均成功，但AX焦点读取-25204，旧代码将所有查询错误归成focus_changed，未发送编辑。另一条已发粘贴但回读意外变化，保持unconfirmed，不能据此断言没输入或已经成功。用户不能确定是否动过焦点，不能归咎用户。外部Chrome另有已发粘贴回读未变的记录，本轮没有接管日常Chrome、读取其页面或把它当Codex同一根因。

Apple [AXUIElement说明](https://developer.apple.com/documentation/applicationservices/axuielement_h)及本机SDK AXError.h将cannotComplete(-25204)解释为消息失败、应用忙或无响应等，不能证明元素已更换。它不保证是暂时性，因此重读必须有上限、耗尽仍失败。

## 最小修复

- `native/Focus.swift`：结果区分原元素相同、实际目标更换、可重读的cannotComplete与其他不可读；AX调用前后均核对原应用仍在前台，CFEqual仍要求录音开始时的同一元素。
- `native/TextDelivery.swift`：仅cannotComplete最多额外重读两次，每次40ms异步间隔；正常一次读取即返回，不添加固定等待。真实应用/元素改变立即停止，权限/其他错误不重试，持续不可读记focus_unavailable。
- `native/TextDeliveryTests.swift`：模拟短暂/连续超时、恢复前实际换焦点、非重试错误、取消、发出编辑后焦点查询失败；每种最多一次编辑，未知仍不确认、不AX补贴、不追随新焦点。

只重读焦点，绝不重新捕获/激活应用、不改选区、不重发已发送粘贴。beginPaste内的同步最后检查仍保守失败，不以重试为由跳过。额外计数存入既有timings的focusRetryCount，不保存输入框正文。未解决的其他unexpected_value_change/readback_not_confirmed继续保持未知，不能把此修复声称为全部输入间歇故障根因已穷尽。

## 候选与验证

候选`build/input-recovery-20261101/ready/ZiVoice.app`，固定签名、随包环境和54源哈希通过。相对已验收spoken v0.3-8仅上述3个Swift文件改变，识别/整理/音频/HUD/web业务逐字不变；无模型/依赖安装或下载。320项应用检查通过（312基线加8焦点场景），模型仍保留完整一次本机整理。夹具通过不冒充真实Codex瞬态超时复现。

旧spoken PID55996正常退出，新候选主PID99851。自然档、三项权限与两模型就绪均实际核对，主窗口收起，等待用户实体快捷键/说话测试；工具不操作Codex自身。原包和配置保留，回滚需正常退出新候选再启动旧spoken。

## 同时进行的页面需求

用户要求按语音识别/AI整理/翻译三用途分开显示全模型名、本机/云端与各自配置入口，四档只在整理之下；并要求历史列表常驻复制按钮与准确交付状态。已更新隔离HTML原型`prototypes/model-settings-refresh/`，历史复制是模拟反馈，不接触系统剪贴板。正式PRD/业务界面仍等待独立Gate，当前输入候选不包含新UI。没有推送或重建DMG。

## 当前现场补充

候选已启动后3条用户自行使用Chrome的记录严格回读通过，私人正文不入审查材料；没有工具接管Chrome。随后公开Codex测试48AABB2B为card/method none/focused_element_changed、614ms，未触发cannotComplete重读。用户先选“自动出现”，追问后明确自己点了别处；本条是焦点保护正确生效，不算自动输入通过，最初的AX读取失败仍独立看待。当前等一次不移动原输入框的复测，不再改代码或操作桌面以免干扰。
