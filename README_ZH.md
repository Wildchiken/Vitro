<div align="center">
  <img src="docs/assets/hero_zh.png" alt="Vitro 主视觉预览" width="100%" />

  <h1>Vitro</h1>
  <p>
    <strong>面向 DeepSeek API 的独立开源纯原生 SwiftUI iOS / iPadOS 客户端</strong><br />
    零 Swift / SPM 第三方依赖 · 协议直连 · 支持 iOS 18+ 与 iOS 26 液态玻璃（Liquid Glass）
  </p>

  <p>
    <a href="README.md">English</a> | <strong>简体中文</strong>
  </p>

  <p>
    <img src="https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%2018.0%2B-1A1815?style=flat-square" alt="平台: iOS / iPadOS 18.0+" />
    <img src="https://img.shields.io/badge/Tested-Xcode%2027.2-4D6BFE?style=flat-square" alt="Tested with Xcode 27.2" />
    <img src="https://img.shields.io/badge/Dependencies-0%20Swift%20Packages-2B6B73?style=flat-square" alt="零 Swift 第三方依赖" />
    <img src="https://img.shields.io/badge/License-MIT-4F483E?style=flat-square" alt="MIT 开源协议" />
  </p>
</div>

> [!NOTE]
> **非官方声明**：Vitro 是参照 [`deepseek-ai/chat-demo`](https://github.com/deepseek-ai/chat-demo) 协议实现的独立开源第三方客户端，支持 DeepSeek API 及兼容 Anthropic Messages 协议的自建代理；本项目与深度求索（DeepSeek）无任何官方关联或授权关系。

---

## 核心特性

- **纯原生苹果体验与 iOS 26 液态玻璃**：最低兼容 **iOS / iPadOS 18.0**，在 **iOS 26+** 自动启用 Liquid Glass（`glassEffect` / `GlassEffectContainer` / `.buttonStyle(.glass)`），旧系统优雅退回系统半透明材质；完整支持大号无障碍字体（`AX3`）、运行时中英双语切换及原创**白瓷底 × `#4D6BFE` 液态蓝玻璃**图标（适配浅色 / 深色 / 着色模式）。
- **直连 DeepSeek API 协议（无需自建后端）**：
  - `POST /anthropic/v1/messages` 流式 SSE 对话：支持深度思考（DeepThink）、智能搜索、边想边搜、`read_link` 签名回传、自动生成标题、输出截断或停止后自动前缀续写，以及每段对话独立的模型/提示词/模式隔离。
  - `POST /anthropic/v1/files` 并发上传图片与文档（`rich_layout_recognition` / `user_data`），内置 `file_id` 失效自愈重传。
  - 基于系统**钥匙串（Keychain）**的多 API 配置档切换，支持自定义 Base URL 与代理地址。
  - `POST /v1/tools/asr` & `POST /v1/tools/tts` 实时语音提问（`vDSP` 频谱波形）与 24 kHz 裸 PCM 流式语音朗读。
- **分支对话树与原子本地存储**：
  - 完整 `parentId` / `selectedChildId` 消息树：支持编辑历史提问、重新生成与内联版本切换 `‹ 1 / 2 ›`。
  - 基于原子写入文件仓库（`SessionRepository`）管理对话树、本地附件与每会话独立草稿；支持置顶会话、防误删撤销（含流式生成中删除后撤销恢复）及自研 **SQLite FTS5** 中英文全文检索索引。
- **零依赖原生 Markdown + 离线数学/图表渲染**：
  - 自研 CommonMark/GFM 增量解析器与 AST 差异缓存，支持多语言代码高亮、对齐表格、任务列表、网页引用角标 `[citation:N]` 与来源面板，以及自动区分货币 `$5` 与行内公式 `$E=mc^2$`。
  - 共享离屏 `WKWebView` 离线加载内置 **KaTeX 0.16.22**（精确基线对齐）与 **Mermaid 11.10.1**（支持图表/源码实时切换）。
- **深度系统级集成**：
  - **iPadOS 多窗口隔离**：每扇窗口独立管理导航栈、Toast、弹窗与滚动锚点（`WindowSessionController`），并适配 `NavigationSplitView` 与 iPhone 全画布侧滑抽屉。
  - **系统扩展与快捷触发**：iOS 分享扩展（`DeepSeekShareExtension`）、主屏幕/锁屏小组件与 iOS 18 控制中心按钮（`DeepSeekWidgetsExtension`）、**Siri / 快捷指令**（`AppIntents`）、**Spotlight** 全文检索索引，以及 `vitro://`（向下兼容 `deepseekchat://`）深链路由。
  - **开放数据迁移**：支持无损导入/导出 DeepSeek `export_format_version: 3` 历史对话 ZIP 归档（纯 Swift STORE / DEFLATE 与 CRC-32 校验），并支持导出 Markdown（`.md`）与排版 PDF（`.pdf`）。

---

## 界面与图标预览

<p align="center">
  <img src="docs/assets/screenshots_gallery_zh.png" alt="Vitro iPhone 界面展示" width="100%" />
</p>

<p align="center">
  <img src="docs/assets/icon_variants.png" alt="Vitro 三态应用图标展示" width="85%" />
</p>

---

## 快速开始

### 环境要求

- **Xcode 27.2**（本项目开发与测试所用版本）。Liquid Glass API 至少需要 iOS 26 SDK，更早的 Xcode 版本未经测试。
- 运行系统：**iOS / iPadOS 18.0+**

### 构建与运行

1. **克隆仓库**

   ```sh
   git clone https://github.com/<your-username>/<repo-name>.git
   cd <repo-name>
   ```

2. **（仅真机签名需要）配置本地 `.xcconfig`**

   无签名模拟器运行与 CI 会直接使用 `Config/Base.xcconfig` 中的默认公共配置（`org.vitrochat.app`）。若要在个人 iPhone / iPad 真机安装运行，复制模板创建本地配置即可（已被 `.gitignore` 忽略，不会污染提交记录）：

   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```

   在 `Config/Local.xcconfig` 中填写你自己的 `APP_BUNDLE_ID`、`APP_GROUP_ID` 与 `DEVELOPMENT_TEAM`。

3. **打开 `DeepSeekChat.xcodeproj` 并填写 API Key**

   选择 `DeepSeekChat` Scheme 运行即可。首次打开引导页（或进入 **设置 → 账户与 API**）填入 DeepSeek API Key 或兼容代理地址后即可开始使用。

> [!IMPORTANT]
> **从旧版本迁移数据**：由于开源版默认包名（Bundle ID）已更换为 `org.vitrochat.app`，安装新版后会使用独立沙盒容器，**不会自动迁移旧版数据**。请先在旧版应用中导出历史对话 ZIP 归档（**设置 → 数据与隐私 → 导出历史记录**），再在新版 Vitro 中导入该 ZIP，并重新填写 API Key（钥匙串数据无法跨包名继承）。

---

## 命令行检查与测试

所有脚本共享 `build/ModuleCache`，请按顺序依次运行：

```sh
# 主 Target 全量 Swift 快速类型检查
./scripts/typecheck.sh

# macOS 原生无 UI 单元测试套件（30 套：SSE、分支树、FTS5、ZIP32、Markdown、多窗口路由与分享导入等）
./scripts/test.sh

# 无签名完整构建 iOS 模拟器包（主应用 + Share Extension + Widgets Extension）
./scripts/build.sh

# 临时模拟器 XCUITest 回归套件（iPhone + iPad 多窗口、抽屉、设置、引导与 AX3 布局）
./scripts/uitest.sh
```

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) 已配置在 push 与 PR 时自动执行 `test.sh`、`typecheck.sh` 与 `build.sh`。该工作流需要预装 Xcode 27.x 的 runner 镜像，尚未在 GitHub 托管 runner 上实际验证。

---

## 目录结构

```text
Config/
  Base.xcconfig               默认 Bundle ID、App Group 与应用名 (`Vitro`)
  Local.xcconfig.example      本地真机签名覆盖模板（已加入 .gitignore）
  Info.plist                  主应用 URL Scheme (`vitro://`)、App Group 与窗口活动声明
  *.entitlements              参数化 App Group 权限配置 (`$(APP_GROUP_ID)`)
DeepSeekChat/
  App/                        应用入口与场景路由 (`DeepSeekChatApp`)
  Core/                       无 UIKit 核心层（由 macOS 单测直接原生编译）
    API/                      协议模型、SSE 流式解析器、HTTP / 文件 / 语音客户端
    Chat/                     消息树、分支合并、SQLite FTS5 搜索、原子文件仓库
    DI/                       协议抽象、`DeepLink` 解析、`WindowRouting`、`SharedHandoffStore`
    L10n/                     中英双语模块化词典
    Settings/                 多配置档 `AppSettings` 与钥匙串封装
  Features/
    History/                  纯 Swift ZIP32 + CRC-32 导入导出（兼容 v3 格式）
    Location/                 省市与国家地区目录（用于搜索本地化）
    Markdown/                 增量 AST 解析、代码高亮与离线 KaTeX/Mermaid 渲染
    Speech/                   `AVAudioEngine` 录音频谱与 24 kHz 裸 PCM 播报
    SystemIntegration/        Siri Shortcuts、Spotlight 索引与后台任务延续
  UI/                         RootView、侧栏、对话时间线、输入框、引导页、二级设置页
  Resources/
    Assets.xcassets/          白瓷底 × `#4D6BFE` 液态蓝玻璃三态 AppIcon 与色彩资源
    WebRender/                内置离线 `KaTeX` 0.16.22 与 `Mermaid` 11.10.1 资源
DeepSeekShareExtension/       系统分享扩展（支持图片/文档/网页通过 App Group 传回主应用）
DeepSeekWidgetsExtension/     主屏/锁屏小组件与 iOS 18 控制中心控件
Tests/                        30 套纯 Swift 单元测试入口
DeepSeekChatUITests/          iPhone 与 iPad 端到端 UI 回归测试
```

---

## 开源许可与第三方致谢

- **Vitro** 基于 [MIT License](LICENSE) 开源。
- 接口协议参考 [`deepseek-ai/chat-demo`](https://github.com/deepseek-ai/chat-demo)（MIT License）。
- `DeepSeekChat/Resources/WebRender/` 内置离线渲染组件均遵循 MIT 许可：
  - [`KaTeX`](DeepSeekChat/Resources/WebRender/KATEX_LICENSE.txt)（`0.16.22`，MIT License）
  - [`Mermaid`](DeepSeekChat/Resources/WebRender/MERMAID_LICENSE.txt)（`11.10.1`，MIT License）
