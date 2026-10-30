# 新机安装验证（2026-10-30）

本轮在原M5／32GB／macOS27.0.1上，以包含空格的全新隔离准备目录重建，不替换正在运行的246应用。M4／16GB与M6／32GB是安装目标，**两台实机验收仍待各自执行**。

- installer-checks.json：34项安装器反例/恢复检查，含路径/链接/解压边界、损坏与并发保护、有界Range续传、HTTPS路由、只读、签名和活动应用输出保护。
- application-checks-246.json：新候选包246项应用逻辑/网络夹具自检；不冒充真人录入。
- fresh-asr-environment.json：新建39-wheel环境真实加载固定Qwen3-ASR，配合静态VAD拒绝生成静音；无麦克风/历史/编辑器访问。
- local-model-smoke.json：候选包真实识别预加载/静音检查和包内llama-server的完整本机整理调用；原机模型冷加载单独计时。
- repeat-install.json：同一安装命令重复执行，11模型、3原生可执行文件和2个venv配置共16项SHA/mtime保持。
- public-model-downloads.json：从固定HTTPS来源真实下载ASR配置和Silero VAD并校验；完整11模型文件另由已验证原机缓存导入并逐一SHA检查，没有重复下载2.13GB权重。
- package-audit.json：三个原生程序只有系统动态库依赖，包内签名后哈希、最低系统27.0、strict签名验证。
- source-sha256.json：本轮原生/web/安装脚本和锁文件快照，供对照源码。
- summary.json：结果与目标机验收范围。
- adversarial-review.md：发出前反向审查结论与恢复边界。

源码归档和全部必要wheel在此次测试中实际取得并按锁校验；39个依赖在新venv离线安装且pip check通过。最初代理路径源码/pip下载中断已被阻止，未安装残件；最终公共HTTPS路由和有界下载校验可恢复。完整临时下载、第三方源码、构建、模型、venv、本机日志均留在build内，不进入GitHub。

运行指引：[INSTALL-MAC.md](../../../INSTALL-MAC.md)。原246首句完整录入1380ms证据保留在上级目录，不能拿它当M4/M6或本轮新候选的真人录入结果。
