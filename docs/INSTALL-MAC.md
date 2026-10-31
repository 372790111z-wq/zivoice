# 在另一台 Mac 安装 ZiVoice

新用户优先使用[自用测试包安装流程](INSTALL-SELF-USE.md)：拖入应用程序后自动准备模型，完整本机整理保留。下文保留维护者从源码构建的流程，目标机使用 DMG 时无需执行这些终端步骤。

本流程面向 M4／16GB、M6／32GB，macOS27，原生 arm64 终端。两台使用同一套模型和依赖锁，不按芯片自动升级或换模型。原机完整录入已验证；新机必须各自完成末尾的真人验收，不能直接沿用原机的1.38秒结果。

## 1. 准备工具和源码

需要 macOS27 Command Line Tools／SDK，以及原生 Python3.12。缺少时先完成系统工具安装：

```sh
xcode-select --install
```

Python3.12可由 python.org 安装；已使用 Homebrew 的机器也可以安装：

```sh
brew install python@3.12
```

这一步只需要 Python；**不要另外安装最新版 whisper.cpp／llama.cpp／ggml**。本项目准备自己的固定原生运行库，不依赖 Homebrew 的这些包。系统工具的许可、密码、登录和权限提示由你亲自处理。

在已具备私有仓库访问权限的终端中：

```sh
git clone --branch main https://github.com/372790111z-wq/zivoice.git
cd zivoice
./scripts/setup-mac.sh --check
```

如果以前按旧说明切到ee6837d，先保存自己的工作，在无未提交修改时切回main并git pull --ff-only，取得包含本安装入口的最新提交。

第一次检查缺少模型/环境时返回1是正常的，它会列出缺项；检查不创建安装目录、不下载、不修改状态。已有仓库先确认没有自己的未提交改动，再更新对应提交，不要覆盖原工作。

## 2. 安装固定环境和模型

```sh
./scripts/setup-mac.sh --install
```

安装器仅准备当前用户的：

```text
~/Library/Application Support/ZiVoice/
├── Models/
│   ├── Qwen3-ASR-0.6B-8bit/              # 9个固定文件，含分词器/配置
│   ├── qwen2.5-1.5b-instruct-q4_k_m.gguf
│   └── ggml-silero-v6.2.0.bin
└── Runtimes/
    ├── qwen3-asr/venv/                   # 本机重建的Python3.12环境
    ├── build-tools/venv/                 # 固定CMake，只用于构建依赖
    ├── native/<构建指纹>/                # 固定原生可执行文件和许可证
    └── cache/                            # 校验过的wheel、源码归档、构建日志
```

模型约2.13GB；准备至少8GiB可用空间用于下载和构建。默认并行编译4个任务，两台机器均采用portable arm64设置，不使用`-mcpu=native`。原生依赖只在首次构建或构建指纹变化时编译。

固定清单：

| 内容 | 锁定方式 |
| --- | --- |
| Python依赖 | [asr-requirements.lock](../install/asr-requirements.lock)，39个必要wheel，固定版本和SHA256；先校验下载，再pip离线安装，禁止隐式依赖解析 |
| 构建工具 | [build-tools.lock](../install/build-tools.lock)，CMake4.1.3固定wheel哈希 |
| 原生运行库 | [native.lock.json](../install/native.lock.json)，whisper.cpp1.9.1／llama.cpp0.6.0的固定commit源码归档、大小、SHA256及构建选项 |
| 模型 | [models.lock.json](../install/models.lock.json)，11个文件各自固定commit来源、大小和SHA256，与应用原有硬校验一致 |

运行库静态链接CPU／Metal后端，并嵌入Metal源码；构建后检查只能链接系统动态库。成品包含自己的`zivoice-asr-worker`、`llama-server`、`whisper-cli`和上游许可证，使用时不会寻找新机的全局ggml插件。

如果已经从旧机复制了上述模型，可先放进新机对应Models目录，或者保留在一个独立目录，通过校验后导入：

```sh
./scripts/setup-mac.sh --install --model-cache "/实际路径/Models"
```

不要复制旧机的venv、state.json、录音或钥匙串。模型导入按文件哈希校验；识别模型必须包含整个9文件目录，不能只复制主权重。

可显式指定已安装的Python3.12：

```sh
./scripts/setup-mac.sh --install --python "/实际路径/python3.12"
```

