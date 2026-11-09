# ZiVoice

2026-11-09 当前验收版：`48996f8…`（主程序 SHA256 前缀），修复当前 Codex 主聊天首次空框回读，并平滑整胶囊 Thinking 进度。696 项检查及真人首次录入通过，完整本机整理保留。源码与资料在 `codex/stage-feedback-readback` 分支；未合并 main、未更新 Release/DMG。见[当前验证](docs/validation/20261109/composer-proof-smooth-fill/README.md)。

2026-11-09：`codex/dictionary-learning-result`包含词典提示/明确纠正与默认关闭的本机学习、词典页面、无输入框内容浮层，以及Thinking样式和复制反馈修订。此前225ceb7完整包通过654项检查；用户确认Thinking及复制后关闭正常。见[本轮验收](docs/validation/20261109/hud-copy-feedback/README.md)。功能提交`696788d`已快进合入`main`，源码、设计和验证资料一并整合；下方历史Release安装包未替换。

2026-11-05：Fn 兼容修复已从 `codex/fn-hardware-recovery` 快进合入 `main`，原机已安装并完成应用重开后的首次 Fn 启停和自动输入；600 项检查通过。整台 Mac 重启验收由用户下次补测。完整状态见 [交接说明](docs/HANDOFF.md)，证据见 [Fn 验收](docs/validation/20261105/fn-hardware-recovery/README.md)。下方 11 月 1 日下载链接仍为历史包，不含后续历史重试和 Fn 修复；源码同步不会更新 Release 附件。

[下载自用测试包](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261101-p0) · [新机安装](docs/INSTALL-SELF-USE.md) · [当前交接](docs/HANDOFF.md) · [P0验收范围](docs/validation/20261101/p0-completion/README.md)

macOS 本机语音输入客户端。下载链接提供的是 **2026-11-01 P0 历史自用测试版**，不是 Typeless 全功能或全部设备的 1:1 完成版。安装包内置固定 Python 和推理运行库；新 Mac 无需终端、Homebrew、Python、Xcode 或普通口述 API Key，首次自动下载并校验约 2.13 GB 模型。

## 使用

打开 DMG，将 ZiVoice 拖入 Applications，弹出镜像后打开应用。按应用引导完成模型准备，再亲自处理 macOS 的麦克风、辅助功能及输入监控授权。本包为本地开发签名、未公证；若系统拦截，按隐私与安全性页面处理，不关闭系统安全功能。私有 GitHub 下载需仓库访问权限，也可直接拷贝 DMG 到新机。

点击目标输入框，按 Fn 开始/结束口述；现有用户保留原快捷键，新用户可在设置修改。不会自动按 Enter 发送。详见[安装、升级和恢复](docs/INSTALL-SELF-USE.md)。

## 三个模型用途

| 用途 | 当前实现 | 处理位置 |
|---|---|---|
| 语音识别 | Qwen3-ASR-0.6B 8bit（MLX）＋Silero VAD | 本机 |
| 普通口述完整整理 | Qwen2.5-1.5B-Instruct Q4_K_M | 本机 |
| 翻译、问答、选中文本改写 | 可配置兼容文本服务；原配置为智谱 Coding Plan / glm-5.3-flash | 按已保存服务；11-02 冻结版已测真人翻译/问答/改写，详见验证索引 |

整理有仅标点、轻度清理、自然整理、书面表达四档；它们是同一整理模型的程度。新用户默认自然档，旧配置不静默升档。保留金额、时间、否定、条件、前导零、引文和原意；明确改口可合并，无法区分的“不是”保留原话并标注歧义。不用基本格式化替代完整模型，不增加串行裁判模型。单次最多3000字，超限、截断或身份不符明确失败；不自动切换云端。

模型页按三个用途分别展示名称、本机/云端、就绪与配置入口；四档只在整理用途下。历史每条有字记录可直接复制全文；已处理与已确认输入分开，未确认不盲目重贴。设置支持保存、取消、草稿离开保护、真实登录项状态；系统输出只读跟随，不冒充路由选择器。

## 11 月 1 日包的历史实证与边界

以下数据仅绑定 11 月 1 日包。后续云端真人验证见 [11 月 2 日](docs/validation/20261102/cloud-voice/README.md)，当前重试版见 [11 月 4 日](docs/validation/20261104/history-retry/README.md)。

- 同一冻结包381项应用检查、36项安装器、7项准备子进程检查通过；真实原生复制11例、设置保存/恢复/重启9例通过。
- 原机两次真人输入严格回读成功，停止到确认1436ms、823ms，用户确认音乐、提示条、挂绳、空录正常。此前13字符异常本轮未复现，不能宣称根因已彻底消除。
- 完整本机整理每包276次公开样例对照；原17组输出不变，四档文本阶段相对预算通过。它不是完整端到端median/P95矩阵。
- 当前 WH-1000XM6＋内置麦克风的默认采集10次开始/结束、可选静音正常结束/取消的真实硬件检查通过；硬件检查不代替 ASR、真人听感或其他设备。
- 云端连接与翻译/问答/改写各一条公开API实测通过，实际回报glm-5.3-flash，功能API耗时约1.34–1.89秒；不是录音到输入总耗时。[详细结果](docs/validation/20261101/cloud-api/README.md)。
- 登录项已真实注册/注销并恢复未启用，真正注销系统再登录未测。其他耳机、M4/16GB与M6/32GB、完整跨档端到端统计及云端各模式真人整链路仍待补；不称全部P0发布门槛通过。
- 降噪、数字AGC为P1；AEC、监听、全局输出切换、自动风格学习、账户/云同步、在线更新和更多界面语言为P2，尚未实现，不能启用假开关。

## 数据与安全

普通口述识别和完整整理均在本机，录音不上传。远程模式需要用户在应用内明确配置和授权；密钥仅存系统钥匙串，不回显。成功音频删除，失败/空录仅保留到应用退出；文字历史、词典独立保留，历史/词条支持软删除恢复。数据位于 `~/Library/Application Support/ZiVoice/`，不迁移 Typeless 私人数据。

GitHub 源码不包含模型、运行环境、录音、私有历史或密钥；自用 Release 的 DMG 单独携带校验过的运行环境，模型按固定公开源与SHA下载。

## 维护者

从源码准备固定依赖、构建与签名见[开发安装说明](docs/INSTALL-MAC.md)。普通新机用户使用上方 DMG 流程。需求真源：[基础v0.1](docs/requirements/zivoice-prd-v0.1.md)、[首次准备v0.2](docs/requirements/zivoice-first-run-prd-v0.2.md)、[四档整理v0.3](docs/requirements/zivoice-refinement-prd-v0.3.md)、[设置P0/P1/P2 v0.4](docs/requirements/zivoice-settings-completion-prd-v0.4.md)。

历史证据保留：[2026-10-30](docs/validation/20261030/README.md)、[2026-10-31自用包](docs/validation/20261031/self-use-installer/README.md)。当前状态以交接说明顶部及本轮验收记录为准。
