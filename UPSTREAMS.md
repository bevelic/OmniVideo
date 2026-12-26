# 上游记录

四份原始仓库独立存放在同级 OmniVideo-sources 内。产品单独初始化 Git，使用 GPLv3 基线，许可证见 LICENSE 和 Licenses 目录。本次本地开发于 2026-12-26 引入并调整以下文件。

| 来源及提交 | 对应实现 | 修改与保留 |
| --- | --- | --- |
| [OmniGet](https://github.com/tonhowtf/omniget/tree/c17f3e9e291de9dfe14608cc2c80d66aa69bc264) | Core/src/name.rs 来自 src-tauri/omniget-core/src/core/conflict.rs | 取保留文件名判断，外层路径清理和 Swift 传输独立实现。参考频道与分享流程，未移植整个下载引擎。保留 Licenses/omniget |
| [LibreGet](https://github.com/OpenSelena/libreget/tree/75fbfc0c093a87977ed48f82ef423d04e4835fa6) | Core/src/subtitle.rs 来自 src-tauri/libreget-core/src/core/subtitle_merge.rs | 移除未使用的 serde 派生，保留解析、转换、合并和测试。保留 Licenses/libreget |
| [youwee](https://github.com/vanloctech/youwee/tree/599e2c8a5b23277a7f051c927d431ff1a89759f7) | Core/src/chunk.rs 来自 src-tauri/src/services/ai.rs | 提取 chunk_transcript、split_long_text、split_by_char_limit。保留 Licenses/youwee 中的 2024 vanloctech 版权和 MIT 许可 |
| [Arroxy](https://github.com/Arroxy/Arroxy/tree/38edf693e06a2aac4b71994d2c8028b63d041f24) | Apps/Forms.swift 的批量默认格式、单行覆盖与恢复继承 | 只作交互参考，独立实现 SwiftUI，没有复制其代码或图标。Licenses/Arroxy 仅供核查 |

平台识别和监听行为参考 OmniGet 的 mobile/ios/OmniGet/Model/Site.swift、src/lib/stores/clipboard-monitor.ts，在 Apps/Platforms.swift 中按域名边界匹配，并按剪贴板变化计数读取。Apps/Logos.xcassets 中的 YouTube、Bilibili、TikTok、X 和 Instagram SVG 来自 OmniGet 的 mobile/ios/OmniGet/Resources/Assets.xcassets，Reddit 和 Twitch SVG 来自 LibreGet 的 static/brands。各平台名称及标志用于识别对应网站。Base、Fold、Crest 为本项目图标的原始矢量层。

Rust 库经 Core/Bridge.h 连接两个原生应用。当前仅跨边界传递字符串，采用小型 C 接口，未引入 UniFFI 生成器。Mac 网页提取调用本机现有工具，包内没有嵌入 yt-dlp、FFmpeg、语音模型或其他上游客户端。外部分发前须按真实随包内容复核授权、相应源码和 Apple 渠道条件。
