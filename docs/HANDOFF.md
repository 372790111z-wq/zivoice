# ZiVoice 交接 · 2026-11-13

## 2026-11-13 代码已合入main，新自用包已核验

代码、PRD/标注与三阶段验证资料已提交`f0a0f3c`，功能分支与main远端回读一致。新DMG封装已验收11de920，166.0 MiB，未重编译/重签/更换模型或运行库；现用应用未退出或替换。只读挂载、中文空格搬移、签名/运行库和769项检查通过；独立缓存首次准备41.34秒完成，完整本机识别与整理通过。不是新机全量网络下载验收。详见[安装包验证](validation/20261113/self-use-readback-package/README.md)。新[自用预发行](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261113-generic-readback)已发布，tag指向38ffb62；三附件远端大小/SHA256一致，两个小附件下载逐字一致。安装文档与README下载入口已更新，旧Release保留。见[远端回读](validation/20261113/self-use-readback-package/remote-release-readback.json)。以下未推送/未更新DMG为历史阶段。


## 2026-11-12 WorkBuddy初始空框与追加真人验收通过

现用11de920保持冻结。补测4C6CBBC7确实命中新通用分支：before27/caret1，after等于本次5字符结果，末尾光标一致且两次稳定回读，displayed、不启动词典学习。用户确认自动输入、无异常提示、音乐/Thinking体验正常。停录后1.223秒（ASR0.439、完整自然整理0.182、交付0.099）；成功音频未保留。此前两条已有文字追加完整回读也已通过。

本轮短句不是指定朗读稿，不能宣称该稿准确率或P95通过；displayed仅证明结果出现，不证明原文保全。现有769项检查、对抗审查与签名/运行库证据保留；没有为验收重编译、改模型/配置/音频。未推送GitHub、未更新DMG；其他应用失败音频保持原样。见[空框真人证据](validation/20261112/general-result-presence/human-empty-composer-acceptance.json)。下方待验说明为补测前历史。

## 2026-11-12 真人追加输入通过，初始空框仍待

现用11de920保持冻结。用户明确本轮是在已有文字后追加，自动输入、无异常提示、体验正常。两条WorkBuddy完整全文回读均inserted/readback_matched，停录后1.182/1.367秒，完整自然整理0.194/0.461秒，交付各54ms；成功音频未保留。实际输入前均12字符/caret12，本轮未触发新displayed空框分支，不宣称初始空框或约定测试句准确率已通过。见[追加验收](validation/20261112/general-result-presence/human-append-acceptance.json)。等待同版一次真正初始空框测试，未推送/更新DMG。

## 2026-11-12 通用结果显示规则11de920已安装（真人待验）

be97e47真人仍显示未核验；新增诊断确认完整文档27字且边界不属于原字段，空白无法证明。用户明确同意取消displayed的caret0限制，改为合法零选区位置，仍需同框两次完整稳定回读/字符数/末尾光标，原框不得已有本次结果。只证明显示，不宣称原文保全，不启动词典学习；选区改写不适用。相对现用只改交付函数与测试，ASR/完整整理/音频/HUD/Fn/剪贴板未变。

11de920通过769项检查、原生公开正反例及对抗性审查；获准后已安装重启，深度严格签名、完整运行库、唯一主进程、三项权限、本机识别/完整自然整理就绪均核验。482条历史、5词条及偏好启动前后摘要一致；未删音频，旧be97e47保留build/general-result-presence-20261112/previous/ZiVoice.app。PRD与标注同步，未推送/更新DMG。真人WorkBuddy初始空框、实际耗时与音乐待验。见[本轮证据](validation/20261112/general-result-presence/README.md)。下方未安装/旧待验均为此前阶段。

## 2026-11-12 已安装be97e47，等待WorkBuddy初始空框验收

