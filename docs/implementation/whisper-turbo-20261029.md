# Whisper large-v3-turbo 本机对照（2026-10-29）

后续进展：用户已批准并完成Silero VAD接入，160项版已启动；本页保留158候选未通过时的观察。当前状态见 [VAD接入](vad-turbo-20261029.md)。

当前结论：下载和校验完成，语音样本的金额、否定与普通文字结果明显改善；非零噪声会产生无关文字，对抗审查未通过，因此未替换当前154项稳定版的Apple识别配置。完整本机整理保留。

## 权重与授权

用户明确允许下载约1.62GB权重并做本机对照，合格后才切换。文件保存于 `~/Library/Application Support/ZiVoice/Models/ggml-large-v3-turbo.bin`，仅本机使用，不上传音频。来源为 whisper.cpp 项目指定的 ggerganov/whisper.cpp Hugging Face 仓库，固定revision `5359861c739e955e79d9a303bcbc70fb988958b1`。

校验1624555275字节、SHA256 `1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69`；来源清单同目录 `.source.json`。未安装新运行时、包或证书，未修改权限和密钥，现有base和Qwen权重保留。

## 实际测量

9个公开合成样本（8句话和1个纯静音），每个两轮。覆盖问候、123.45、804.06与840.60、未见过的607.08与1007.80、0.05与0.5、会议、工作流程和日期。生成原句只用于事后评分，没有给识别器或文本模型答案；每份WAV留SHA供回读。

原CLI默认GPU的16次语音识别多数约1秒，但一次7.2秒样本耗时4.34秒，不能保证固定延迟。金额同文件的原CPU路径（`-ng`）12.16秒，而GPU两次为0.99/1.00秒。

候选通过生产Whisper适配器和完整Qwen整理再次运行18次：16个语音结果均与人工核对的内容/金额/否定一致；2个数字静音被前置拒绝。结果仅代表这些合成样本，不能代表真人准确率。

| 指标 | 观察 |
|---|---|
| 识别加完整整理 | 1.052–2.354秒，中位1.192秒 |
| Qwen完整整理 | 118–330毫秒，无保真保护回退 |
| 独立Qwen实例启动 | 1.981秒，单列、不计上述单句耗时 |
| 候选自检 | 158/158，保留原154项 |
| 实际识别进程取消 | 通过；测试后无额外Whisper/候选模型进程残留 |

这些时间不含真人录音结束转换、系统输入回读等步骤。旧Apple最近317毫秒与本次全文件识别不同：Apple在说话时已实时识别，不能宣称turbo比Apple更快。

## 对抗式审查与未通过项

默认CLI将纯静音识别为无关影视文字；候选增加数字零PCM扫描后可拒绝数字静音，也保留长前导静音后的极弱非零信号并响应取消。扫描明确不等于VAD，不把波形非零当存在人声。

进一步加入非零随机低幅噪声，CLI仍识别成“好”；另试模型no-speech阈值/关闭温度回退也未解决，未将实验参数写进生产代码。系统SpeechDetector的独立CLI探针退出133且无结果，主因未确认，没有将其当可用替代，也未改权限重试。

因此候选不启用。下一步提案是现有whisper-cli支持的Silero VAD语音活动检测，模型来自项目下载脚本指定的 `ggml-org/whisper-vad`，v6.2.0为885098字节；固定revision和SHA在 `pending-vad-model-proposal.json`。这属于新增模型依赖，等待用户明确授权后才能下载；即使VAD通过，音乐中的人声仍可能被检测为语音，需要真人音乐场景验证。

## 代码与恢复

工作区候选改动：Whisper使用已验证的GPU后端、数字静音前检、显式金额单位转换保留源文，新增实际全链路公开文件探针和4项扫描边界检查。没有修改当前录音、HUD、输入和音频保留策略。

源码改前备份 `build/turbo-evaluation-20261029/before/`，候选包 `build/turbo-evaluation-20261029/ZiVoice.app`。它已用既有固定身份签名并strict验证，但没有替换 `build/ZiVoice.app`。manifest明确分开稳定154包和工作区158候选，哈希差异不伪装为已生效。

证据目录 `build/turbo-evaluation-20261029/`：`download.json`、`fixtures.json`、`cpu-comparison.json`、`turbo-gpu-benchmark.json`、`no-speech-policy.json`、`production-pipeline-benchmark.json`、`self-test.json`、`validation.json`。审查 `/Users/muyz/.codex/reviews/20261029-091642-445-zivoice-whisper-turbo-evaluation.md`。
