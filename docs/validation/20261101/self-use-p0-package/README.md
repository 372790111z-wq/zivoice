# 同一冻结应用的自用包验证 — 2026-11-01 P0

包：`ZiVoice-self-use-P0-20261101-arm64-macOS27.dmg`，264.0 MiB；SHA256 `a4ce7b606fb2cd7310316c1547f38110e69ea695c72d3b0de4f8fab8398b61f0`。不含模型，不含用户配置/历史/录音/凭据；约2.13GB模型首次按原固定清单下载。固定Python与推理运行环境随包携带。

封装来源为已真人验收的 `/Users/muyz/Applications/ZiVoice.app`，二进制SHA256 `8a65ab79bb302e66af4e962f596933ff1541134485b4881f258c6f8196fb5d42`。没有重新编译、更换运行库或改包内资源；本地开发签名、非Developer ID/Apple公证。源码与模型版本均未变化，不能从文件名推断新机已验收。

- hdiutil verify通过；只读挂载后核对签名与二进制，复制到“重定位 空格”路径后弹出镜像。
- 搬移后的完整运行环境校验、381项应用检查通过，原模型/捕获/HUD源哈希不变。
- 真实FirstRunSetup在独立全新配置中使用11个已独立按长度/SHA核验的既有缓存，经历checking→files_ready→warming→ready，识别/完整整理准备及默认配置落盘回读通过，28608ms；不是录音后等待时间。
- 本轮没有重新联网下载2.13GB；原下载/断点逻辑未变，完整真实下载证据见[旧包记录](../../20261031/self-use-installer/README.md)。缓存使用硬链接只用于原机隔离验收，模型不在DMG或源码中。
- 镜像内有应用、Applications拖拽入口和开始使用说明，无现场安装脚本或包管理器；新机按[安装说明](../../../INSTALL-SELF-USE.md)处理系统确认。

公开检查文件见同目录；安装包已上传[GitHub私有自用预发行](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261101-p0)，tag `self-use-20261101-p0` 指向源码提交 `956ccf5874ba27b14b622f5f4f9cf7980d80e126`。DMG、SHA256SUMS.txt、SOURCE-VERIFICATION.json三个附件的上传状态、大小和服务器SHA256均回读匹配；校验文本已实际下载逐字核对，见[远端回执](remote-release-readback.json)。其他设备、真正重新登录、完整时延矩阵与原13字符根因仍未证明；不把本包说成全部P0正式发布。