用户允许切换并清理新11.64秒失败录音后，已正常退出旧版、保留48ff98c到`build/empty-paragraph-end-20261112/previous/ZiVoice.app`，安装启动be97e47。签名/完整运行库/唯一主进程、三项授权及本机识别/完整自然整理就绪均已核对；476条历史、5词条、偏好摘要一致（仅排除授权清理的audioPath）。真实WorkBuddy独立文档标记与首句确认仍待；附件已有正文追加也未验收。GitHub和DMG未更新。见[安装回执](validation/20261112/empty-paragraph-end/installation-receipt.json)。下方未安装内容是此前阶段。

## 2026-11-12 空框真人反馈与空段落末尾修复

用户澄清两次是在空白WorkBuddy框直接录入，未预写测试正文；自动输入但仍未核验，不能算附件追加验收。现场before27/caret1，after全文等于本次结果。代码只在caret0探测独立空文档，漏掉单LF空段落末尾。已补有边界的caret1探测与独立单LF证明，保持原生光标、精确全文/结果末尾校验和词典学习锚点；不会因27字或应用版本直接判空。原生公开单LF/caret1夹具通过，带显示提示但缺少空文档证据的反例仍拒绝。冻结候选be97e47已通过749项唯一检查、签名/运行库及对抗审查，未安装；现用48ff98c不变。当前新增约11.637秒失败临时CAF未清理，切换需具体授权。WorkBuddy marker实际返回值及附件场景仍待。见[本轮记录](validation/20261112/empty-paragraph-end/README.md)。

## 2026-11-12 已安装48ff98c，真人附件测试待验

用户已允许切换并清理4.245秒取消音频。48ff98c已安装并启动于`~/Applications/ZiVoice.app`，原1b89142保留`build/rich-editor-20261112/previous/ZiVoice.app`。安装后签名、运行环境、唯一主进程通过；本机ASR和完整自然整理就绪，三项权限保留，468条历史、5词条及偏好摘要一致（仅排除授权清理的audioPath）。未操作WorkBuddy/Codex现场，接下来由用户真人验证带附件的已有正文追加。GitHub/DMG未更新。见[安装回执](validation/20261112/rich-editor-coordinate/installation-receipt.json)。下方“尚未安装”是此前候选阶段。

## 2026-11-12 富文本全文核验候选（尚未安装）

用户在WorkBuddy看到文字已输入但提示未核验。原生公开附件夹具复现：AXValue包含段落换行，原生光标与文本标记不计该换行，旧位置比较失败。候选48ff98c保留严格全文保护，新增“零选区、光标增量一致、旧全文完整保留、唯一净插入位置”的证明，并将同一范围交给词典学习；不增加AX或模型请求，不依赖应用版本。不忽略正文变化、不猜偏移，不重复粘贴。

729项检查、3355组独立范围对照、原生正反例、签名与完整运行库核验通过。新辅助核验在11001字符公开样本P95约0.15ms，非端到端速度结论。现用仍为1b89142；候选在 `build/rich-editor-20261112/release-self-use/ZiVoice.app`，未替换、未提交/推送、未更新DMG。约4.245秒已取消临时音频原位保留，切换前需明确授权。真人WorkBuddy既有正文/附件录入、完整整理速度和音乐待验；原日志中少两个字符的一条不能据此宣称已修好。详见[本轮验证](validation/20261112/rich-editor-coordinate/README.md)。以下是历史交付记录。

## main与新安装包（2026-11-10）

用户授权后，main从65898f6快进合入6da991f。新DMG封装同一1b89142，173.5 MiB；只读挂载、中文空格搬移、签名/运行环境和710项检查通过，独立首次准备缓存校验→模型就绪约25.6秒。模型不随包；全量网络下载未重复，目标机现场/整机重启Fn及真人改词学习仍待。见[安装包验证](validation/20261110/self-use-generic-package/README.md)。GitHub main及新预发行已同步：tag `self-use-20261110-generic-input` 指向71af695；三个附件大小/SHA回读一致，小附件下载比对通过，旧Release保留。发布证据见该目录remote-release-readback.json。以下“main未合并/DMG未更新”均为此前历史阶段。