中断后重跑同一命令即可：已验证文件复用，大型文件按有界Range分段下载，下载残件可恢复；服务端忽略Range时，仅重下本次临时文件，仍要求完整哈希。安装互斥锁阻止两个进程同时写入。已有损坏模型、未知运行环境或修改过的原生运行库会被保留并明确报错，不静默覆盖；先检查并自行备份冲突目录，再重新安装。下载仅访问锁定的公共HTTPS来源，保持TLS校验；按来源尝试现有网络代理或直连，不修改系统网络设置、不使用模型服务API Key。安装过程不读取或改变历史、词典、API Key、系统授权或正在运行的应用。

`--data-dir`仅用于隔离准备/测试，不是应用数据目录切换开关；正式安装请用默认目录。安装日志位于该准备目录的`Runtimes/cache/native-build.log`，无需上传完整本机目录来排错。

## 3. 用新机自己的固定签名构建

先查看新机已有的代码签名身份：

```sh
security find-identity -v -p codesigning
```

选择你明确要用于ZiVoice的身份名称或SHA1：

```sh
export ZIVOICE_CODESIGN_IDENTITY="本机实际列出的身份名称或SHA1"
./scripts/build.sh --check
./scripts/build.sh
```

没有有效身份时，先通过Xcode或钥匙串的正常流程准备本机开发签名；创建证书、私钥访问和相关信任确认由你亲自完成。脚本不创建证书、不修改信任、不导入旧机私钥，也不回退到临时签名。后续构建沿用同一个身份，减少权限身份变化。

构建输出`build/ZiVoice.app`，最低系统版本明确为27.0。已存在且正在运行的目标应用不会被替换；先完成录音并正常退出。替换前保留旧包到同级`previous`目录。只想验证候选且保留原应用运行时，可指定独立输出：

```sh
./scripts/build.sh --output build/install-candidate/ZiVoice.app
```

正式细线Z麦克风图标来自 `native/Resources/ZiVoice.svg`。构建时用macOS自带工具生成并打包应用ICNS与菜单栏矢量模板，无须下载图标依赖、复制旧机设计草稿或手动修改应用包。菜单栏模板由系统适配深浅色；应用包重新签名后不要再手工替换包内资源。

## 4. 先做本机核验，再打开界面

```sh
./scripts/setup-mac.sh --check
./scripts/setup-mac.sh --verify-models
build/ZiVoice.app/Contents/MacOS/ZiVoice --self-test
build/ZiVoice.app/Contents/MacOS/ZiVoice --local-install-check
open build/ZiVoice.app
```

`--self-test`是应用逻辑/进程内网络夹具。`--local-install-check`会真实预加载Qwen识别、用生成的数字静音验证拒绝行为，并用固定公开文字调用完整本机整理；不打开麦克风、不读历史/钥匙串、不访问目标输入框、不发送云请求。两项都不代替真人自动输入与音乐验收。

## 5. 在应用内配置并完成新机授权

1. “模型与服务”选择“Qwen3-ASR（本机）”，目录用**新机当前用户**的Models/Qwen3-ASR-0.6B-8bit绝对路径。
2. 勾选“使用本机文本模型整理”，语言选择简体中文，保存；等识别和整理都显示已就绪。
3. 在“设置→系统权限”处理麦克风、辅助功能（设备控制与数据访问）和输入监控。系统密码、触控ID和授权开关由你亲自操作。
4. 新账户默认语音快捷键为Fn。需要沿用旧机的Cmd+Shift+D时，在“快捷键→语音输入”添加该组合；不要以为旧机偏好已随Git迁移。
5. 普通口述识别及完整整理不需要API Key。翻译、问答、改写若继续用智谱，请在新机应用内填写对应Key，不要放进聊天、脚本或Git。

## 6. 两台分别验收

正常退出并重开应用，等模型就绪。保持常用音乐播放，亲自点击目标应用空白输入框，用自己配置的快捷键开始/结束，说：

> 明天中午十二点十五分开会，预算是一千零八元零六分，请不要转账。

核对原始/整理文字、金额和否定；确认自动输入、没有弹主页、处理中有动效、音乐正常。再空录约1秒确认无字且不弹主页。机器交付记录应有`inserted`和对应严格回读原因；用户观察与机器确认分别记录。最后核对成功录音已清理。

M4和M6各自保留上述结果及停止后的各阶段耗时。原机246版的单次1380ms仅是历史参考，不是两台新机的速度保证。若出现错误，保留具体阶段/原因；不要通过关闭整理、放宽焦点、升级依赖锁或换模型来掩盖安装失败。

## 恢复和数据边界

安装器不处理卸载/删除。新原生构建按指纹并存；新机模型或环境冲突时先自行备份再准备。恢复应用可用构建时保留的previous旧包；恢复源码可切回对应Git提交，但不要覆盖自己的后续修改。模型、缓存、构建、运行时、历史、录音和密钥均不进入GitHub。
