# 2026-11-15 失败重试与平滑波形自用包

源码提交 `262f282be63a5520f34cdbca3de7940304666d62` 已合入并推送main；封装原机已验收的同一份be546d39，未重编译、重签名或修改模型/运行库，未退出现用应用。

安装包 `ZiVoice-self-use-20261115-arm64-macOS27.dmg`，173.9 MiB（182,306,218字节），SHA256 `297d0c884dde856674ad42bdf439ba5f250e17c9937ed9e31e332e0e334d1ced`。

## 包内容与验证

- 78项源码清单与main完全一致；应用全部9767个文件/链接与冻结候选逐项一致。
- DMG校验、只读挂载、中文空格路径搬移、深度严格签名及完整运行环境通过。搬移后831项唯一检查通过，运行后包内容及签名未改变。
- 独立测试数据目录的首次准备checking → files_ready → warming → ready，耗时9466ms；本机识别加载/静音拒绝、完整本机整理及默认配置回读通过。没有打开麦克风或操作用户输入框。
- 使用11项官方锁定SHA256验证的既有模型独立写时复制缓存，共2,128,977,068字节。这不是新机全量网络下载验收；下载逻辑和原下载证据保留。
- 包内含固定Python和推理运行库，不含模型、用户录音、历史、配置、密钥。运行库附带22个SciPy上游合成WAV测试夹具，与私人录音无关。模型、运行库、DMG不进入源码Git，DMG作为Release附件。
- 本地开发签名、未公证；内部版本仍0.1.0/build1，以日期文件名和SHA256区分。旧Release和应用备份保留。

## 人工验收及边界

用户已分别确认：失败浮层点击重试恢复文字、未弹主页、复制关闭；Esc取消后短提示、无输入/主页；平滑波形和自动输入及其他体验正常。见[波形](../waveform-continuity/human-acceptance.json)、[Esc](../responsive-waveform/human-waveform-escape.json)、[重试](../realtime-failure-retry/manual-retry-acceptance.json)。完整本机整理保留。

合成中断不代表真实硬件断流完整恢复；本次未新增金额/时间准确率通过结论，不代表全部编辑器、设备、长期P95或整机重启Fn已经验收。当前蓝牙耳机麦克风触发系统双向模式的限制不变，优先内置麦克风。

## 发布

已发布[自用预发行](https://github.com/372790111z-wq/zivoice/releases/tag/self-use-20261115-waveform-retry)，tag `self-use-20261115-waveform-retry` 指向 `bd05836da1b0d38615d7a93d00afe05140534bc4`。DMG、SHA256SUMS.txt与SOURCE-VERIFICATION.json三个远端附件大小及SHA256匹配；两个小附件已下载逐字核对。旧11月13日、11月10日和11月1日Release保留。见remote-release-readback.json。

复现入口：本机build/self-use-waveform-20261115/package_frozen.py与verify_package.py；封装冻结candidate-v1、核对build_mac.sources，再用hdiutil ULMO；搬移验证使用 --self-use-runtime-check、--self-test、--first-run-setup-check 及独立 --validation-data-root。不调用用户数据或凭据。
