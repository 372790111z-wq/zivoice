# ZiVoice 交接：2026-10-29 收工

用户安排明天继续测试。当前已在本机切换215项检查版，保留203旧包。**重启后的首句机器回读尚未真人验收，不能视为问题已解决。**

## 当前实现与证据

- ASR：本机Qwen3-ASR-0.6B 8bit（MLX社区转换）；完整整理：本机Qwen2.5-1.5B-Instruct Q4_K_M。215未改识别/整理/音频/HUD代码。
- 上一轮203：两句时间、金额、否定和前导零准确，用户确认两句自动输入、AirPods音乐/HUD正常。普通第二句停止后836ms。首句机器仍unexpected_value_change，用户确认实际自动输入；此区别保留。
- 215只改输入快照/验证及专项测试。核对AXValue、字符数和独立文本范围，只在自洽时规范化；保持严格焦点、一次粘贴、原有限回读与取消。新readback只存长度/状态，不存输入框正文或正文哈希。占位符差异是待验证假设，不是已确定根因。
- 215应用自检及41项输入专项通过，审查完成；模型预加载和原麦克风/辅助功能/输入监控权限已在本机观察有效。实际真人结果仍pending。
- 原长录音会话已cancelled，退出时按既有策略清理；没有将其录音或正文纳入仓库。

可携带检查证据见 [validation/20261029](validation/20261029/README.md)。详见 [首句回读实施记录](implementation/first-readback-20261029.md)。原PRD [requirements/zivoice-prd-v0.1.md](requirements/zivoice-prd-v0.1.md)，标注20261026，14份全文一致。之前各实施记录为历史证据，不代表当前验收全部通过。

## 明天第一步

1. 先核对实际当前checkout、构建、配置和应用是否仍为215对应源码；不要直接复用另一设备的权限或运行状态。
2. 在本机正常退出并重新启动ZiVoice；等本机ASR和完整整理都就绪，保持额外识别对照关闭。用户亲自点击Codex空白输入框，用Cmd+Shift+D开始/结束，只录第一句：

   明天中午十二点十五分开会，预算是一千零八元零六分，请不要转账。

3. 等文字出现，不按Enter发送。由用户反馈自动输入；读取本次记录的rawText/finalText、asrRun/textRun、deliveryRun.readback、deliveryRun.reason和各阶段耗时，并检查成功音频清理。机器readback_matched与用户确认分开记录。
4. 若仍未确认，先用整数readback字段定位表示差异；不要延时碰运气、宽松contains/trim、复制输入框正文、重复粘贴或伪造inserted。没有实证前不说修复完成。

## 本机运行与恢复边界

原机器项目：`/Users/muyz/Projects/zivoice`；应用：`build/ZiVoice.app`。原203恢复包：`build/previous/ZiVoice-before-first-readback-20261029.app`；215切换/状态元数据在`build/first-readback-20261029/`。这些构建与本机运行证据故意不上传。

本机模型、独立Python运行库、llama.cpp/whisper.cpp、签名证书私钥、系统权限、API Key与应用数据均不在GitHub。另一设备clone源码不等于可直接启动；须先核对Swift/SDK及动态库平台、准备对应依赖/模型和本机签名，并由用户处理系统授权。当前只验证原机器macOS27.0.1；不承诺macOS14兼容。不要为了安装或授权擅自扩大范围。

固定开发签名为原机器已有的Zilan Local Development Code Signing；其他设备不一定具备该身份。按README构建前先确认可用签名；不要自动创建证书、安装依赖或改信任。

## 同步范围

GitHub为私有源码/需求/自动检查证据同步，不是公开发布或安装包交付。build、模型、录音、历史、密钥、研究提取物、Typeless第三方代码/二进制和机器缓存留在本机。没有将私人业务口述导出到仓库。