**GitHub同步完成：** 通用交付代码及规格/标注/验证/交接已推送 `codex/stage-feedback-readback`，提交 `405efaf` 经 `ls-remote` 独立回读一致。见[同步回执](validation/20261110/generic-editor/github-sync.json)。未合并main、未更新DMG；下方“工作树/未推送”描述属于先前阶段。

## 2026-11-10 通用交付首次空框真人通过

现用1b89142。用户确认自动输入、无异常提示、体验正常；三条13字初始提示框都获得两次稳定完整结果显示证据，状态displayed，不伪造严格全文保全，不开启词典学习。停录后总耗时0.861–1.679秒，完整自然整理0.137–0.564秒；成功音频未保留。原句准确率、本轮已有草稿/选区与真人改词学习不据此宣称通过。用户听感确认与输出状态日志分开记录。详见[真人验收](validation/20261110/generic-editor/human-acceptance.json)。GitHub、DMG尚未更新，源码和本轮资料仍在当前分支工作树；未改运行配置或应用。


## 2026-11-10 通用交付已安装（真人待验）

1b89142已获用户批准并切换到 `~/Applications/ZiVoice.app`；旧48996f8保留 `build/generic-editor-20261110/previous/ZiVoice.app`。用户自行结束任务，退出保护曾提示另有任务进行，已选择继续、待完成后才正常退出；无代理取消、无额外删除音频。安装后签名/运行库、三项权限、本机ASR与完整自然整理就绪；历史/词典/配置摘要保持。完整安装回执见 [installation-receipt.json](validation/20261110/generic-editor/installation-receipt.json)。真人首次空框、已有内容/选区和音乐体验仍待验，不声称已完成跨应用验收；GitHub与DMG未更新。

以下未安装描述为此前候选阶段。

## 2026-11-10 通用交付候选（未安装，真人待验）

用户确认“那试试吧”后，候选1b89142已完成应用/版本门禁移除、严格回读与完整显示证据分层、不抢焦点的查看入口、精确插入范围到词典学习的衔接。710项检查、原生隔离夹具正反例、签名/运行环境及本机静音/完整整理检查通过；ASR、音频、Thinking、Fn和完整整理算法未改。自动学习保持原关闭状态；显示证据不会触发学习，缺证据不会重复粘贴。

现用仍为下方48996f8，尚未切换、未提交/推送或更新DMG。候选位于 `build/generic-editor-20261110/release-self-use/ZiVoice.app`，切换需具体授权；最后复查发现1条正在录音的任务，未取消或清理，已询问结束/取消后切换方式。真人重启首次空框、已有正文/选区及音乐体验待验。详见[验证记录](validation/20261110/generic-editor/README.md)和[规格](requirements/zivoice-generic-delivery-learning-prd-v0.1.md)。后续不能把 displayed 写成完整原文保全或开启学习；原始AX提示/只读同形限制仍存在。

以下“当前交付状态”属于已安装旧版的交付记录。

## 当前交付状态

- 现用冻结应用主程序 SHA256 为 `48996f8b11d2de85821f381142aecd9b24304ba8edec61a8095c4a44513a7c34`。696 项检查、签名、运行环境、反例和真人验收通过。
- 已修复当前 Codex `26.1103.41825/25679` 主聊天默认提示空框的首句回读；真正13字提示分支已通过严格全文回读。Thinking 为整胶囊平滑填充，用户确认体验正常。
- 本轮源码、五阶段设计/PRD与证据归档在 `codex/stage-feedback-readback`；合并 main 和更新安装包不在本次同步范围。代码与资料提交 `e7eefaa` 已推送，`git ls-remote` 独立回读一致；见[同步回执](validation/20261109/composer-proof-smooth-fill/github-sync.json)。
- 完整本机整理、识别模型及音频链路未变；成功音频沿用原清理策略，其他临时录音保持原样。原包可从 `build/composer-proof-smooth-fill-20261109/previous/ZiVoice.app` 恢复。
- 仍开放：一般 ASR 错字/金额准确率、其他设备音乐兼容、整机重启 Fn 与未来 Codex 版本适配；本次短句速度不代表 P95。当前公开 Release 与本地旧 DMG 均未更新。

