<div align="center">
  <img src="docs/assets/icon.png" width="84" height="84" alt="HoldV 图标" />
  <h1>HoldV</h1>
  <p>一个轻量的 macOS 剪贴板历史工具。短按 <code>⌘V</code> 正常粘贴，长按 <code>⌘V</code> 打开历史记录。</p>
  <p>
    <a href="https://github.com/bug-origin/HoldV/releases/latest"><img src="https://img.shields.io/github/v/release/bug-origin/HoldV?color=10B981&label=Release" alt="最新版本" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-000000" alt="Apple Silicon" />
    <img src="https://img.shields.io/badge/License-MIT-3B82F6" alt="MIT License" />
  </p>
  <p><a href="README.md">English</a> · <strong>简体中文</strong> · <a href="https://holdv.app">holdv.app</a></p>
</div>

HoldV 是一个常驻菜单栏的 macOS 剪贴板历史工具，用来保存你复制过的文字、图片和文件，需要时快速找回粘贴。

- **体积很小**：DMG 安装包约 3.1 MB，安装后应用本体约 7.0 MB。
- **纯原生 Swift**：使用 Swift + AppKit + SwiftUI 编写，没有任何第三方依赖。
- **原生中英双语**：支持简体中文与 English，默认自动跟随系统语言。
- **完全离线**：所有剪贴板记录、缩略图和识别索引都只保存在本机，不上传任何数据。（应用内附带可选的 GitHub 版本更新检查，可在设置里关闭。）
- **使用简单，没有学习成本**：不用记新快捷键。短按 `⌘V` 照常粘贴最新内容，长按 `⌘V`（约 0.22 秒）在光标旁弹出历史列表，点一下或松手就贴。

---

## 安装

需要 macOS 14.0 (Sonoma) 及以上版本（Apple Silicon）。

### 直接下载安装包

