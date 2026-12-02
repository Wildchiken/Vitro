<p align="center"><img src="docs/assets/hero_zh.png" alt="Vitro 在 iPhone 上的界面：含公式、代码和表格的对话，以及长图预览" width="100%"></p>

# Vitro

原生 iPhone / iPad AI 对话应用，面向 DeepSeek API 及兼容服务。SwiftUI 编写，不依赖任何 Swift 第三方包。

需要 iOS / iPadOS 18 或更高版本。目前没有 App Store 版本，需要用 Xcode 从源码构建，见[运行](#运行)。

[English](README.md) · 简体中文

> 非官方项目，与 DeepSeek 无隶属、授权或背书关系；文中 “DeepSeek” 仅用于说明 API 兼容性。需要自备 API Key。

## 功能

- **对话**：深度思考、联网搜索、图片与文档、语音输入和朗读
- **分支**：编辑提问、重新生成、切换版本，每个对话独立设置模型
- **阅读**：Markdown、代码高亮、离线公式与 Mermaid 图表，可在对话内查找文字
- **分享**：挑选消息生成一张长图（先预览），也可引用或分享单条消息
- **服务**：多个 API 配置，可自定义兼容网关的地址，一键刷新模型列表
- **iPad**：多窗口、自适应侧栏、键盘快捷键
- **系统**：分享扩展、小组件、控制中心、快捷指令、Spotlight
- **数据**：对话保存在本机，API Key 存入钥匙串，支持导入和导出

<p align="center"><img src="docs/assets/gallery_zh.png" alt="挑选消息生成长图、深色模式下的公式与代码、设置 API Key、深度思考的推理过程，以及 iPad 上并排的对话列表和聊天" width="100%"></p>

## 运行

需要 Xcode 27（在 27.2 上测试）和 iOS / iPadOS 18 以上的设备或模拟器。

1. 克隆仓库，打开 `DeepSeekChat.xcodeproj`
2. 选择 `DeepSeekChat` 并运行
3. 填入 [DeepSeek API Key](https://platform.deepseek.com/api_keys)

真机运行先执行 `cp Config/Local.xcconfig.example Config/Local.xcconfig`，再填写自己的 Bundle ID、App Group 和 Team ID。

## 隐私

没有自建服务器，开发者不收集任何数据，也不做统计分析。API Key 只保存在本机钥匙串，仅发送到你配置的 API 地址。对话、附件、录音，以及你在设置中填写的地区或城市（未设置时不发送；设置后会随对话上下文发送，不限于联网搜索），只会发送到你配置的 API 地址。来源网站的图标直接从来源站点同一主机加载，不跟随跨域名重定向。回答中的远程图片不会自动加载，仅在你点击后通过 HTTPS 从其网址加载。回答内容由 AI 生成，应用内已有标注，请自行甄别后再使用。

## 参与和许可

开发说明见 [CONTRIBUTING](CONTRIBUTING.md)，版本记录见 [CHANGELOG](CHANGELOG.md)，安全问题请按 [SECURITY](SECURITY.md) 私下报告。代码采用 [MIT](LICENSE) 许可，部分移植自 [deepseek-ai/chat-demo](https://github.com/deepseek-ai/chat-demo)，其余见[第三方声明](THIRD_PARTY_NOTICES.md)。