以下为按时间保留的现场记录，历史“未安装/未推送/待验”不是当前状态。


**18:47最终补测：** 48996f8在当前Codex 26.1103.41825/25679的原始13字提示输入框真正通过：composer marker类型2、failure0、prefixProof5且proven1，最终全文回读确认输入；用户反馈无待确认。停录后774ms（ASR349、完整自然整理179、交付52）。该首句问题与前轮确认的进度体验现有真人证据；不外推未来版本/所有识别或蓝牙音乐。验证详见 [本轮记录](validation/20261109/composer-proof-smooth-fill/README.md)。现用不再重编译，未推送、未更新DMG，其他临时音频保留。下面待验说明为历史阶段。

**18:44真人回归：** 48996f8公开测试句识别/完整自然整理逐字正确，机器已确认输入，用户反馈首句无待确认且进度体验正常；停录后1119ms（ASR414、整理394、交付86）。本次before为单LF，未触发原13字显示前缀；新composer分支仍待新建聊天原始空框复测，不能宣布全部首句问题解决。输出为内置扬声器音量0且前中后未变，不作蓝牙音乐专项通过。4个其他临时音频保留未清理，未推送。见本轮human-acceptance.json。

**安装状态更新（18:33）：** 用户批准后现用已切换48996f8；原9dba470保留 `build/composer-proof-smooth-fill-20261109/previous/ZiVoice.app`。退出前后临时录音为空，未删音频。现用哈希、唯一主进程、签名及安装后运行环境通过；三项授权保持，ASR/本机完整整理已就绪，自然档保留。等待当前Codex首次空框真人测试及平滑进度/音乐体验，不称已最终验收；未推送/更新DMG。以下未安装为此前候选阶段。


## 2026-11-09 主聊天回读与平滑进度候选（未安装）

9dba470首条failure6已定位：旧校验检查通用编辑器prosemirror-placeholder，主聊天实际源码使用placeholder。候选48996f8精确当前版本适配，保留节点归属/非editable leaf/稳定复读和全文回读；696项检查、真实隔离Chromium原生AX空提示成功及真实草稿覆盖反例通过。整胶囊改为1.6秒可见宽度续接、填充内部柔和连续高光，已完成比例不凭时间增长。模型/完整整理/音频未改。现用仍9dba470，候选待安装及Codex真人验收；未推送/更新DMG。见[验证](validation/20261109/composer-proof-smooth-fill/README.md)及[规格v0.5](requirements/zivoice-stage-feedback-readback-prd-v0.5.md)。

**后续安装状态（18:14）：** 用户批准后已切换9dba470，原b73b1e6保留 `build/capsule-fill-progress-20261109/previous/ZiVoice.app`。退出前后临时录音为空，未删除音频；已核对现用主程序、唯一主界面进程及本机整理子进程、签名和安装后运行环境。三项权限保持授权，本机ASR和完整整理均已就绪，自然档保留。等待首次真人进度条/输入/音乐体验；13字占位空框具体失败项仍未知，未推送或更新DMG。以下“未安装”为候选准备阶段。


## 2026-11-09 整胶囊进度候选（未安装）

用户指出旧细条错误，按重附参考改为全高度灰填充与固定Thinking。候选 9dba470，682项检查、签名/内置环境通过；仅HUD及对应测试相对b73变化，不改识别、完整整理、音频与回读保护。真实步骤等分推进，不表示耗时比例。现用仍b73b1e6，未推送或更新DMG；空框13字分支根因仍待真人诊断。见[验证](validation/20261109/capsule-fill-progress/README.md)与[规格v0.4](requirements/zivoice-stage-feedback-readback-prd-v0.4.md)。

