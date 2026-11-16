# 飞书版 D3200 BLE 独立验证工具

仅用于 4.92.3.06 可行性验证。不是 ZiVoice 功能、安装包或正式驱动。
源码目录与主应用分离，不修改 `native/`、模型、配置或已安装应用。

## 构建与命令

基础 observe 使用现有 Swift 和系统框架；recover 另复用本机已安装且校验过的 libopus 1.6.1，不安装依赖。

```sh
bash tools/soundcore-ble-probe/build.sh
build/soundcore-prefix-fast/SoundcoreBLEProbe.app/Contents/MacOS/SoundcoreBLEProbe self-test
build/soundcore-prefix-fast/SoundcoreBLEProbe.app/Contents/MacOS/SoundcoreBLEProbe scan
build/soundcore-prefix-fast/SoundcoreBLEProbe.app/Contents/MacOS/SoundcoreBLEProbe inspect --device <本机发现的UUID>
build/soundcore-prefix-fast/SoundcoreBLEProbe.app/Contents/MacOS/SoundcoreBLEProbe observe --device <同一UUID>
python3 -B tools/soundcore-ble-probe/asr_probe.py --device <同一UUID>
```

首次可能出现系统蓝牙授权，必须由用户处理。UUID 只用于本机明确选定目标，不能拿附近第一个设备自动当作用户设备。
只有标准 D3200 服务过滤扫描；没有结果只表示本轮未发现匹配广播，不表示设备不支持 BLE。
工具为临时 ad-hoc 签名包，位于被 Git 忽略的 `build/`，没有安装或注册到 Applications。

## 硬性边界

- 只存在 `01/01`（设备信息）、`2E/01`（会话握手）、`1A/07`（本轮新录音）的发送入口。observe 只用 realtime=1；recover 在见停止和文件结束后，用 realtime=0 从头重读同一条一次，不枚举或请求其他文件。
- 不发开始/暂停/停止录音命令；实体按钮由用户操作。超时断开 **不等于设备停录**，必须看设备指示灯。
- 不解绑/绑定/刷固件/校时/开热点/枚举历史/下载历史/删除任何设备文件。
- 默认音频只在内存解密解码，立即计算幅度及帧数，不保存 PCM、压缩音频、密钥、设备序列号或私人正文。
- 无云端接口、无系统麦克风采集、无系统输出设备/音量改动，不播放收到的音频。
- `observe` 要求设备信息布局匹配且 recorder 字段为 04.92/4.92。该字段不等于手机展示的完整版本；分别记录 case / Wi-Fi 字段，不拼造对应关系。
- 先检查空闲 → 握手 → 再次检查空闲 → armed。过程中有人开始录音就拒绝采集；不自动接入已在进行的会议。
- armed 后仅接受一个新录音；文件头必须是该 ID、实时大小 FFFFFFFF、错误码 0。拒绝第二个不同录音、旧头、离线流、畸形或错误帧。
- 最长连接窗口 180 秒、采集 20 秒/1000 个音频槽；单阶段超时断开。没有自动重连或重试写命令。

## 实机流程

1. 用户将目标录音豆放在 Mac 附近，确认没有正在进行的重要录音。保留飞书账号绑定。
2. 先 scan，必要时由用户暂时断开手机的设备连接（不是解绑），再观察目标是否出现。
3. 用户确认目标后 inspect，只读固件和录音状态；退出并断开。
4. 再 observe。出现 `armed` 后用户按实体录音按钮。出现 `first_audio_decoded` 后说公开短句“今天下午四点开会，请不要转账”。
5. 录音中双击一次录音豆顶部做标记，然后按实体录音按钮结束，总计控制在 15 秒内。出现未预期状态先结束设备录音。
6. 独立核对开始事件、mark flag、停止/暂停区分、文件终止通知、首尾与中间帧、实际解码样本和耗时；请用户确认耳机音乐是否正常。

**普通录音模式会在设备保存文件，之后连飞书可能自动上传。测试只说公开句子。本工具不删除这些设备端录音。**
不保存样本，不做听回。observe 不做 ASR；asr_probe.py 使用 prefix 获得完整 PCM 后，才单独调用现有本机 Qwen worker，返回原始文字供用户核对。没有完整整理或自动输入。现有 ZiVoice 没有被改动，不能把此前验收套用到新路径。

## 开头恢复候选（尚待本机真人验收）

停止后重读本轮当前文件（最多20秒/1000帧），必须匹配新录音 ID、有限文件大小、从0连续的序号、首末标记、结束通知，以及全部与实时流重叠帧的解密内容哈希。任何不符就停止，禁止识别；不存在历史下载或任意文件ID入口。

recover 全段用独立 libopus 解码状态，按顺序直接输出 16kHz，每20ms槽严格320采样。若恢复成功，`full_audio_proven`仅指本协议下帧序及解码采样完整，并非无损音质/语义正确的证明。旧 observe 的实时缺前缀指标仍保留；recovery_complete单列。

