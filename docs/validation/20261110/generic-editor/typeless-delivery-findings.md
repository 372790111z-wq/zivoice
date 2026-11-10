# Typeless 输入与词典学习对照 · 2026-11-10

这是本机发行文件的静态检查，不是现场录入成功率测试；没有执行 Typeless 代码、读取账号或上传录音。

## 当前目标与证据范围

- 本机 `/Applications/Typeless.app`，版本 2.10.0。
- ASAR 内 `dist/main/index.js` 的 SHA256：`95eb2618e73cb225753a4197928b26168323c8f938cc555d63ddef1d5ab90b31`，逐字节匹配 ASAR 该成员声明。字符串表以受限字面量解析、算术旋转与静态替换解读；未 eval 或运行应用。
- `lib/input-helper/build/libInputHelper.dylib` SHA256：`ffb09811219dfa37a2a3a9c305fd1f7ccf6f8de738a001c7c23fd60955b1c079`。
- REA 全包严格检查发现解包的 better-sqlite3 原生组件声明哈希不一致；不将全包标为可信完整分析。上面主脚本单文件校验独立成立。全包 record-and-continue 分析未获得完成回执，已停止等待；不声称后端分析完成，不将其当作证据。
- 本机忽略目录保留解读文件 `build/generic-editor-20261110/typeless-main-2.10.0-decoded.js` 及反汇编 `typeless-input-helper.disasm`；第三方完整代码不进入 Git。

## 已确认的静态行为

1. 主脚本 `insertText` 包装调用原生 `libInsertText`；返回不为1则结束，为1则等待500ms后释放 isInserting。该包装内没有输入前后全文比较。
2. 原生导出 `_insertText` 在0x781c进入Swift实现；`performTextInsertion` 0x7a58保存剪贴板、写入字符串及 transient 标记，0x7bb8调用 simulatePasteCommand，然后0x7bd4返回1。模拟粘贴的异步闭包0xcf60起寻找V键，0xd0d0和0xd0fc派发Command+V按下/松开。该已审查输入路径不以回读全文成功作为返回条件；后续回调安排剪贴板恢复。
3. 词典编辑跟踪是独立链路：`startTrack` 获取上下文、要求存在可编辑字段，再调用 `includesRefinedText`。
4. `includesRefinedText` 对字段全文和结果分别去换行/部分零宽字符，再作 includes 包含检查。它不是“原全文＋本次插入＝新全文”的严格差分检查。
5. 该跟踪入口不满足条件会返回false并记录失败。满足后追踪修改；服务请求 `/user/traits` 可返回 auto_add_dictionary。这里只确认代码路径，不证明任何特定用户实际发送了数据。

## 能解释什么、不能解释什么

已审查路径把“发出粘贴”和“能否启动编辑学习”分开，所以不能把其没有显示 ZiVoice 式待确认提示理解为每次都已严格核验全文。界面其他分支、全产品所有输入路径以及实际运行成功率，未通过这次有限静态检查穷尽。

ZiVoice 当前强关联了交付成功和严格全文核验；通用AX里提示文字与真实readonly内容可能同形，导致实际文字已出现却仍未确认。后续用户以“那试试吧”批准分层方案，测试候选已新增独立 displayed 状态；静态调查当时尚未替换现用应用；后续1b89142安装与真人结果见同目录README。词典学习继续要求精确交付范围和原字段一致，不能照搬包含检查来判断新增词的归属。
