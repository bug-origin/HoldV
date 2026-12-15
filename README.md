<div align="center">
  <img src="docs/assets/icon.png" width="84" height="84" alt="HoldV Icon" />
  <h1>HoldV</h1>
  <p>A lightweight, native macOS clipboard manager. Tap <code>⌘V</code> to paste as usual; hold <code>⌘V</code> to open your clipboard history.</p>
  <p>
    <a href="https://github.com/bug-origin/HoldV/releases/latest"><img src="https://img.shields.io/github/v/release/bug-origin/HoldV?color=10B981&label=Release" alt="Latest Release" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-000000" alt="Apple Silicon" />
    <img src="https://img.shields.io/badge/License-MIT-3B82F6" alt="MIT License" />
  </p>
  <p><strong>English</strong> · <a href="README_CN.md">简体中文</a> · <a href="https://holdv.app">holdv.app</a></p>
</div>

HoldV is a small macOS menu bar app that saves what you copy and lets you paste older items without learning new shortcuts.

- **Small footprint**: ~3.1 MB DMG installer (~7.0 MB installed).
- **Pure native Swift**: Built with Swift, AppKit, and SwiftUI with zero third-party dependencies.
- **Bilingual (EN & 中文)**: Native English and Simplified Chinese UI — follows your macOS system language by default.
- **Offline by default**: All clipboard history, thumbnails, and OCR indexes stay on your Mac. Nothing is uploaded. (An optional GitHub Releases update check is included and can be turned off in Preferences.)
- **Nothing to learn**: Short tap `⌘V` works like normal paste. Hold `⌘V` (~0.22s) to open your history near the cursor.

---

## Install

Requires macOS 14.0 (Sonoma) or newer on Apple Silicon.

### Direct Download

