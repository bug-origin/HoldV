# Changelog

All notable changes to **HoldV** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.1] - 2026-12-04

### Added
- **Offline Image, Video & Document Content Search (100% Native Apple Vision)**:
  - **Image OCR, Scene/Object Tags & Barcodes**: Background serial Neural Engine indexing (`VNRecognizeTextRequest` for zh-Hans/zh-Hant/en-US/ja-JP, `VNClassifyImageRequest` mapped via a 220+ bilingual Chinese/English synonym dictionary, and `VNDetectBarcodesRequest` for QR/barcodes).
  - **Video Keyframe Search**: Samples 3–6 evenly spaced keyframes per copied video (`AVAssetImageGenerator`) to index on-screen subtitles, slides, code, and scene/object labels with automatic deduplication.
  - **Document Body Search**: Extracts searchable text from PDFs (`PDFKit`), Word/Excel/PowerPoint files (`.docx`/`.xlsx`/`.pptx` via zero-subprocess pure-Swift ZIP + `Compression`), RTF, and UTF-8 source/text files.
  - **Instant Match Context & One-Click OCR Copy**: Search results highlight matched OCR/subtitle/document snippets or scene tags right in the row subtitle; Quick Peek and row context menus offer 1-click **Copy Recognized Text**.
  - **Lossless SQLite Migration & Isolated Utility Queue**: Seamless automatic schema upgrade (`ocr_text`, `visual_tags`, `content_indexed_at`), Preferences toggle + live indexing status & manual re-index button, keeping 1,000-item search at ~25ms and scrolling locked at 120Hz.

## [1.1.0] - 2026-12-04

### Added
- **20+ Language Code Recognition & Native Syntax Highlighting**:
  - Automatic detection and single-pass `O(n)` off-main-thread syntax highlighting for JSON, Swift, Python, TypeScript, JavaScript, Go, Rust, C/C++, Java/Kotlin, SQL, Shell/cURL, HTML, CSS, XML, YAML, TOML, Diff, Dockerfile, and GraphQL — for both copied code snippets and copied source files.
- **Smart Semantic Text Recognition & Structured Cards**:
  - Automatic preview cards for pretty-printed **JSON** (with field/element counts), rendered **Markdown**, scrollable **CSV/TSV spreadsheet tables**, decoded **JWT tokens** (with expiry status), **Unix timestamps** (10/13-digit local + ISO-8601 conversion), **`.env` / HTTP headers**, severity-colored **logs & stack traces**, **URL query parameter breakdowns**, and **Email / UUID / IP / Phone** tokens.
  - Semantic search aliases: search `word`, `excel`, `ppt`, `python`, `sql`, `json`, `jwt`, `csv`, `视频`, `音频`, `时间戳`, etc. directly from the search box with zero regression on 1,000-item search speed (~24ms).
- **Live Inline Video Playback & Interactive Office/PDF/Archive Previews**:
  - **Inline Video Player**: Single-instance `AVPlayerLayer` plays copied videos muted on loop directly inside Quick Peek with Play/Pause, Unmute/Mute, interactive scrub bar, elapsed/total duration, and instant decoder teardown on switch/close.
  - **Interactive Word / Excel / PPT / iWork / Design / 3D / Fonts**: Out-of-process macOS `QLPreviewView` renders multi-page Word docs, multi-sheet Excel workbooks, PowerPoint decks, Keynote/Pages/Numbers, PSD/AI, USDZ 3D models, and fonts natively — debounced (110ms settle) over instant cached thumbnails to preserve 120Hz scrolling.
  - **Live Multi-Page PDF**: Native `PDFView` continuous scrolling inside Quick Peek.
  - **Animated GIF / WebP Playback**, **Audio Scrubbing**, and **Zero-Subprocess ZIP Archive Tree Inspection** (pure-Swift Central Directory reader).
- **Rock-Steady Universal Auto-Preview**:
  - Every previewable item auto-previews cleanly in a roomier `392×316` Quick Peek card without panel flickering while hovering across heterogeneous items.

### Changed
- **Minimalist Single-Shortcut Interaction**: Removed `⌥V` backup global hotkey and custom hotkey recorder UI; HoldV now focuses exclusively on **Hold `⌘V`** + menu bar click.

## [1.0.0] - 2026-12-04

### Added
- **Seamless `⌘V` Integration (`CGEventTap`)**:
  - Short tap `⌘V` replays native paste instantaneously (including fast overlapping key lifts and chords).
  - Hold `⌘V` (~0.22s, configurable) opens the history popover directly at your text caret or mouse cursor.
  - Keep holding `⌘` and tap `V` repeatedly to cycle through items (`⌘Tab`-style), pasting on `⌘` release.
  - Backup global hotkey (`⌥V`, customizable via live recorder) and left-click menu bar popover trigger.
- **Borderless Misty Frosted-Glass UI**:
  - Softly feathered `NSVisualEffectView` glass surfaces with zero hard boundaries, origin-aware GPU CoreAnimation transitions, tactile pointer-down press feedback, and full Reduced Motion support.
  - Modern split-sidebar Preferences window with interactive drag-to-authorize Accessibility floating helper docked beneath System Settings.
- **Universal Capture & Rich Side Quick Peek**:
  - Captures plain text, rich text (RTF/RTFD/HTML), code/JSON, URLs, colors (HEX/RGB/HSL + native `NSColor`), images (PNG/TIFF/JPEG/GIF/WebP/HEIC/vector PDF + WeChat/chat-app temp image promotion), and local files/folders.
  - Automatic side preview powered by `QuickLookThumbnailing`, `PDFKit`, `AVFoundation` (with inline audio audition), `ImageIO`, safe UTF-8 code/text file reading, folder contents inspection, pretty-printed JSON, inline SVG, and Base64 Data-URI images.
- **120Hz High-Performance Engine**:
  - Cached search results with `O(1)` ID lookups, precomputed `RowViewModel` + `.equatable()` row diffing, off-main-thread `@concurrent` thumbnail/PDF/folder decoding, and progressive virtual paging.
- **Local-First Persistence & Privacy**:
  - Zero third-party dependencies, 100% offline SQLite (WAL) storage with SHA-256 content-addressed blobs, deduplication, pin protection, and 4.5s `⌘Z` delete undo.
  - Automatic filtering of `nspasteboard.org` concealed/transient markers and default password managers.
