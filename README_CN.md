<div align="center">
  <img src="docs/assets/icon.png" width="96" height="96" alt="HoldV 图标" />
  <h1>HoldV</h1>
  <p><strong>短按 <code>⌘V</code> 照常粘贴，长按 <code>⌘V</code> 光标处直出历史。</strong></p>
  <p>一款无边界朦胧毛玻璃质感、零第三方依赖的原生 macOS 剪贴板管理器（Swift 6 + AppKit + SwiftUI）。</p>

  <p>
    <a href="https://github.com/bug-origin/HoldV/releases/latest"><img src="https://img.shields.io/github/v/release/bug-origin/HoldV?color=10B981&label=Download" alt="最新版本下载" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white" alt="Swift 6.2+" />
    <img src="https://img.shields.io/badge/第三方依赖-零依赖-10B981" alt="零第三方依赖" />
    <img src="https://img.shields.io/badge/License-MIT-3B82F6" alt="MIT License" />
  </p>

  <p><a href="README.md">English</a> · <strong>简体中文</strong></p>
</div>

---

## 为什么做 HoldV？

传统剪贴板软件总要你背新快捷键、在屏幕中央弹一个笨重的大窗口，打断原本流畅的输入心流。**HoldV** 直接融进你每天按上百次的 `⌘V` 肌肉记忆里：

- **一个键搞定全部粘贴（`⌘V`）**：
  - **短按 `⌘V`**：零弹窗、零延迟，照常原味秒贴最新一条。
  - **长按 `⌘V`（约 0.22 秒，可调灵敏度）**：直接在当前**文字输入光标处**（不支持光标坐标的应用自动贴合鼠标位置）浮出一张迷你无边界毛玻璃历史列表。
  - **类 `⌘Tab` 极速切换**：长按呼出后继续按住 `⌘`、连按几下 `V` 选中历史条目，**松开 `⌘` 瞬间自动粘贴**。
  - **零额外快捷键负担**：只保留 `⌘V` 与点击菜单栏图标，极简零配置。
- **无边界朦胧毛玻璃与零学习成本**：
  - 高斯羽化边缘毛玻璃，没有生硬边框与多余工具栏；配备 GPU 方向感知浮现/退场动效、按下微缩放物理反馈，并完整适配系统「减弱动态效果」。
  - 打开后**单击即贴**、**直接打字即搜**（支持搜文本、**图片 OCR 文字/物体场景/二维码**、**视频关键帧字幕与画面**、**PDF/Word/Excel/PPT 文档正文**，以及 `python`、`sql`、`word`、`excel`、`ppt`、`视频` 等别名）、**高亮行右侧一键置顶**；辅助功能采用主流**悬浮拖拽授权引导**，把 HoldV 图标直接拖进上方系统设置列表即可秒速激活。
- **全能自动实时预览**：
  - 悬停即自动预览——视频直接内置**静音循环播放**（支持暂停/开声/拖进度条）、**Word / Excel / PPT / Pages / Numbers / Keynote / 3D / 字体**实时多页多表预览（原生 `QLPreviewView`）、PDF 连续翻页、GIF 动图直播、20+ 编程语言语法高亮、Markdown 渲染、CSV/TSV 表格、JWT/时间戳解析与 ZIP 免解压目录透视。
- **120Hz 极致流畅度**：
  - 搜索结果缓存 + `O(1)` 哈希查找 + 预计算 `Equatable` 行级精准剪枝 + 全量后台 `@concurrent` 异步解码 + 渐进式虚拟分页，上千条历史依旧丝滑跟手。
- **本地优先隐私保护与安全自动更新**：
  - 所有剪贴板历史 100% 保存在本机（SQLite WAL + SHA-256 内容寻址，零上传、零埋点）；默认跳过密码管理器与 `org.nspasteboard.ConcealedType` 隐私标记，并对 API Key / Token / 短信验证码自动打码。支持通过 GitHub Releases 一键更新（经 SHA-256 与 Apple Developer ID 验签，可在设置中关闭自动检查）。详见 [SECURITY.md](SECURITY.md)。

---

## 支持的格式与预览能力

| 类型 | 采集与还原 | 实时预览 |
|---|---|---|
| **纯文本 / 富文本**（`RTF` / `RTFD` / `HTML`） | 保留原格式粘贴；`⇧↩` 或 `⌥+单击` 纯文本粘贴 | 富文本样式或清爽正文滚动预览 |
| **代码 / JSON / 结构化文本** | 保持原文无损粘贴 | **20+ 语言语法高亮**、压缩 JSON 自动美化、**Markdown** 渲染、**CSV/TSV 表格**、**JWT 解码**、**Unix 时间戳**、`.env`/请求头与彩色错误日志 |
| **颜色色值**（`HEX` / `RGB` / `HSL` / 系统 `NSColor`） | 文本色值与系统取色板均自动识别 | 实景色块 + 一键复制 **HEX / RGB / HSL** |
| **网页链接** | 支持文本链接与 `public.url` | 域名高亮 + **Query 参数拆解** + `⌘O` 直接在浏览器打开 |
| **图片 / 动图 / 矢量图**（`PNG` / `JPG` / `HEIC` / `WebP` / `GIF` / `RAW` / `SVG` / `Data-URI`） | 自动矫正 EXIF 方向并持久落盘（兼容微信等聊天软件缓存图片） | 列表清晰缩略图 + 侧边高清大图与 **GIF 动图实时播放** |
| **PDF 文档** | `↩` 粘贴文件本身，`⇧↩` 粘贴路径 | 原生 **`PDFView` 连续多页滚动预览** + 总页数标注 |
| **视频文件**（`MP4` / `MOV` / `M4V` / `MKV` / `WebM`…） | `↩` 粘贴文件，`⇧↩` 粘贴路径 | **侧边直接播放视频**（默认静音循环，支持暂停、开声与进度条拖拽） |
| **音频文件**（`MP3` / `M4A` / `WAV` / `FLAC`…） | `↩` 粘贴文件，`⇧↩` 粘贴路径 | 专辑封面/声波卡片 + **可拖拽进度条轻声试听** |
| **Word / Excel / PPT / iWork / 设计 / 3D / 字体** | `↩` 粘贴文件，`⇧↩` 粘贴路径 | 系统原生 **`QLPreviewView` 多页/多表交互实时预览** |
| **源码文件 / 文件夹 / ZIP 压缩包** | `↩` 粘贴文件/文件夹，`⇧↩` 粘贴路径 | 源码语法高亮、CSV/Markdown 实时渲染、文件夹清单与 **ZIP 免解压目录透视** |

