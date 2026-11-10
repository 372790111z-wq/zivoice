# 2026-11-10 通用输入自用安装包

安装包 `ZiVoice-self-use-20261110-arm64-macOS27.dmg`，173.5 MiB（181,943,964字节）；SHA256 `f62d5a33c889e4b6838a63bbed1017fb0bf522c6c9dbb5a01958dde2f27b4740`。同一已真人验收应用1b89142，主程序和全部9767个文件/链接与冻结候选一致，不重编译、不重签、不更换依赖。主程序来源提交6da991f，打包后main的文档提交不改变源码清单。

## 验证与对抗性复核

- 源码manifest匹配main合入后的当前代码；DMG校验、只读挂载、中文空格路径复制、签名和完整运行环境均通过。
- 搬移后710项唯一检查通过；独立首次准备checking→files_ready→warming→ready，25597ms，默认配置落盘回读、ASR和完整本机整理通过。运行后包内容/签名不变，没有生成pyc污染。
- 首次准备使用11项既有模型的独立写时复制缓存，逐项长度与锁定SHA256核验，共2,128,977,068字节。本轮没有重新联网下载模型；保留原下载逻辑，不将缓存验证冒充网络下载。
- DMG中不含用户录音、状态、历史、凭据或模型；有依赖SciPy上游的22个合成WAV测试夹具，属于完整运行库，不是用户音频。源码Git不包含运行库或DMG，附件单独发布。
- 保留精简运行环境，DMG约173.5 MiB；没有重新使用旧完整Python构建路径扩大包。所有包内链接限制在应用目录内，镜像Applications入口为安装目标链接。
- 本地开发签名未公证；内部版本仍0.1.0/build1，用日期文件名及完整SHA识别。旧Release保留，不覆盖附件。

真人输入/音乐反馈继承同一未修改应用的[本轮证据](../generic-editor/human-acceptance.json)，不能推出所有编辑器或新设备通过；严格输入/完整结果显示/学习资格仍分开。自动学习真人改词、整机重启Fn、M4/16GB和M6/32GB现场验收仍待完成。

发布地址：[GitHub自用预发行](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261110-generic-input)。附件发布状态以remote-release-readback.json为准；本目录package-report记录本机打包事实。

## 发布回读

已发布私有自用预发行 `self-use-20261110-generic-input`，tag指向 `71af695b1099db77977a4873b679c32d70767cbd`。三个附件均uploaded，GitHub返回的大小和SHA256与本机逐一一致；校验文本和SOURCE-VERIFICATION已实际下载逐字核对。旧11月1日Release保留。见[remote-release-readback.json](remote-release-readback.json)。
