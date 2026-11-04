# ZiVoice 图标设计归档

这些是本会话 Z 与麦克风融合方向的设计过程稿。正式几何真源为 [ZiVoice.svg](../../native/Resources/ZiVoice.svg)，正式生成器为 [render_brand.swift](../../scripts/render_brand.swift)，接入与验证见 [图标实施记录](../../docs/implementation/brand-icons-20261030.md)。本目录不参与应用打包。

| 版本 | 意义 | 文件 |
| --- | --- | --- |
| line-v1 | 初期线条麦克风探索 | SVG、透明 PNG、纸色预览 |
| z-v2 | 加入 Z 的初稿 | SVG、透明 PNG、纸色预览 |
| z-v3 | 融合路径探索 | SVG、透明 PNG、纸色预览 |
| z-v4 | 较粗重的概念稿 | concept PNG |
| z-v5-thin | 细线方向概念稿 | PNG、预览 |
| z-v6 | 按用户草图调整的确认方向 | SVG、透明 PNG、纸色预览 |

v1–v5 为早期探索，不作为当前应用图标。v6 的路径与正式 SVG 相同；正式文件的无障碍元数据以生产资源为准。菜单栏小尺寸线宽的光学校正在正式生成器中完成。

`render-icon.swift` 是早期 macOS AppKit 设计渲染脚本；无外部依赖，直接运行会覆盖本目录对应 PNG。默认生成 v1，`--z` 生成 v2，`--fused` 生成 v3，`--sketch` 生成 v6。v4/v5 仅保留概念位图，无法由此脚本复现。复查时不要运行它覆盖设计档案；正式构建使用生产生成器。

本轮仅归档已有图形，不重新设计、不更换现用应用或菜单栏资源。预览为纯图标，不包含桌面截图、私人内容或第三方应用提取物。
