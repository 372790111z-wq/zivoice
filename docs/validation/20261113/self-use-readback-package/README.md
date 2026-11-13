# 2026-11-13 通用回读自用安装包

封装已真人验收的同一份11de920应用，源代码提交`f0a0f3c51d51a447c64e716018cf2d2b4f63604b`已合入并推送main。没有重编译、重签名、更换模型/依赖。现用应用未替换或退出。

安装包`ZiVoice-self-use-20261113-arm64-macOS27.dmg`，166.0 MiB（174,077,066字节），SHA256 `a79ddeff206690c45de18e591bfe7ceb0fe65b7dd465a81f574d6fa22565ecec`。

## 验证与对抗性复核

- 71项源码清单与合入后的main完全匹配；主程序及全部9767个文件/链接与冻结候选一致。所有包内链接限制在应用内；镜像Applications入口单独指向系统安装目录。
- DMG校验、只读挂载、中文空格路径搬移、深度严格签名和完整运行环境通过；搬移后769项唯一检查通过。
- 独立首次准备checking→files_ready→warming→ready，41335ms；默认配置落盘回读、ASR加载/静音拒绝、完整本机整理通过；运行后包内容与签名不变。
- 首次准备使用11项既有模型的独立写时复制缓存，逐项长度/SHA256匹配锁定值，共2,128,977,068字节。本轮没有重新联网下载模型，不把缓存验证写成新机联网下载通过。
- DMG不含模型、用户录音、历史、配置或凭据。运行库内有22个SciPy上游合成WAV测试夹具，不是用户音频。运行库/模型/DMG均不提交到源码Git；DMG独立作为Release附件。
- 保留本地开发签名、未公证；内部版本仍0.1.0/build1，用日期和SHA识别。旧包/Release保留。

## 真人证据与边界

WorkBuddy初始空框两次稳定完整结果显示，用户自动输入、无异常提示、音乐/Thinking正常，停录后1.223秒、完整整理0.182秒；已有正文追加两次完整回读通过。见[空框](../../20261112/general-result-presence/human-empty-composer-acceptance.json)与[追加](../../20261112/general-result-presence/human-append-acceptance.json)。这是同一未修改应用的验收，不是打包后重新真人录音。

结果显示不等于原内容保全，不开启词典学习、不重复粘贴；只有严格全文保全和唯一插入位置才提供学习锚点。指定朗读稿准确率、所有编辑器、附件保全、长期P95、实际改词学习、目标M4/M6现场和整机重启Fn不据此通过。

## 发布

已发布[自用预发行](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261113-generic-readback) `self-use-20261113-generic-readback`，tag指向`38ffb62c071e767684942292d838f4400e5e1c14`。三个附件的远端大小/SHA256与本机匹配，两个校验/来源小附件下载逐字一致。见remote-release-readback.json。此前11月10日/11月1日包保留。安装步骤见[安装说明](../../../INSTALL-SELF-USE.md)。