匿名管道必须确认为FIFO，不能写stdout或普通文件。asr_probe.py先独立预热已安装的Qwen worker并验证其协议；不访问日常历史/配置/词典，不向模型注入测试句或数字答案。只允许完整PCM进入ASR，使用原中文识别策略；浮点超出±1时统一整段缩放并报告倍率，不做逐帧增益。冷启动、重读及识别耗时分开。

原型BLE等候上限180秒、单条录音20秒、重读15秒。设备指示灯停止后等待结果；不再开始下一条。旧基线包保留在build/soundcore-ble-probe，全段恢复对照包在build/soundcore-prefix-probe，当前快速候选在build/soundcore-prefix-fast。所有硬件/识别测试均保持公开句子；设备端文件仍不删除。

## 结果判读

- `inspection_complete` 仅表示信息可读；握手成功仅表示会话密钥可验证。
- `audio_progress` 证明本次收到了能被系统解码的音频槽，不能证明声音来自正确麦克风或语义无损。
- `mark_slices` 只计音频片上的标记位；不是已经验证“待机双击开始听写”。须与用户实际双击动作对照。
- `estimated_missing_prefix_s` 基于序号×20ms，仅在当前协议假设下成立。首序号非零不能算从开头完整收到。
- 中间丢帧、乱序、错误文件头、single-FF 拒绝即中止，不补静音掩盖。
- `stop_event`、`pause_event`、`transfer_done` 分开统计，不把暂停算停止。
- 解码器使用 48kHz 单声道输出，不据此宣称设备原始编码带宽/声道。TOC 中的 stereo 标记单独报告。
- 当前系统实测第一槽输出 840/960 个采样，后续槽 960；`decoder_sample_deficit` 保留差额，不补零。首包差额不是已确认的 BLE 丢包。
- 零填充裁剪来自公开参考实现，设备的真实包长与声学准确率尚待验证。即使连续帧、成功解码，也不等于可以直接用于正式听写。
- 退出码 0 表示相应探测阶段完成，必须同时看各项结果，不能当成整机兼容性通过。

来源、固定版本及许可证见 NOTICE.md。开发/对抗审查记录在 `~/.codex/reviews/`；本目录只保留使用边界，不放用户录音和设备标识。

## 只补开头的快速候选

prefix 沿用 recover 的本轮新文件、物理停止、实时尾标记及匹配结束通知门禁。停止后读取同文件有限头，从0取到实时首帧；该重叠帧的解密字节和标记必须完全一致，再与内存内连续实时尾部拼接。从头重新解码，禁止漏帧、补静音或逐段重置解码器。达到重叠帧即断开，故不声称完成整段文件下载；summary 单列 recovery_received_frames 和 recovery_method。

此路径不发送新的设备命令、不保存音频。缺口、重叠不符、首尾标记或大小不符即拒绝ASR。已有整段重读实机通过不代表快速拼接已实机通过，快速路径的延迟仍须真人测量。

## 独立完整整理链路

构建（只输出build，不替换现用应用）：

```sh
python3 -B tools/soundcore-ble-probe/build_refinement.py
bash tools/soundcore-ble-probe/build.sh
python3 -B tools/soundcore-ble-probe/asr_probe.py --refine --warm-only
python3 -B tools/soundcore-ble-probe/check_refinement_live.py
python3 -B tools/soundcore-ble-probe/asr_probe.py --refine --device <已明确核对的UUID>
```

`--refine` 在连接录音豆前分别预热ASR和完整自然整理。新文字worker仅复用现有native源代码，排除生产main.swift，以独立入口调用LocalTextRuntime/ModelServices/RefinementPlan；不创建App或StateStore，不读钥匙串、词典或历史。现有llama-server复制到独立build包，不安装依赖。构建清单记录所编译源代码与二进制SHA256。运行时仅用经原代码校验的Qwen2.5模型、带随机认证的回环端口。

音频仍仅经匿名管道，完整恢复后才做ASR。原始文字经有界JSON管道送自然整理；只有原文、模型、档位、运行状态及事实保护证据全部匹配才报告完整成功。保护拒绝时显示protected_raw并保留原文，不把回退算模型整理通过。无云端、无自动输入、无主界面。

`asr_result`只代表识别；`pipeline_result`才包含最终整理结果和收到物理停录事件至最终结果的墙钟耗时。预热/冷加载独立记录，不混入也不隐去。每个测试会话最多一条新录音，等待开始约180秒；窗口末尾开始仍可使用最多20秒采集及有界恢复时间，父进程240秒兜底。断开不等于设备停录，仍需实体停止。退出关闭自己的BLE、ASR、文字模型子进程，不控制现用ZiVoice。

## 2026-11-16 后续职责

本工具作为停止后恢复完整音频及复用ZiVoice处理链的研究基线保留。系统麦克风实验在[独立Bridge仓库](https://github.com/372790111z-wq/zivoice-device-bridge/tree/codex/system-microphone-pilot)，不在此添加第二个常驻BLE连接。首音补读不适用于微信实时音频；本工具不等于正式ZiVoice设备入口。换电脑见[接续说明](../../docs/validation/20261116/device-bridge/README.md)。