**后续安装状态（17:49）：** 用户批准后现用已切换b73b1e6，旧d23f5f9保留 `build/continuous-thinking-bar-20261109/previous/ZiVoice.app`。正常退出已清理唯一授权的46.83秒取消音频，记录历史保留，临时目录为空。签名、安装运行环境、进程路径核对通过；三项权限已授权，本机ASR及完整整理已就绪，自然档保持。等待默认提示占位空框与条形动效真人测试，回读根因仍未宣布修好。未推送。以下候选“未安装”属于之前阶段。

## 2026-11-09 连续条形动效（候选，未安装）

用户确认呼吸点改为连续流动条。b73b1e6候选在 `build/continuous-thinking-bar-20261109/self-use/ZiVoice.app`，683项唯一检查、签名和运行环境通过；只有RecordingHUD及SelfTests相对现用d23f5f9变化。完整整理/ASR/音频/Focus未改，回读失败诊断保留。13字占位场景未复现，不能报回读已修好；此前单LF/选区成功分别记录。现用一条46.83秒已取消临时录音，正常退出将清理，待具体授权再切换。见[验证](validation/20261109/continuous-thinking-bar/README.md)和[PRD v0.3](requirements/zivoice-stage-feedback-readback-prd-v0.3.md)。未提交推送或更新DMG。

**后续安装状态（17:26）：** 用户批准后已切换d23f5f9到 `~/Applications/ZiVoice.app`，旧35ecd6c保留本轮 `previous/ZiVoice.app`。签名/安装运行环境/进程路径核对通过；三项权限已授权，ASR和本机整理在模型页显示已就绪，自然档保持。退出前后临时录音为空。等待首次Codex空框诊断，不宣称回读已修好；未推送。以下“未安装”仅为此前候选阶段。

## 2026-11-09 连续思考＋精确空框诊断（中间候选，未安装）

用户反馈阶段闪跳后，本轮取消逐阶段换字/动效重启，保留“思考中”直到实际结束。候选d23f5f9在`build/continuous-thinking-field-proof-20261109/final-self-use/ZiVoice.app`，681项唯一检查、签名和运行环境通过。Focus新增第一失败码及无正文AX诊断；严格校验未放宽。**空框根因具体失败项仍需下一条真实输入产生证据，尚未修好，不得以测试数量宣称完成。** 现用仍35ecd6c、未提交推送。见[本轮记录](validation/20261109/continuous-thinking-field-proof/README.md)及[PRD v0.2](requirements/zivoice-stage-feedback-readback-prd-v0.2.md)。下方逐阶段提示是前版历史方案，不是本轮目标。


**后续安装状态（16:23）：** 用户已明确批准切换。现用 `/Users/muyz/Applications/ZiVoice.app` 为35ecd6c，旧225ceb7保留在 `build/stage-feedback-readback-20261109/previous/ZiVoice.app`；签名、运行环境与进程路径核对通过，三项权限保持授权，本机完整自然整理配置保持。退出前后临时录音均为空。模型预热状态未能通过设置页观察，未冒充就绪；已停止桌面操作，等待Codex首次真人测试。见本轮 installation-receipt.json。以下“未安装”是候选阶段记录。未推送，未更新DMG。

## 2026-11-09 真实阶段与首句回读兼容（候选，尚未安装）

`codex/stage-feedback-readback` 从 main 65898f6开始；完整候选 `build/stage-feedback-readback-20261109/self-use/ZiVoice.app` 主程序35ecd6c，664项检查、签名和内置运行环境通过。改为真实“识别中→整理中→输入中”，忙碌点不表示完成比例；精确补入已审计Codex 26.1103.41825/25679，保留原字段结构证明和严格全文回读，不按13字猜空框，不重贴。ASR、完整整理及音频路径不变。现用仍225ceb7，尚未切换、未提交/推送。真人空框首句/追加与音乐体验仍待验，不能称已彻底修复输入待确认。见[本轮验证](validation/20261109/stage-feedback-readback/README.md)及[PRD](requirements/zivoice-stage-feedback-readback-prd-v0.1.md)。本轮需求替代前版HUD-01的固定Thinking扫动，其余复制600ms反馈保持。


