# 主聊天空框适配与平滑整胶囊 · 2026-11-09

## 18:47 原始提示文字分支真人通过

新建聊天补测034B41F3，现用48996f8，用户确认无待确认。实际before_rawUTF16=13、主聊天marker类型2、composerPlaceholder=1、structureFailure=0、probeStep=5、displayPrefixProven=1；12字显示提示加空换行经字段归属及非editable叶子证明后，最终全文读回15字、光标15，status=inserted、reason=readback_empty_line_normalized。**本次真正覆盖此前失败分支，当前Codex 26.1103.41825/25679可以记为该问题修复并验收。** 不是仅凭after等于输入或隐藏提示。

ASR349ms、完整自然整理179ms、交付52ms、停录后总774ms。原始ASR包含三点→不对→四点的明确改口，整理最终“今天下午四点开会，请不要转账。”；本轮用户未单独确认实际语音逐字稿，所以不外推为ASR逐字准确率验收。上一轮进度体验已由用户确认正常。成功音频按原策略删除；其他临时录音不清理。日志输出内置扬声器音量0，不新增蓝牙音乐专项通过结论。

代码、签名和模型保持冻结；无新构建或安装。当前两项修复的证据已齐；未知版本仍拒绝自动套用标记。本轮交付分支为 `codex/stage-feedback-readback`，同步记录见 `github-sync.json`；未合并 main，也未更新DMG。此前“待13字分支”说明均为历史阶段。详见human-composer-acceptance.json。


## 历史现场记录：真人结果更新（18:44）

用户反馈首句无待确认、体验正常。公开测试句原始识别与最终整理均逐字正确；完整自然整理成功。机器status=inserted、reason=readback_empty_line_normalized；本次走unicode_after_unposted_paste，未发粘贴后的安全备用输入。识别414ms、完整整理394ms、输入校验86ms、停录后合计1119ms，录音5.568秒。没有用较短录音对较长旧样本宣称稳定提速。

**边界：** before为单LF，独立范围证明通过；没有进入13字显示前缀/新composer标记分支，所以原先失败分支仍待“新建聊天原始空框”复测。用户反馈进度体验正常，本轮原生观感可记录通过；输出日志为内置扬声器48kHz、音量0，前中后不变，不扩大成蓝牙音乐专项通过。后续两条追加回读成功；另有短空录失败和无可编辑目标结果卡，不误记为输入成功。发现4个其他临时音频文件，原样保留，没有清理授权。详见human-acceptance.json。


**安装状态更新（18:33）：** 用户批准后现用已切换48996f8；原9dba470保留 `build/composer-proof-smooth-fill-20261109/previous/ZiVoice.app`。退出前后临时录音为空，未删音频。现用哈希、唯一主进程、签名及安装后运行环境通过；三项授权保持，ASR/本机完整整理已就绪，自然档保留。等待当前Codex首次空框真人测试及平滑进度/音乐体验，不称已最终验收；未推送/更新DMG。以下未安装为此前候选阶段。


冻结候选 `48996f8b11d2de85821f381142aecd9b24304ba8edec61a8095c4a44513a7c34`，位于 `build/composer-proof-smooth-fill-20261109/self-use/ZiVoice.app`。696项唯一检查、deep strict签名、内置运行环境及source manifest通过。尚未安装；现用9dba470。未提交/推送、未更新DMG。

## 当前证据和真正问题

用户确认9dba470首条待确认、后续正常，进度显卡顿。本轮首条38DF4C6E：before13、after72、inserted72、expected85；same_element，failure6。ProseMirror、唯一子节点、editable属性通过，通用prosemirror-placeholder不匹配。识别1258ms、完整整理1502ms、交付424ms、停录后总3608ms；后两条完整回读通过，分别4075ms和1946ms，字数不同，不能据此声称提速。证据只存计数、状态和耗时，不复制私人正文。

实际ASAR审计找到主聊天placeholderPlugin：唯一paragraph且content.size为0才发class=placeholder。此前审计的prosemirror-placeholder属于通用编辑器，并非主聊天标记。新代码只在精确com.openai.codex/26.1103.41825/25679允许主聊天标记；旧已审计版本不扩大。静态源码与live failure6支持适配方向，但现场具体class仍需候选真人验证。

## 修复及对抗性验证

1. Focus保留唯一段落、owned marker、非editable显示leaf与全文一致、caret0、稳定复读和严格结果回读。主聊天/通用标记二次读取必须一致；双标记歧义拒绝。不按长度13或after==结果认定空框，不重贴。
2. 实际原生FocusTarget对自建隔离Chromium页面：主聊天CSS提示17字符（16提示+LF）经严格证明规范化为空行，输入后emptyLineReadback=true；snapshot约2.22ms，after约0.99ms。provider身份在夹具中模拟；这是原生AX与生产Focus路径的对照，不是当前Codex真人验收。
3. 相同16字真实草稿，无占位标记，保持非空；故意全选覆盖后fullReadback=false且emptyLineReadback=false，未误报。未知版本、混配版本、多子节点、缺API、外来marker、前导真实文本及只读chip等既有反例保留，新增主聊天标记测试。
4. HUD原160ms三级跳造成明显停顿。改为从当前presentation可见宽度用1.6秒缓动追赶已完成步骤，首次从0开始；模型值仍只在真实阶段变化。填充内部低对比高光连续向右活动，裁切在灰色内部，不增长完成比例、不改业务计时、不阻塞输入。
5. 重复阶段、高光跨阶段起点、逆序通知、全高度裁切、结束清理、减少动态效果、新任务和原波形测试通过。原生静态截图已查；自有浏览器原型100/350ms宽度2.156/7.531px，切下一阶段11.266px，重复不重启，结束隐藏；没有用原型冒充原生动态真人验证。独立测试页已关闭。

相对9dba470仅Focus/RecordingHUD及两份对应测试变化。ASR、完整整理、音频、Fn、剪贴板和模型请求均保持。不读取/接管Codex UI、不留新音频、不上传。没有因此重编译或切换现用包，候选独立构建。

## 历史候选阶段待办（已由上方18:47验收覆盖）

安装需用户针对这份候选确认；再测当前Codex真正默认提示空框的首次口述，读取displayParagraphContractKind、displayPrefixProven、expected/after及交付状态。完整整理、原生动画、音乐和首次体验需要真人，不宣称已最终修复。现用包保留；备份目标 `build/composer-proof-smooth-fill-20261109/previous/ZiVoice.app`。
