# 空识别反馈与同音频本机对照（2026-10-28）

当前稳定包为131项修复版。已启用空识别不打开主窗口的处理，并由实际界面明确准备下一次录音对照。真人同音频对照和空录已完成：用户确认自动输入、空录未弹主界面，独立TextEdit回读一致；金额在所有对照ASR中仍错误，本记录不能写成金额识别问题已解决。

## 已确认的前置结果

122版本三次真人DictationTranscriber→Qwen→TextEdit均自动输入并独立回读，结束到输入717/295/389ms，整理620/207/286ms，无模型等待/凭据等待，音频清理完成。用户确认第一句有口误/多说，第二句没改口，故第二句“不要/123.45”被识别为“请给我/132次-5分”属于原始识别错误。第三句804.06与否定840.60符合指定内容。用户确认本次音乐正常、录音HUD可接受，设备范围为OrayVirtualAudioDevice，不能推广其他设备。

用户另反馈无文字时弹出主界面。两条对应空记录为failed、原始文字为空、错误“设备端没有识别出可用文字”。根因是failRun统一调用showWindow，而不是对空结果分流。

## 当前修复

- 有效ASR响应中的空内容使用NoSpeechDetected，缺字段/坏响应等仍是服务错误。Apple新旧适配器、Whisper与兼容识别接口都区分空内容。
- 无语音记录为失败，不假装已交付；只展示1.8秒非激活“未听到有效语音”HUD，保持主窗口原状态。原录音波形/对号外观不调整。
- 短提示计时器有独立票据，并检查idle状态；旧计时器不能隐藏新提示或下一次录音。需要用户处理的模型/权限等错误保留可见恢复入口。
- 模型设置增加明确“对照下一次录音（本机）”，默认为关闭，可取消，只消费下一次20秒内口述。已装Dictation两种hint、SpeechTranscriber、legacy Apple、Whisper base读取同一个现有WAV；前后SHA相同才作对照，每引擎10秒限时且支持取消。不会改变默认ASR，也不会凭测试答案选择最终文字。
- 对照仅在本机，既不上传也不复制/延长音频保留；完成本次必要处理后，成功音频按原策略删除，失败仍只保留至本次退出。报告仅保存文字、实际引擎和信号统计，位于ZiVoice数据目录Diagnostics，目录0700、文件0600。
- 对照的额外时间单独记为asrComparisonMs，并在本次处理备注明示，不能当成正常口述速度。下一次普通口述恢复正常路径。

## 实测与审查

131项检查通过：新增空响应/坏响应区分、主窗口不可见时无语音仍保持不可见、非激活提示、不伪造交付、计时器跨任务保护、其他错误可见恢复、一次对照启用/取消，以及真实零PCM信号统计。另有真实生成1秒静音经已安装Apple文件适配器返回NoSpeechDetected。

公开合成金额同WAV探针最终2164ms完成，前后SHA相同：Dictation shortForm文件109ms和default hints102ms均得123.45；SpeechTranscriber209ms得123.4.5分；Whisper base1589ms得123元4.5分。不能以合成样本替代真人质量。CLI旧Apple接口因TCC宿主归属限制明确跳过；旧接口只在已授权GUI应用中比较，未改系统权限或宿主plist。中间候选曾因该CLI调用收到TCC终止，仅影响独立探针，当前GUI未崩溃。

另一个中间探针的Whisper异步适配器10秒超时，独立CLI同参数1.65秒完成；明确保活完成回调弱引用的适配器后，最终实际适配器1589ms成功。不能把该中间超时归结为权重性能或依赖坏了。

实际新GUI沿用麦克风/辅助功能/输入监控授权，无重绑；Qwen已就绪、原Coding设置保留。一次对照按钮经点击变成“取消下一次识别对照”，主窗口关闭，新建TextEdit“未命名4”供下一次受控测试。关闭主窗口后Cua窗口读取返回超时，不据此断言应用卡死。旧122读取窗口时亦返回超时，经ActivityMonitor只对主进程35475选择正常退出；未强制退出或终止其他服务，随后确认旧主进程和自有llama进程均结束才换包。

证据：`build/same-audio-candidate-20261028/self-test.json`、`no-speech-file-probe.json`、`asr-diagnostic-file-probe.json`、`activation.json`。审查：`~/.codex/reviews/20261028-135641-581-zivoice-same-audio-and-empty-speech.md`，before/complete结构检查已通过，但真人项目保留待验。

恢复：旧122包在`build/previous/ZiVoice-before-empty-speech-20261028.app`，修改前源码/JS/README/清单在`build/same-audio-before-20261028/`，两份中间候选和日志均保留。正常退出后可恢复旧包；密钥/历史/偏好不清空，不卸载模型或依赖。无Git仓库，未推送或发布；正式PRD及标注版本不变，14份全文继续保持一致。

## 17:50后本轮真人重测

正式ID：2934B44A-42A1-45AF-ADBA-F495799DD91F（金额），D08248C2-B828-4307-BA57-DF4D2E793ABC（空录）。用户确认自动输入且空录未弹主窗口。独立TextEdit实际值为“请不要转账，金额是¥123.49五分。”，与final一致；原始已为“请不要转账金额是¥123.49五分”，Qwen仅补标点，用时305ms，无内容保护回退。

| 同一WAV的路径 | 结果 | 耗时 |
| --- | --- | --- |
| 生产实时Dictation | 请不要转账金额是¥123.49五分 | 结束等待40ms |
| 同生产引擎整段文件 | 请不要转账金额是¥123.49五分 |95ms|
| Dictation默认hint | 请不要转账金额是¥123.49五分 |94ms|
| SpeechTranscriber | 请不要转账，金额是¥123.495。 |168ms|
| 旧Apple设备端 | 请不要转账金额是¥123.49五分 |196ms|
| Whisper base | 請不要轉帳金女兒是123元時間5分 |4122ms|

同音频前后SHA一致，整体对照4798ms，完整结束到输入5195ms。该数含额外诊断，不能当正常时延，也不能把两者差直接叫实测普通口述速度。成功CAF/WAV不存在、引用清空；空录失败CAF/WAV保留且文字为空、delivery pending，错误为未听到有效语音，符合失败至本次退出策略。

本次输入MacBook Pro内置麦48k单声道，输出实际已换为AirPods Pro；前中后48k且未静音，设备未提供volume属性，音量读数未知，不能沿用以前Oray的vol1。用户未单独评价本次AirPods音乐听感。原WAV peak0.1722/RMS0.0257，无数字削波；信噪比、距离、噪声与发音细节未知，不能宣称采集完全无问题。错误同时存在于同WAV整段识别，说明并非只出现在实时拼接，仍不能锁定单一声学/模型原因。

代码、设置、权重与系统授权未改。当前模型不再反复做同样测试；待用户确认后评测更强的Whisper large-v3-turbo完整权重约1.62GB，沿用已安装whisper.cpp和Metal。已核对固定revision/字节/SHA，尚未下载或启用。旧base在公开文件Metal实测1.07秒且金额仍错，不作为Turbo速度/质量保证。候选公开源：https://huggingface.co/ggerganov/whisper.cpp/tree/main ，原模型说明：https://github.com/openai/whisper#available-models-and-languages 。

本轮证据：build/e2e-local-20261028/retest-1750/verification.json。