## 2026-11-09 Thinking与复制反馈 v0.3（已安装，两项真人验收通过）

用户已接受复制框大小，本轮保持360点宽；Thinking按新图改为居中灰字与灰色扫动，复制成功清晰显示“已复制”600ms再关闭，旧计时不会关闭新结果。最终签名包654项检查、运行环境校验通过。候选主程序`225ceb7202070733b61d9cf97e326958e951e705a4733c318068a1b2fc0c8c78`，位于`build/hud-copy-feedback-20261109/self-use/ZiVoice.app`；用户批准后已切换，现用225ceb7；旧b8c34cd保留本轮previous目录。功能提交`696788d`已按用户指令从`codex/dictionary-learning-result`快进合入`main`；本次仅追加合并状态说明，不改变已验收业务源码及现用安装包，Release不变。三项权限和本机模型就绪，自然档/配置/词典/历史保持，临时录音为空。仅HUD/结果面板和相应测试变化，ASR/完整整理/音频源码一致；用户确认Thinking与复制后关闭正常；这次反馈不代表新的音乐、准确率或速度专项测量。见[验证记录](validation/20261109/hud-copy-feedback/README.md)与[PRD v0.3](requirements/zivoice-no-input-result-prd-v0.3.md)。

以下v0.2、词典初版及11月5日记录均为历史阶段；现用身份和本次验收以上方v0.3为准。

## 2026-11-09 结果浮层样式 v0.2（已安装，真人待验）

用户最新反馈：浮层过大，复制后应自动关闭。已按原参考缩至360点宽、居中信息标题与短正文、减少空白；长文滚动，复制成功立即隐藏，失败保留。最终完整候选647项检查、签名与运行环境通过。候选在 `build/compact-result-v2-20261109/self-use/ZiVoice.app`，已获用户确认并替换8f45f65版，现用主程序b8c34cd；旧包保留本轮previous目录。三项权限及模型就绪，授权的4.97秒失败音频已清理。未推送，真人复制关闭待验。见 [本轮验证](validation/20261109/compact-result-v2/README.md) 与 [PRD v0.2](requirements/zivoice-no-input-result-prd-v0.2.md)。


## 2026-11-09 词典与结果浮层（已安装，真人待验）

**最新状态：用户同日明确批准后已切换到 `~/Applications/ZiVoice.app`，主程序 SHA256 `8f45f65fe62be9350c6fc9f2af36e52d82a2949a4edb9801d4f6c0b5b9c9fe0d`。** 旧包在 `build/dictionary-learning-final-v2/previous/ZiVoice.app`；两条授权临时录音已按退出策略清理。三项权限与本机模型就绪，学习保持关闭；真人流程待验、未推送。见 [安装回执](validation/20261109/dictionary-learning/installation-receipt.json)。以下候选准备及11月5日身份说明是历史阶段记录，不代表当前安装状态。

本轮在 `codex/dictionary-learning-result` 实现词典提示、明确纠正、本机短时学习及词典UI，并增加无输入框复制浮层。学习默认关闭，旧词条按手动来源兼容；没有修改用户词典；现用应用已按下述安装回执切换。见 [需求](requirements/zivoice-dictionary-learning-prd-v0.1.md) 与 [验证记录](validation/20261109/dictionary-learning/README.md)。下面11月5日的“现用应用/安装包”身份仍对应旧版，不能当成本轮候选。

