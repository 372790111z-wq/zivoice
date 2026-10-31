# ZiVoice 品牌图标接入 · 2026-10-30

用户确认细线 v6 草图后，明确要求替换应用图标及菜单栏图标。本次仅为视觉资源接入，不改识别、整理、音频、输入、快捷键及 HUD 流程。

## 资源真源和构建

- `native/Resources/ZiVoice.svg` 是正式几何真源；`design/brand` 的早期方案保留为设计历史，不用于应用构建。
- `scripts/render_brand.swift` 使用 macOS 自带 AppKit / CoreGraphics 解析 SVG 路径，生成十档标准 iconset、ICNS 及矢量菜单模板 PDF，无新增依赖。
- Dock / Finder 图标使用暖纸色圆角容器和深墨色线条。菜单栏保留相同路径，20pt 模板仅把线宽由 2.5 光学校正为 4，以提升小尺寸可读性；由系统自动适配菜单栏颜色。
- `native/BrandIcon.swift` 接入菜单模板与应用图标，Info.plist 指向 ZiVoice.icns。标准构建脚本生成、打包图标，SVG 与生成器进入源哈希清单，新机重新构建同样生效。

## 验证与切换

34 项安装保护检查通过。标准新机打包候选构建、签名严格检查通过。实际切换包复制旧运行包，只替换主程序、图标资源和包信息；6 个既有运行库及网页资源文件 SHA256 与旧包完全一致，未切换为另一套运行库。

应用自检 248 项通过，新增两项实际包资源检查：菜单矢量可加载且为 20pt 模板；Info.plist 引用的 ICNS 可加载。主程序沿用 Zilan Local Development Code Signing，designated requirement 与旧包一致。

通过正常退出切换，无强制结束录音。新包已在 `build/ZiVoice.app` 启动，模型名称与配置保留；界面回读麦克风、辅助功能和输入监控均已授权。未进行新一轮真人录音验收；既有语音性能记录仍是历史证据。

NSWorkspace 对当前安装路径回读的系统应用图标已确认为新图形（workspace-icon.png）。Dock / SystemUIServer 桌面读取均超时，未取得这两处的现场截图；因此区分系统应用图标回读和模板检查通过，与实际菜单栏像素未独立截图确认。

完整本机证据：`build/brand-icons-20261030/` 中的 self-test.json、package-audit.json、deployment.json 和 build.log。旧包恢复路径：`build/previous/ZiVoice-before-brand-20261030-183846.app`。退出新包后保留其副本，再把旧包移回 `build/ZiVoice.app` 即可回退，无须改配置。

## 2026-10-31 源码同步

用户明确授权将本版图标和代码同步到既有私有GitHub仓库的main。本轮对当前已部署包重跑248项应用自检和34项安装保护检查，回读标准构建的43个源哈希均一致；正式SVG、接入代码、生成器、测试证据和说明纳入同一提交。未重编译、未重启应用、未操作权限，也未重跑真人录音。[可携带证据与范围](../validation/20261031/brand-icons/README.md)。实际提交以包含本文件的Git提交为准，远端回读结果由同步完成报告给出；原机早期设计稿、构建包及私人运行数据继续保留本地。
