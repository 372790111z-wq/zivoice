# 2026-10-30 验证结果（246版）

- automated-checks-246.json：246项应用自检；网络是进程内URLProtocol夹具，无远程请求，不开麦克风。
- input-checks-72.json：72项原生输入逻辑/快照夹具；验证精确单LF转换及拒绝边界，不操作用户编辑器或普通剪贴板。
- human-first-input.json：重启后首句真人测试的白名单结果；识别和完整整理准确，Codex原目标机器确认，停止后1380ms。只含预先指定的公开测试句、模型名称、计数/状态与耗时，不含输入框原正文、模型服务配置、录音或无关历史。
- validation-summary.json：同签名、源码范围、资源/PRD一致性与本次实测摘要。
- readback-cpu-performance.json：公开生成文本CPU-only计算性能，不含AX跨进程或真人总耗时。
- source-sha256.json：246构建时冻结的native/web源码哈希。
- adversarial-review.md：本轮对抗式审查摘要和验收范围。

这一场景已通过，不代表所有语料/应用或长期性能均通过。音乐/HUD由用户在前一轮215确认正常；246相关源码未变，未单独再次询问。旧215历史机器未确认状态保留。当前模型、运行库、权限和签名只在原机器核验，克隆源码不等于另一设备已可运行。

后续新机安装验证：[install/README.md](install/README.md)，与此处246原始真人录入证据分开记录。
