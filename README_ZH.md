<p align="center"><img src="docs/assets/hero_zh.png" alt="Vitro：iPhone 和 iPad 上的原生 AI 对话应用" width="100%"></p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-18%2B-black?logo=apple" alt="iOS / iPadOS 18 及以上">
  <img src="https://img.shields.io/badge/UI-SwiftUI-0A84FF" alt="SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="MIT 许可"></a>
</p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b> · <a href="#安装">安装</a> · <a href="#构建">构建</a> · <a href="#隐私">隐私</a></p>

<p align="center"><sub>非官方项目，与 DeepSeek、Anthropic、OpenAI 均无隶属、授权或背书关系；名称仅用于说明 API 兼容性。</sub></p>

## 功能

- **对话**：深度思考、联网搜索、图片与文档、语音输入、朗读
- **阅读**：Markdown、代码高亮、离线公式、Mermaid、对话内查找
- **整理**：分支版本、每个对话单独选模型、搜索、置顶
- **分享**：挑几条消息，生成一张长图
- **原生**：iPad 多窗口、小组件、控制中心、快捷指令、Spotlight、分享扩展
- **自主**：自备 Key 和服务地址、多套 API 配置、记录存本机、ZIP 导出
- **接口**：DeepSeek、Claude 或任意 OpenAI 兼容服务；语音可单独指定配置

## 截图

<p align="center">
  <img src="docs/assets/shot-reasoning-zh.png" width="24%" alt="先看推理，再看答案">
  <img src="docs/assets/shot-share-zh.png" width="24%" alt="挑选消息生成长图">
  <img src="docs/assets/shot-dark-zh.png" width="24%" alt="深色模式下的公式与代码">
  <img src="docs/assets/shot-setup-zh.png" width="24%" alt="设置 API Key">
</p>
<p align="center"><img src="docs/assets/shot-ipad-zh.png" width="97%" alt="iPad：对话列表与聊天并排"></p>

## 安装

没有 App Store 版本。从 [Releases](https://github.com/Wildchiken/Vitro/releases/latest) 下载 `.ipa`，用 Sideloadly、AltStore 之类的侧载工具安装，工具会用你自己的 Apple ID 签名；免费账号每 7 天要续签一次。需要 iOS / iPadOS 18 以上。

## 构建

SwiftUI 编写，不依赖第三方 Swift 包。需要 Xcode 27（在 27.2 上测试）。

```bash
git clone https://github.com/Wildchiken/Vitro.git
open Vitro/DeepSeekChat.xcodeproj
```

运行 `DeepSeekChat` scheme，选择接口类型并填入你的 Key。思考和联网搜索支持 DeepSeek 和 Claude；Claude 没有语音接口。真机运行前先把 `Config/Local.xcconfig.example` 复制为 `Config/Local.xcconfig`，填上自己的 Bundle ID、App Group 和 Team ID。

## 隐私

- 没有自建服务器，不做统计分析，开发者拿不到任何数据。
- Key 只存本机钥匙串；对话、附件、录音只发到你设置的 API 地址（语音可以单独设置）。
- 回答里的远程图片，点了才加载。

<details>
<summary>更多细节</summary>

- 在设置里填了地区或城市，会随对话一起发到该地址（关掉联网搜索也一样）；没填就不发。
- 来源网站的图标直接从来源站点同一主机加载，不跟随跨域名重定向。
- 远程图片通过 HTTPS 加载。
- 回答由 AI 生成，应用内有标注，请自行甄别后再使用。

</details>

---

<p align="center"><sub><a href="CONTRIBUTING.md">参与开发</a> · <a href="CHANGELOG.md">版本记录</a> · <a href="SECURITY.md">安全问题</a> · <a href="LICENSE">MIT 许可</a>，部分移植自 <a href="https://github.com/deepseek-ai/chat-demo">deepseek-ai/chat-demo</a>（<a href="THIRD_PARTY_NOTICES.md">第三方声明</a>）</sub></p>