前往 [GitHub Releases](https://github.com/bug-origin/HoldV/releases/latest)（或官网 [holdv.app](https://holdv.app)）下载经过 Apple Developer ID 签名与公证的 **`HoldV-1.3.0-arm64.dmg`**，打开后拖进「应用程序」文件夹即可。后续版本可直接在应用内通过 GitHub Releases 一键更新。

### 首次打开设置

HoldV 需要 macOS 辅助功能权限来区分短按/长按 `⌘V`、读取输入光标位置并执行自动粘贴。首次启动只需点一下「打开系统设置」，HoldV 会自动注册进列表并弹出智能贴边跟随的助手浮窗，打开开关即刻生效无需重启，随后通过 3 张极简动画卡片 5 秒上手（后续可随时在菜单栏、弹窗 `•••` 或设置中重看）。

### 从源码编译

需要 Swift 6.2+ / Xcode 26+。

```bash
git clone https://github.com/bug-origin/HoldV.git
cd HoldV
swift test
./scripts/build_app.sh
open build/HoldV.app
```

---

## 项目介绍

### 基本操作

| 操作 | 方式 |
|---|---|
| 正常粘贴最新一条 | 短按 `⌘V` |
| 打开剪贴板历史 | 长按 `⌘V`（约 0.22 秒），或点击菜单栏图标 |
| 连续切换历史条目 | 长按 `⌘V` 呼出后按住 `⌘` 连按 `V`，松开 `⌘` 粘贴 |
| 粘贴选中项 | 单击、`↩` 或 `⌘1`–`⌘9` |
| 纯文本粘贴 / 粘贴文件路径 | `⌥+单击`、`⇧↩` 或 `⇧⌘1`–`⇧⌘9` |
| 连续粘贴多次（`1–999` 次，自适应推荐） | 弹窗内连按两次 `⌘V` 打开/关闭次数卡，`⌘+` / `⌘-`，或右键「连续粘贴」 |
| 拖拽到任意输入框或软件 | 按住条目直接拖拽（文本松手自动聚焦并输入任意输入框，按住 `⌥` 去格式；图片/文件原生拖放） |
| 仅复制不粘贴 | `⌘C`（在图片预览里选中文字时会复制选中的实况文本） |
| 置顶 / 取消置顶 | 点击行内图钉或 `⌘P` |
| 删除（4.5 秒内可撤销） | `⌘⌫`，按 `⌘Z` 撤销 |
| 打开链接 / 访达定位文件 | `⌘O` |
| 打开偏好设置 | `⌘,` 或右键菜单栏图标 |

### 支持的内容与预览

选中或悬停条目时，旁边会自动显示内容预览：

- **文本与富文本**：保留原格式粘贴，按 `⇧↩` 可去格式粘贴纯文本。
- **代码与结构化文本**：支持 20 多种常见语言语法高亮（Swift、Python、TypeScript、Go、Rust、SQL、JSON、Shell、YAML、Diff、Dockerfile 等），预览内一键**格式化 / 压缩 / 原文**切换、**代码块折叠展开**与粘贴格式化结果；支持 Markdown 渲染/源码切换、CSV/TSV 表格点选与 Markdown/JSON 导出、JWT 载荷/头部分解、Base64 文本解码、Unix 时间戳、`.env` 键值与日志查看。
- **链接与颜色**：链接显示域名与可点选 Query 参数，颜色支持色块预览、WCAG 对比度徽章与 HEX / RGB / HSL 一键复制。
- **图片与矢量图**：支持 PNG、JPG、HEIC、WebP、GIF 动图、SVG 和 Base64 图片；预览支持**触控板双指捏合 / 轻点 / 滚轮缩放（最高 600%）与拖拽平移**、**90° 旋转**、实况文本（Live Text）划词复制、**Base64 / SVG 一键转为真实图片**（及图片反向转 Base64）、压缩为 JPG 粘贴与保存到桌面。
- **文件、音视频与文档**：
  - 视频（`MP4` / `MOV` / `MKV` / `WebM` 等）可直接在预览区播放（默认静音，支持暂停、开声、进度条、**缩放与拖拽**、**0.5×–2× 倍速播放**和**一键截帧保存 PNG**）。
  - 音频（`MP3` / `M4A` / `WAV` / `FLAC` 等）支持内联试听。
  - PDF 使用原生 `PDFView` 滚动翻页，并内置**离线 PDF 工具箱**（合并、压缩、斜向水印、高清 PNG 导出）。
  - Word、Excel、PPT、RTF 内置**原生 Office 阅读器**并支持可缩放 Quick Look 预览（同时支持 Pages、Numbers、Keynote、PSD、USDZ、字体文件）。
  - 文件夹与多格式压缩包（`ZIP` / `TAR` / `7z` 等）支持交互式树状浏览、单文件提取与后台完整解压。

### 搜索与实用功能

- **100× 离线极速搜索（SQLite v2 + FTS5 + Bloom 过滤）**：底层冷热数据分离与 FTS5 三元组索引，叠加后台 Apple Vision 离线识别图片文字（OCR）、二维码、画面物体、视频关键帧文字及 PDF / Office 文档正文，数千条历史也能打字即出。
- **MacBook 刘海灵动岛剪贴板（可在设置/菜单栏开关）**：每次 `⌘C` 刘海丝滑吸入确认，鼠标划向刘海（外接屏自动切换为顶中悬浮胶囊）120Hz 弹性展开卡片栏，支持拖入保存、拖出粘贴、侧翼显示后台任务进度，点击 `🔍` 平滑展开为实时模糊搜索框。
- **离线视觉魔棒（一键抠图贴纸 + 截图智能打码）**：依托 macOS 14+ 原生 Neural Engine，预览卡或右键一键离线抠图（支持手账白边透明贴纸 PNG），或自动识别并毛玻璃/马赛克打码人脸、手机号、邮箱、身份证、银行卡、API Key 与验证码，全程零联网。
- **离线媒体、开发者与批处理工具**：一键去除 EXIF、压缩 JPG / MP4、视频转 GIF、SHA-256 校验、Markdown ↔ 富文本互转、JSON ↔ YAML、Cron 未来 5 次执行时间、活体转换芯片、macOS 15+ 原生离线翻译、隔空投送 / 系统分享，以及多选批量合并、打包 ZIP 或合成 PDF。
- **二维码**：识别到图片或视频里的二维码可直接打开或复制；选中的文字和链接也能一键生成二维码给手机扫。
- **右键处理与别名**：支持去除链接追踪参数（保留正常业务参数和原编码）、去空行并保留代码缩进、JSON 格式化/压缩、Base64/URL 解码、命名风格转换，以及给常用记录设别名方便搜索。
- **敏感内容自动打码 & 录屏隐身**：API Key、Token、私钥和短信验证码在列表、预览和删除撤回提示里默认打码显示，粘贴时自动还原原文；并支持录屏/共享屏幕隐身保护。
- **GitHub 自动更新**：每 24 小时检查一次 GitHub Releases（可在设置里关闭），下载后校验 SHA-256 与 Apple Developer ID 签名，确认一致后再替换重启。

---

## 隐私与开源协议

- 所有剪贴板历史保存在 `~/Library/Application Support/HoldV/`（本地 SQLite 与文件目录），不会上传到任何服务器。
- 自动跳过常见密码管理器及带有 `nspasteboard.org` 隐私标记的复制内容。
- 详细说明见 [SECURITY.md](SECURITY.md)，更新记录见 [CHANGELOG.md](CHANGELOG.md)，参与贡献见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 基于 [MIT License](LICENSE) 开源。
