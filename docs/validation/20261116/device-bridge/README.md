# 2026-11-16 录音豆独立验证与Bridge交接

用户授权把本轮两个仓库同步GitHub，换另一台Mac继续。当前ZiVoice分支`codex/soundcore-ble-probe`，生产`native/`、`web/`和安装脚本不改，现用be546d39应用保持。没有把未通过的系统麦克风实验合入日用安装包。

## 成对版本与职责

- Bridge：[固定代码9647d5a](https://github.com/372790111z-wq/zivoice-device-bridge/tree/9647d5a1529fe429d11ab8da673f259c2a1b33ba)，开发分支`codex/system-microphone-pilot`；正式PRD、已确认HTML、原生pilot、时序证据和跨机说明都在那里。
- ZiVoice：本分支保存`tools/soundcore-ble-probe/`旧独立工具，复用当前识别和完整整理/事实保护；不是Bridge另有一套模型，也不是正式音频IPC已完成。
- 产品约定：Bridge负责设备、实时声音和完整音频交付；ZiVoice独占识别/完整整理/自动输入。系统麦克风模式和听写模式互斥。Bridge不下载模型。

## 已验证与未通过

旧独立工具有当前设备一条真实完整链路：478帧/152960个16k采样、前缀恢复0.315秒、ASR0.802秒、自然整理0.547秒、物理停录事件到最终文字2.202秒；用户确认原话无口误、音乐正常。单样本不等同准确率/速度矩阵，未自动输入。[具体历史记录](../../../../tools/soundcore-ble-probe/VALIDATION.md)。

Bridge新增自动启停已在04.92验证，结束读到设备空闲。普通实时首帧24，约0.48秒前缀缺失；开始到首解码1.018秒。立即/300ms/500ms提前订阅没有取得可匹配的新文件头；后两次记录early_head_invalid_id，新文件通知仍约0.86–0.87秒。首尾完整性、500ms暖准备、250ms p95声学延迟仍未过，微信取音尚未实测。不允许用停止后补读冒充实时麦克风。

本次实际重跑：旧工具205项Swift检查、11项Python检查通过；Bridge最终130项与同组ASan通过，签名校验通过。旧完整整理辅助进程的15项IPC/97项事实保护与真实模型结果见早前验证记录，本次同步没有再发模型请求或真人录音。

## 新Mac继续

先读[Bridge跨机交接](https://github.com/372790111z-wq/zivoice-device-bridge/blob/9647d5a1529fe429d11ab8da673f259c2a1b33ba/docs/handoff/20261116-cross-mac.md)。分别fetch/check out上述两个开发分支；main仍为稳定版，不能仅拉main后认为有实验工具。

普通ZiVoice使用[现有11月15日包](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261115-waveform-retry)，首次自动准备模型，见[安装说明](../../../INSTALL-SELF-USE.md)。Bridge开发pilot另需可用Swift和锁定libopus；仅BlackHole输出试验需要已有BlackHole。当前不是可双击使用的正式Bridge，缺依赖先核对并取得安装授权，不能擅自改系统音频默认设备或降低库哈希校验。

旧probe/helper路径目前假定`~/Applications/ZiVoice.app`，新机若在`/Applications`先调整明确的路径配置，不移动用户现有应用。设备蓝牙UUID会变化，每台机器、每轮先scan和只读inspect；不得复用开发机UUID或拿第一个广播直接开始录音。

用户下班后暂停现场取音，不在后台继续自动录音。代码、脱敏验证、设计稿、PRD和交接可提交；build/、模型、运行库、设备标识、录音、历史、密钥不提交。设备端公开测试文件未删除，重连飞书可能同步。新机继续前先核对无重要录音和手机连接状态。
