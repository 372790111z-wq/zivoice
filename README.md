# ZiVoice

[当前交接与首句测试步骤](docs/HANDOFF.md) · [246版测试与审查证据](docs/validation/20261030/README.md) · [215历史检查](docs/validation/20261029/README.md)

当前状态（2026-10-30）：246项检查/72项输入专项版已完成一次重启后真人首句验证。原始识别与完整本机整理均准确，Codex目标机器核验inserted/readback_empty_line_normalized；ASR746ms、完整整理473ms、输入90ms、停止后总1380ms，成功音频已清理。本次实证空白多行框报告单LF，首次粘贴后消除；只支持独立范围证明和严格全文/计数/末尾光标匹配，不重复输入或放宽焦点。音乐/HUD上一轮215用户确认正常，246代码未改、未单独再询问。单次通过不代表所有编辑器或所有录音均已验收。[实现、实测与恢复](docs/implementation/empty-line-readback-20261030.md)。

历史证据：[VAD接入](docs/implementation/vad-turbo-20261029.md)、[turbo对照](docs/implementation/whisper-turbo-20261029.md)、[输入回读](docs/implementation/editor-insertion-20261028.md)、[空录对照](docs/implementation/empty-speech-same-audio-20261028.md)。

macOS原生语音输入客户端，AppKit/WKWebView界面，当前0.1.0开发构建。尚未完成Typeless全部功能和1:1验收。

## 模型与数据

- 当前中文：Qwen3-ASR-0.6B 8bit（MLX社区转换），先用Silero v6.2.0检测人声，再完整本机识别。Whisper large-v3-turbo、base和Apple设备端路径保留供恢复/选择，不自动上传或回退。VAD不保证排除歌曲人声，轻声也仍可能识别错误。
- 普通口述：Qwen2.5-1.5B-Instruct Q4_K_M，通过本机llama.cpp完整推理。受约束生成保留字词、金额、否定、编号与顺序，模型决定标点、分段；额外内容校验保持启用。单次最多3000字，超限或截断明确失败，无定时基础整理回退、无自动云端回退。
- 翻译、问答、改写：原智谱Coding兼容API（glm-5.3-flash），配置和密钥不被本机口述设置覆盖。也可配置其他兼容服务；具体可用性须真实调用核验。
- 模型设置与首页区分本机/其他模式；历史分别记录configuredModel/requestedModel/reportedModel、原始/最终文字和阶段耗时，不把配置或公开探针伪造为真实录入。
- 本机识别通过自有子进程匿名管道预加载并复用权重，不开网络端口；本机整理仅随机127.0.0.1端口、内存认证、禁代理。退出或父进程异常结束会清理自己的模型进程。权重/运行时不完整时明确报错。
- API Key仅保存在系统钥匙串，界面不回显；远程发送需明确配置和授权，录音/文字仅按该模式所需提供给对应服务。

数据目录为 `~/Library/Application Support/ZiVoice/`；文字历史与词典保留。按用户确认策略，成功删除自有音频，失败保留到本次退出用于重试，下次启动清理中断会话临时音频。删除历史/词条为软删除，可恢复。Typeless用户数据不迁移。

## 构建与使用

要求现有Apple Command Line Tools/Swift；Apple SiliconSwift构建目标macOS14+，但本机现有ggml动态库要求macOS27；当前包只在本机macOS27.0.1验证，不能声称兼容14。构建使用已获授权的固定本地签名，缺少身份则失败并保留旧包，不自行创建证书。

```sh
./scripts/build.sh
build/ZiVoice.app/Contents/MacOS/ZiVoice --self-test
```

本机整理另依赖已授权安装的 `/opt/homebrew/bin/llama-server`（本次Homebrew 0.6.0_1）与Qwen官方固定SHA权重，Whisper依赖现有whisper.cpp 1.9.1/ggml库和完整模型；自有宿主通过匿名管道预加载识别，原whisper-cli保留供诊断；未将模型或运行时打包发布。来源、依赖实际升级和恢复路径见本轮记录。

Qwen3另依赖已获授权的隔离Python3.12运行时、固定mlx-audio 0.6.3和约1GB的固定revision权重，来源与完整SHA见本轮记录。在模型与服务中已选择本机Qwen3-ASR，本机整理开关已启用；其他模式使用下方文本配置。Whisper还要求已授权下载的Silero权重，缺失或SHA校验失败将明确报错。在目标应用用Fn或Cmd+Shift+D开始/结束，交付前核对焦点；不能安全输入时保存结果卡片，可手动复制。麦克风、辅助功能、输入监控授权由用户控制，系统密码/触控ID不由自动化操作。

## 验证与限制

246项检查覆盖持久化/回滚、音频转换、快捷键和菜单边界、真实隐藏WKWebView桥接、网络响应/取消、ASR输入队列、VAD缺失与损坏、静音/极弱信号边界、输入回读与剪贴板保护、原文保护、金额显式单位转换、本机路由/边界、受约束生成和截断拒绝；网络自检用进程内夹具，不开麦克风。26次本机公开模型调用与3个合成金额音频另有真实适配器证据，均不能替代真人验收。

旧100项真人测试已证明自动输入和成功音频清理，但金额两次错误，整理耗时1259–3668ms；因此本轮更换中文识别路径与口述整理模型。此前音乐在Oray输出得到正常反馈，AirPods/全部设备未知。HUD平滑和对号修正已保留，主观1:1验收待反馈。AEC/NS/AGC/监听仍未接入并明确禁用；登录启动、云同步、公开发布尚未完成。

PRD为 `docs/requirements/zivoice-prd-v0.1.md`；标注版本20261026，14份fullPrdContent与PRD一致。原42/46项浏览器布局/交互记录是历史UI证据，不冒充本轮录音或新模型验收。应用未复制到/Applications，未公开发布。
