# ZiVoice

[当前交接](docs/HANDOFF.md) · [新机安装](docs/INSTALL-MAC.md) · [246版测试与审查证据](docs/validation/20261030/README.md) · [215历史检查](docs/validation/20261029/README.md)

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

新机入口见 [Apple Silicon／macOS27安装说明](docs/INSTALL-MAC.md)，适配目标为M4／16GB与M6／32GB。两台需各自运行检查、准备固定环境并处理本机签名和权限；原机成绩不能代替新机验收。

已有macOS27 Command Line Tools和原生Python3.12后：

```sh
./scripts/setup-mac.sh --check
./scripts/setup-mac.sh --install
security find-identity -v -p codesigning
export ZIVOICE_CODESIGN_IDENTITY="实际存在的本机签名身份名称或SHA1"
./scripts/build.sh
build/ZiVoice.app/Contents/MacOS/ZiVoice --self-test
build/ZiVoice.app/Contents/MacOS/ZiVoice --local-install-check
open build/ZiVoice.app
```

首次检查缺少资源时返回1，默认只读。显式安装会按install/中的哈希锁准备39个必要Python wheel、固定CMake、两个固定commit原生源码及11个模型文件；复用已验证资源，拒绝覆盖损坏/未知已有资源。原生运行库静态编译并打包CPU/Metal后端，只链接系统动态库，不依赖Homebrew最新whisper.cpp／llama.cpp／ggml。新构建最低系统版本明确27.0；缺签名、目标应用正在运行或已有输出无法识别为ZiVoice时停止，旧包保留，不创建证书/修改信任或强制退出。

在应用内选择Qwen3-ASR（本机）并开启完整本机整理，使用当前用户的模型路径。新账户默认Fn；Cmd+Shift+D需要在快捷键设置中添加。普通口述不需要API Key；其他模式在新机应用内配置。具体恢复、缓存导入、权限和逐台真人验收见安装说明。

新机安装本轮另有34项保护检查和真实环境/模型烟测，[查看验证与审查](docs/validation/20261030/install/README.md)。原机运行246包保留，两台目标机实测待各自执行。

## 验证与限制

246项检查覆盖持久化/回滚、音频转换、快捷键和菜单边界、真实隐藏WKWebView桥接、网络响应/取消、ASR输入队列、VAD缺失与损坏、静音/极弱信号边界、输入回读与剪贴板保护、原文保护、金额显式单位转换、本机路由/边界、受约束生成和截断拒绝；网络自检用进程内夹具，不开麦克风。26次本机公开模型调用与3个合成金额音频另有真实适配器证据，均不能替代真人验收。

旧100项真人测试已证明自动输入和成功音频清理，但金额两次错误，整理耗时1259–3668ms；因此本轮更换中文识别路径与口述整理模型。此前音乐在Oray输出得到正常反馈，AirPods/全部设备未知。HUD平滑和对号修正已保留，主观1:1验收待反馈。AEC/NS/AGC/监听仍未接入并明确禁用；登录启动、云同步、公开发布尚未完成。

PRD为 `docs/requirements/zivoice-prd-v0.1.md`；标注版本20261026，14份fullPrdContent与PRD一致。原42/46项浏览器布局/交互记录是历史UI证据，不冒充本轮录音或新模型验收。应用未复制到/Applications，未公开发布。