最终候选：`build/dictionary-learning-final-v2/self-use/ZiVoice.app`，641项检查通过，保留完整内置运行环境并通过签名/清单核验。源代码未提交或推送，已授权切换的应用身份见上方安装回执。构建身份及截图见验证记录。

重要边界：Qwen hotwords 已实际接入，但公开合成专名仍有错误；确定性纠正需要明确别名。真人编辑学习及音乐/首次输入待独立验收；GitHub及DMG尚未同步本轮工作，本机已切换完整应用。


## 现用版本与交付边界

在已验收的历史重试实现 `cacd2e4b6e56f9b2c990676dcc21347b1b1f1770` 基础上，本轮增加 Fn 底层兼容入口，已在原机安装并完成应用重开后的首次 Fn 口述。源码与验证资料已从 `codex/fn-hardware-recovery` 快进合入 `main`，原修复提交 `75e4e40` 保留；未更新 Release/DMG。识别、完整整理、音频及交付逻辑保持原样。

| 对象 | 身份与状态 |
| --- | --- |
| 原机现用应用 | `~/Applications/ZiVoice.app`；主程序 SHA256 `937d4c5445c1f0da018a4282e0a642d200e159822b7da34ee79a8053c3b530c3`；Fn 修复版，600 项自测及一次 Fn 真人口述通过 |
| 现用应用回退副本 | 本机 `build/fn-hardware-recovery-20261105/previous/ZiVoice.app`；主程序 `cb7f93365af7cb23ac0c892d3da45e33cacc141fcee57e9e3f7b88afc7b644be` |
| 本地紧凑 DMG | `build/compact-self-use-20261104/ZiVoice-self-use-compact-arm64-macOS27.dmg`；184,873,098 字节（176.3 MiB），**仍封装 c1dc841 版，不含历史重试按钮及本轮 Fn 修复** |
| 原安装说明的 Release | `self-use-20261101-p0` 是 11 月 1 日历史包；源码同步不会更新其附件。本轮不上传或替换 Release/DMG |

紧凑镜像 SHA256：`c94ed80a7337def2b68fe51cc590622a7713108d898fbe66edcaa1d5662e157e`。其 ULMO 压缩比原镜像缩小 30.8%，应用文件逐项一致；只读镜像、中文/空格安装路径、已校验缓存的全新配置准备和两段旧音的本机识别＋完整自然整理通过。新 Mac 的全新联网下载、权限和真人使用仍须现场验收。参见 [安装说明](INSTALL-SELF-USE.md) 与 [包身份记录](validation/20261104/documentation-sync/package-identity.json)。

## 已实现及最近验收

- Fn：实体诊断证明原始 HID 中 Fn 按下/松开完整，CGEvent 路径缺失；新增只读、非独占的 Fn 专用兼容入口，与旧入口合并去重。全局快捷键和设置按键录入共用；支持组合键的语义保持。600 项自测通过（新增29项），签名、运行环境与源码清单匹配。
- 937d4c5 原机应用重开后的首次 Fn 启停及自动输入由用户确认通过；公开句的时间、1008.06 元与否定在识别/自然整理后均正确。停录至交付流程结束 1415ms，其中识别508ms、完整自然整理394ms、交付351ms；临时音频已清理。机器回读仍是 `unconfirmed / unexpected_value_change`，不记为机器确认。用户反馈体验正常，但本轮输出记录为内置扬声器、48kHz、音量0，不作耳机音乐回归证明。详见 [Fn 修复与验收](validation/20261105/fn-hardware-recovery/README.md)。

