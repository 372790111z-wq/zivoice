# 首句空行转换核验（2026-10-30）

215重启后的公开测试记录014BBBCD-E6EA-455E-ACFF-34E4C5431E0E：原始识别与完整整理均为“明天中午十二点十五分开会，预算是一千零八元零六分，请不要转账。”。用户确认原样自动出现、音乐与提示条正常。ASR600ms、完整整理766ms、输入回读351ms、停止后总1778ms。成功录音CAF/WAV不存在且audioPath已清除。机器仍unconfirmed/unexpected_value_change，不能改写这条历史为机器成功。

标量证据：前AXValue/声明字符数均1，选区0/0；后全文31UTF16且等于本次输入，光标31/0，预期却32。由此确认严格预期值比实际全文多一个输入前字符，但215没有记录其类别，不能断言它是换行。targetMetadata为AXTextArea而webEditor=false，因此依赖Web祖先标签的初始候选不适用，启用前已拒绝。

246候选只改Focus.swift、TextDelivery.swift和输入专项。新增一个与普通严格整值匹配分开的空行转换核验：必须明确多行AXTextArea、原值恰好单LF、声明计数1、选区0/0、独立完整AXStringForRange也恰好单LF，才产生emptyLineProven。原快照与expectedValue保留原LF，不做trim或删除。交付后必须全文严格等于本次插入、声明计数精确匹配、光标恰好在末尾，且焦点仍是同一元素，方可标记inserted/readback_empty_line_normalized。只限一次native_paste普通插入，不用于改写选区。原普通全文匹配路径保持readback_matched。

真实正文、空格、Tab、CR、零宽字符、对象字符、多个换行、缺失计数、独立范围不支持/空/不一致、部分结果、额外文字、错误光标、焦点变化均不允许通过该规则。证据只增singleLF、multilineEditor、emptyLineProven及范围状态枚举；不落盘输入框正文、任意字符编码或正文哈希。范围状态0未查询、1精确LF、2不支持/失败、3其他结果。若真实单字符不是LF，仍保持未确认。

对抗复核与验证：72项输入专项和246项整包检查通过，覆盖上述拒绝边界、一次写入、剪贴板、取消及Unicode原有保护；URLProtocol网络夹具未发远程请求。早期整包编译因测试源码在编译期间变化被编译器拒绝，未启用；最终冻结源码后重新编译并检查通过。ASR、完整整理、音频、HUD、App流程和全部web源码相对215逐字不变，14份PRD全文仍与原PRD一致。CPU-only短文本快照/预期值计算约2.89微秒，普通额外范围查询0；不代表AX跨进程或真人耗时。单LF候选额外范围查询有既有AX超时边界，不新增等待轮次。

固定签名DR与215一致，严格深度验签通过。246构建SHA256为3420f24202cccf556cce4a8cf51e0f1d75dc1a3914b9593661e9eaed5fc67789，已在build/ZiVoice.app启动；设置页观察ASR及完整整理均就绪、三项原权限有效、额外识别对照关闭。配置与词典摘要、原记录ID回读保留。215保留在build/previous/ZiVoice-before-empty-line-20261030.app及build/first-readback-20261030/replaced215.app。恢复时正常退出246、保留当前包后复制215回稳定路径，不改模型或历史。

启动时状态（随后真人结果见末节）：候选实现、审查、夹具及启动核验完成；当时246重启首句真人验收仍pending，不能用215的人为确认或246夹具宣称真实首句问题已解决。下一次仍用同一公开短句，以singleLF/独立范围状态和deliveryRun.reason判断是否实际覆盖。PRD与20261026标注版本不变；没有安装依赖、改变权限、上传音频或写远端。

本机证据：build/first-readback-20261030/内human-215-first.json、self-test.json、delivery-probe.json、validation.json、activation.json、source-final-sha256.json、readback-performance.json。审查记录：/Users/muyz/.codex/reviews/20261030-145311-859-zivoice-first-readback-empty-line-20261030.md。


## 246重启首句实测结果

记录8AFCFF05-8FD7-4397-B216-065A3832BBBA是准备基线后唯一新记录，活动二进制和冻结源码哈希一致。原始识别/最终完整整理均与上述公开测试句逐字一致，用户在聊天中回传相同测试句。原目标com.openai.codex/AXTextArea保持same_element；机器inserted/readback_empty_line_normalized。before_singleLF=1、before_emptyLineProven=1、before_emptyLineRangeStatus=1，证明本次输入前确实是原值和独立完整范围均为单LF；后全文31UTF16严格等于插入，声明字符数31、光标31/0，符合限定转换。215历史记录依然保留原未确认结果，不倒推其字符类型。

ASR746ms、完整本机整理473ms、输入90ms，停止后总1380ms；模型/凭据额外等待0，无额外ASR对照。上一轮215同句总1778ms、输入351ms，本次总计少398ms；两个样本不能推断普遍或稳定的速度改善。成功自有CAF/WAV均不存在，audioPath已清除。音乐与HUD在上一轮215由用户确认正常，本轮246未单独再次询问；相关源码逐字未变，不把旧主观反馈写成本轮实测。

当前结论：这一场景下，重启后首句识别→完整整理→Codex输入→机器回读和音频清理通过。此空行差异在本次有直接标量证据；不同编辑器、更多语料及长期耗时分布不在单次验收范围。无需重编译或改模型；源码、交接及可携带测试结果按用户随后要求纳入GitHub同步，提交编号以包含本记录的Git日志为准。实测证据build/first-readback-20261030/human-246-first.json。

可携带证据：[本轮测试与审查](../validation/20261030/README.md)。导出使用字段白名单，不包含模型服务本机路径/端口、无关历史、输入框原正文或音频；完整本机证据不上传。
