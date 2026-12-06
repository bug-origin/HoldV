# Changelog

All notable changes to **HoldV** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.3] - 2026-12-06

### Improved
- **Fluid Two-Window Staggered Spring Entrance**:
  - Holding `⌘V` now reveals the main history list with an origin-anchored GPU `CASpringAnimation` (`t = 0ms`), followed ~70ms later by the side Quick Peek card gliding horizontally out from behind the main panel's frosted edge (`order(.below, relativeTo:)`), with symmetric exit motion and full Reduce Motion support.
  - Fixed a stale `layer.presentation()` bug that could suppress repeat entrance animations and corrected AppKit bottom-left layer pivot centers for symmetric scaling.
  - Kept the Quick Peek panel visible while cycling items with `⌘` + `V` instead of flashing it closed.
- **Higher Overall 120Hz Smoothness**:
  - Replaced per-frame full-window Gaussian mask re-rasterization on resize/open with a cached 9-slice (`capInsets`) feathered mask (`0ms` CPU mask work during search/height animations).
  - Silently pre-warms both floating panels, first-page thumbnails, and top-item previews shortly after launch, moves LaunchServices app-icon resolution off the main thread, caches fresh row models between rapid opens, and reduces initial page batch size to 30 rows.

## [1.1.2] - 2026-12-06

### Added
- **Repeat Paste ×N (`⌘+` / `⌘-` & Context Menu)**:
  - Repeat-paste any item 2–50 times with live `RepeatPasteGuard` protection (aborts immediately if the foreground app or pasteboard changes) and generation-guarded cancellation.
- **Native Drag-Out from History List**:
  - Drag images, files, folders, links, or text directly out of the floating clipboard list into Finder, chats, Mail, or editors via native AppKit `NSDraggingSource`.
- **VisionKit Live Text & Bidirectional QR Codes**:
  - Select and copy text directly on image previews (`Live Text` + `⌘C`), open or copy QR payloads recognized in images/videos (including automatic one-time v2 backfill for previously indexed media), and generate scannable QR codes from links/text in Quick Peek.
- **Smart Transforms, Image Compression, Custom Aliases & Sensitive Masking**:
  - Context-menu transforms (domain-scoped URL tracking cleanup preserving original percent-encoding, indentation-safe blank-line removal, JSON pretty/minify, Base64/URL decode, camelCase/snake_case), JPEG compression paste, collision-safe Desktop image export, custom searchable aliases, and automatic visual masking for API keys, tokens, private keys, and SMS verification codes across list, Quick Peek, and Undo strip.
- **Required Accessibility Setup & 3-Step New-User Onboarding**:
  - Unified Accessibility authorization window + docked drag-to-authorize pill beside System Settings, removing degraded no-permission fallback states, followed by a minimalist 3-step quick-start guide with Launch at Login toggle.
- **Pure-Swift Native GitHub Releases Updater**:
  - Zero-dependency in-app updater checking GitHub Releases every 24h (or manually) with strict HTTPS GitHub host allowlist, CryptoKit SHA-256 verification, Apple `Security.framework` code signature & Developer ID Team ID matching, anti-downgrade check, and atomic same-directory replacement with rollback.

### Fixed
- Hardened OTP masking to cover carrier-prefixed and dual-OTP SMS messages without exposing real codes, while preserving labeled card tail numbers and dates.
- Protected pending-undo image/thumbnail/rich-text blobs from intermediate garbage collection during the 4.5s Undo window.
- Prevented transient file unavailability (e.g. unmounted external drives) or Vision runtime errors from overwriting existing search indexes or prematurely bumping index version.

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
