# ZiVoice 交接：2026-10-30 首句回读续测

当前本机为246项检查/72项输入专项版。**一次重启后的真人首句完整链路及机器核验已通过，总1380ms。**

215今日重启首句原始/整理文字完全准确，用户确认原样自动输入、音乐和提示条正常；ASR600ms、完整本机整理766ms、输入351ms、停止后总1778ms。音频清理已核对。机器仍未确认：前值/声明数1、光标0，后全文31字与插入完全相同、光标31，预期却32。具体前字符未被215记录，不可断言它就是LF。

246仅改输入快照/核验/专项测试。只在多行角色、单LF、声明数1、零选区、独立完整范围同为LF全部成立时，支持交付后整篇严格等于本次插入且光标在末尾的精确转换，reason为readback_empty_line_normalized。普通readback_matched不变；不能证明时继续unconfirmed，拒绝真实正文/空格/零宽字符被误丢弃，不重复输入，不放宽焦点。模型、完整整理、音频与HUD代码逐字保留。详见[本轮实施](implementation/empty-line-readback-20261030.md)。

## 246真人首句已通过

准备基线后的唯一新记录8AFCFF05-8FD7-4397-B216-065A3832BBBA：原始/最终测试句完全准确，原Codex目标机器inserted/readback_empty_line_normalized。前singleLF、emptyLineProven、独立范围状态均1；后全文31字与插入严格相同，光标31/0、same_element，实证本次空行表示转换。ASR746ms、完整整理473ms、输入90ms，停止后总1380ms，音频已清理。用户回传了同一测试句；音乐/HUD上一轮215确认正常，本轮246未单独再次询问，代码未改。可携带实测见[human-first-input.json](validation/20261030/human-first-input.json)，完整本机证据在build/first-readback-20261030/human-246-first.json；详见本轮实施记录末节。

这一场景完成，无需再次重复同句测试或重编译。未来若用户继续反馈新问题，先核对具体构建/记录，不把本次单样本推成普遍准确率或所有应用通过。不可操作Codex自身UI；相关真实输入仍由用户实体快捷键触发产品原路径。恢复测试任务时核对是否存在活动录音再重启。

## 本机与恢复边界

项目/应用为/Users/muyz/Projects/zivoice与build/ZiVoice.app。215恢复包build/previous/ZiVoice-before-empty-line-20261030.app，另有build/first-readback-20261030/replaced215.app；更早203恢复包保留。正常退出、保留当前包后恢复，配置无须改变。

ASR为本机Qwen3-ASR-0.6B 8bit MLX；普通口述保留完整本机Qwen2.5-1.5B-Instruct Q4_K_M整理；其他模式原智谱配置不变。无新增依赖、云上传或权限变化。固定Zilan Local Development Code Signing身份相同；只验证原机macOS27.0.1，另一设备需独立核对运行库、模型、签名和权限。

原PRD及20261026标注不变，14份全文一致。246自动检查/签名/启动及本次真人首次录入机器核验已验证；仅代表所述单次场景。可携带本轮246自动/真人测试和审查见[20261030](validation/20261030/README.md)；[20261029](validation/20261029/README.md)保留215历史快照，本机完整证据仍在build/first-readback-20261030。

本次授权同步到GitHub私有仓库372790111z-wq/zivoice的main，包含246源码、可携带测试证据和本交接；实际提交编号以包含本文件的Git提交为准，历史基线为e35bebf。模型、运行库、录音、历史、密钥、构建和Typeless研究提取物仍排除在仓库外。