- 三用途模型：本机 Qwen3-ASR-0.6B 8bit＋Silero；本机 Qwen2.5-1.5B Q4 完整口述整理；可配置文本 API 用于翻译、问答、选区改写。四档整理继续保留，默认与迁移规则不变。
- 普通口述以**停录时**的可编辑输入框和选区为目标，有光标插入、有选区替换；交付前复核焦点和选区。选区改写仍以开始时明确选中的原文为依据。
- 历史复制用常驻图标；可恢复失败记录另有重试图标。实际存在可用音频或可恢复的已保存转写才可重试，没有输入材料时不显示。重试更新原记录、显示恢复结果，不擅自再输入到其他应用。
- cb7f933 的 571 项自测、运行环境与签名检查已有回执；用户在隔离测试实例点击重试成功，恢复完整自然整理文本并保留 A-123，文字阶段 767ms。用户已确认接受本版；测试实例随后单独退出，日常实例保留。详见 [重试验收](validation/20261104/history-retry/README.md)。这次是已保存转写恢复测试，不代表丢失音频能够恢复。
- c1dc841 的 11 月 4 日 Codex 选区替换单例严格全文回读通过：停录到完成 1279ms、交付 152ms。更早同包云端翻译、问答独立卡、文本编辑改写、本机自然整理及空录的人体验证见 [云端整链路](validation/20261102/cloud-voice/README.md)。这些分别绑定自己的构建，不能合并称为最新包全量重测。

## 保留的风险和待验

**用户已明确：整台 Mac 重启后的首次 Fn 测试留到下次。** 下次先自行保存工作并重启，进入桌面后确认登录项实际启动的是安装路径中的 ZiVoice；不先手动重建监听，直接在目标输入框按 Fn 开始/结束公开测试句。分别记录 Fn 是否触发、自动输入、模型耗时与音乐/HUD。失败时先保存状态，不靠反复刷新掩盖启动问题。Fn 组合键与设置按键录入的真人行为也仍待验，自动测试不替代这些项目。

1. 本机旧音对照仍有 1008.06→1008.05、客户→客服及引文归属错误；半步特征对齐改善部分样本，不能称识别完全准确。1.7B、BF16、SenseVoice 未过替代门槛，未切默认模型。完整整理源保真不等于原音识别正确。
2. Codex 严格回读部分样本仍未确认。用户看到文字与机器全文确认分别记录；不能按长度猜空框、用“后值等于本句”放宽成功判定或自动重贴。
3. 录音时间线中断仍会安全终止交付。没有可用音频或转写的记录无法重试；已退出清理的旧音不能恢复。短中断的自动挽救未实现。
4. 继续优先内置麦克风、常用耳机播放。WH-1000XM6 蓝牙麦克风启用时曾触发 44.1kHz→16kHz 双向模式，不能保证该模式下音乐不变。正常内置麦路径的真人音乐/HUD结果不外推到所有设备。
5. 云端延迟仍会波动；普通口述完整本机整理保持。完整端到端速度统计、两台目标 Mac、真实注销后登录启动以及原定 P1/P2 尚未全量验收。

## 接手入口与复核

- [验证资料索引](validation/README.md)：各阶段证据、计时口径与未通过项。
- [设计归档](../design/brand/README.md)：历史方案；正式几何仍以 `native/Resources/ZiVoice.svg` 为准。
- [开发安装](INSTALL-MAC.md)、[自用安装](INSTALL-SELF-USE.md)：区分源码、现用 app、本地 DMG 与历史 Release。
- [历史交接原文](HANDOFF-HISTORY-20261104.md)：保留原内容与失败记录；其中“当前/待授权/未推送”只描述当时。

仅需验证已有对齐检查时，可使用已准备的应用内 Python，禁止写入包内缓存：

```sh
"$HOME/Applications/ZiVoice.app/Contents/Resources/Python/bin/python3.12" -I -B scripts/check_qwen_alignment.py
```

检查不加载模型、不访问网络或麦克风，只覆盖无损分帧和事实边界。不能代替真人录入验收。

新一轮发布需要从对应源码制作新的候选/DMG，保留旧包，核验源清单、签名、运行库与包内版本后再进行首次录入；本轮已按授权更新原机应用，但没有制作或发布新 DMG。回退应用不重置历史、配置、模型或钥匙串；退出前先处理仍需恢复的临时录音。