Download the signed and notarized **`HoldV-1.3.0-arm64.dmg`** from [GitHub Releases](https://github.com/bug-origin/HoldV/releases/latest) (or [holdv.app](https://holdv.app)) and drag **HoldV** into **Applications**. Future updates can be installed directly inside HoldV via GitHub Releases.

### First-Time Setup

HoldV needs macOS **Accessibility** permission to tell short tap vs. long press on `⌘V`, locate the text cursor, and paste selected items. When you first launch HoldV, a streamlined one-button setup registers HoldV in System Settings automatically with a live-docked helper pill, followed by a crisp 3-card interactive visual walkthrough (always re-accessible from the Menu Bar, popup `•••`, or Preferences).

### Build from Source

Requires Swift 6.2+ / Xcode 26+.

```bash
git clone https://github.com/bug-origin/HoldV.git
cd HoldV
swift test
./scripts/build_app.sh
open build/HoldV.app
```

---

## What It Does

### How You Use It

| Action | Shortcut / Gesture |
|---|---|
| Paste latest item | Short tap `⌘V` |
| Open clipboard history | Hold `⌘V` (~0.22s), or click the menu bar icon |
| Step through recent items | Hold `⌘`, tap `V` repeatedly, release `⌘` to paste |
| Paste selected item | Click, `↩`, or `⌘1`–`⌘9` |
| Paste as plain text / file path | `⌥+Click`, `⇧↩`, or `⇧⌘1`–`⇧⌘9` |
| Repeat paste (`1–999×`, adaptive presets) | Double-tap `⌘V` inside popup (again to close), `⌘+` / `⌘-`, or right-click |
| Drag item into any app or input | Click and drag any row (text drops straight into any input box; hold `⌥` for plain text; images/files drag natively) |
| Copy without pasting | `⌘C` (copies selected Live Text on images if highlighted) |
| Pin / unpin | Click pin icon or `⌘P` |
| Delete (with 4.5s undo) | `⌘⌫`, then `⌘Z` to undo |
| Open URL / reveal file in Finder | `⌘O` |
| Preferences | `⌘,` or right-click the menu bar icon |

### Supported Content & Previews

Hovering or moving through the list shows a preview pane on the side:

- **Text & Rich Text**: Plain text, RTF, HTML. Paste original formatting or strip formatting with `⇧↩`.
- **Code & Structured Text**: Syntax highlighting for 20+ languages (Swift, Python, TypeScript, JavaScript, Go, Rust, SQL, JSON, Shell, YAML, Diff, Dockerfile, etc.), interactive **Format / Minify / Raw** toggle with **Paste Formatted** and **collapsible code blocks**, Markdown preview ↔ source, clickable CSV/TSV tables with Markdown/JSON export, JWT payload ↔ header decoding, Base64 text decode, Unix timestamps, `.env`/headers, and logs.
- **Links & Colors**: Domain and clickable query parameter breakdown for URLs; HEX / RGB / HSL swatch, WCAG contrast badge, and copy buttons for colors.
- **Images & Vectors**: PNG, JPEG, HEIC, WebP, animated GIF, SVG, and Base64 images. Image previews support **trackpad pinch / Smart Zoom / scroll-wheel zoom (up to 600%) & drag-to-pan**, **90° rotation**, macOS **Live Text** selection, one-click **Base64 / SVG → real image** conversion (and reverse Image → Base64 Data-URI), JPEG compression, and saving to Desktop.
- **Files, Media & Documents**:
  - Videos (`MP4`, `MOV`, `MKV`, `WebM`, etc.) play inline (muted by default, with play/pause, mute toggle, scrub bar, **pinch/scroll zoom & drag**, **0.5×–2× playback speed**, and **PNG frame capture**).
  - Audio (`MP3`, `M4A`, `WAV`, `FLAC`, etc.) plays inline with a scrub bar.
  - PDFs render with native scrollable `PDFView`, with a built-in **Offline PDF Toolbox** (merge, compress, inline diagonal watermark, HD PNG export).
  - Word, Excel, PowerPoint, and RTF files open with a built-in **Native Office Reader** alongside zoomable macOS Quick Look previews (also supporting Pages, Numbers, Keynote, PSD, USDZ, and fonts).
  - Folders and multi-format archives (`ZIP`, `TAR`, `7z`, etc.) render an interactive tree with single-file and background full extraction.

### Search & Utilities

- **100× Fast Offline Search (SQLite v2 + FTS5 + Bloom Filter)**: Instant local search across thousands of entries, powered by SQLite v2 cold/hot separation, FTS5 trigram indexing, and background Apple Vision OCR for screenshots, QR codes, objects, video keyframes, PDFs, and Office docs.
- **MacBook Notch Clipboard Island (Optional)**: Copy-inhale confirmation on every `⌘C`, hover the MacBook notch (or top-center on external monitors) to bloom a 120Hz OLED card deck, drag items in or out directly, track background jobs on notch wings, and click `🔍` for a smoothly morphing inline search pill. Toggle anytime in Preferences or Menu Bar.
- **Offline Vision Magic Wand**: One-click **Subject Cutout** (transparent PNG or die-cut white-border sticker via `VNGenerateForegroundInstanceMaskRequest`) and **Smart Privacy Redact** (auto-blurs faces, phones, emails, IDs, bank cards, API keys, and OTPs) directly in Quick Peek or right-click menu.
- **Offline Media, Developer & Batch Utilities**: Strip EXIF, compact JPG/MP4, video-to-GIF, SHA-256 verification, bidirectional Markdown ↔ Rich Text, JSON ↔ YAML, Cron next-5-runs, Live Smart Chips (math/units/timezones/currency), macOS 15+ Offline Translation, AirDrop / System Share, and multi-select batch merge / ZIP / PDF.
- **QR Codes**: Open or copy QR codes detected in images/videos, or turn any copied text/URL into a QR code from the preview footer.
- **Right-Click Transforms & Aliases**: Strip tracking parameters from URLs (while preserving regular params and encoding), remove blank lines without losing indentation, format/minify JSON, decode Base64/URLs, switch camelCase/snake_case, or set a custom alias for quick search.
- **Sensitive Content Masking & Screen-Share Stealth**: API keys, tokens, private keys, and SMS verification codes are visually masked by default in the list, preview, and undo bar while pasting the original text normally; optional Screen-Share Stealth keeps HoldV private during presentations.
- **Built-in Updates**: Checks GitHub Releases once every 24 hours (can be turned off in Preferences) and verifies SHA-256 and Apple Developer ID code signature before replacing the app.

---

## Privacy & License

- Clipboard data is stored locally in `~/Library/Application Support/HoldV/` (SQLite WAL + local blob files) and is never uploaded.
- Password managers and `nspasteboard.org` concealed/transient clipboard entries are ignored automatically.
- Details: [SECURITY.md](SECURITY.md) · Changes: [CHANGELOG.md](CHANGELOG.md) · Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Licensed under the [MIT License](LICENSE).