---

## 常用交互速查

| 操作 | 快捷键 / 手势 |
|---|---|
| 正常粘贴最新一条 | 短按 `⌘V` |
| 在光标处呼出历史 | **长按 `⌘V`（约 0.22 秒）** · 左键点击菜单栏图标 |
| 类 `⌘Tab` 连续切换并粘贴 | 长按 `⌘V` 呼出后保持按住 `⌘`，连按 `V` 切换，松开 `⌘` 即贴 |
| 粘贴选中条目 | **单击** · `↩` · `⌘1`–`⌘9` |
| 纯文本粘贴 / 粘贴文件路径 | `⌥+单击` · `⇧↩` · `⇧⌘1`–`⇧⌘9` |
| 连续粘贴多次（2–50 次） | `⌘+` / `⌘-` · 右键「连续粘贴」 |
| 直接拖出图片 / 文件 / 文本 | 按住任意历史条目直接拖拽到其他应用 |
| 仅复制不自动上屏 | `⌘C`（图片预览选中实况文本时直接复制选中文字） |
| 置顶 / 取消置顶 | 点击行内图钉图标 · `⌘P` |
| 删除条目（支持 4.5 秒内撤销） | `⌘⌫`（按 `⌘Z` 立即无损恢复） |
| 打开链接 / 在访达中定位文件 | `⌘O` |
| 打开偏好设置 | `⌘,` · 面板右上角 `···` · 右键菜单栏图标 |

---

## 下载与安装

### Homebrew 一键安装（推荐）
```bash
brew install --cask bug-origin/tap/holdv
```

> **Homebrew 7+ 提示**：首次安装第三方 Tap 如提示信任，执行一次 `brew trust bug-origin/tap` 即可。
> 后续可通过 `brew upgrade --cask holdv` 升级，或直接在应用内通过 GitHub Releases 一键更新。

### 直接下载安装包
前往 [GitHub Releases](https://github.com/bug-origin/HoldV/releases/latest) 下载经过 Apple Developer ID 签名与公证的 **`HoldV-1.1.2-arm64.dmg`**，双击打开后将 **HoldV** 拖入 **Applications（应用程序）** 文件夹即可直接运行。后续版本可直接在应用内通过 GitHub Releases 一键更新。

### 从源码构建与运行

#### 环境要求
- **运行环境**：macOS 14.0 (Sonoma) 及以上（Apple Silicon）
- **源码编译**：Swift 6.2+ / Xcode 26+

```bash
git clone https://github.com/bug-origin/HoldV.git
cd HoldV

# 运行核心层 Swift Testing 单元测试
swift test

# 编译 Release 版本并打包 build/HoldV.app
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# 启动应用
open build/HoldV.app

# 可选：同时打包 DMG/ZIP 发布包，或直接安装到 /Applications
./scripts/build_app.sh --dmg
./scripts/build_app.sh --install
```

### 辅助功能拖拽授权与新手引导

HoldV 依赖 macOS **辅助功能**权限实现「长按 `⌘V` 接替」「输入光标精准定位」和「选中自动上屏」：

1. 首次打开 HoldV 会自动弹出权限引导页，点击 **「前往系统设置开启」**。
2. 系统设置会自动跳转至「隐私与安全性 → 辅助功能」，窗口正下方自动停靠迷你 HoldV 拖放卡。
3. 开启列表中的 **HoldV** 开关，或直接把 **HoldV 图标**拖进上方列表；授权后即刻自动生效并展示 3 步快速上手引导，无需重启。

> **关于自编译未签名版本**：GitHub Releases 发布的官方包已经过 Developer ID 签名与 Apple 公证，可直接打开；若自行无证书编译并分发给他人遇到 Gatekeeper 拦截，在终端执行一次 `xattr -cr /Applications/HoldV.app` 即可。

---

## 隐私安全与开源协议

HoldV 的所有剪贴板历史均仅保存在本机 `~/Library/Application Support/HoldV/`，绝不上传任何用户内容；可选的 GitHub Releases 版本检查仅拉取公开版本信息并可在设置中随时关闭，详阅 [SECURITY.md](SECURITY.md)。欢迎通过 [CONTRIBUTING.md](CONTRIBUTING.md) 参与共建，版本记录见 [CHANGELOG.md](CHANGELOG.md)。

本项目基于 [MIT License](LICENSE) 开源。
