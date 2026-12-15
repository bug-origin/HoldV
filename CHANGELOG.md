# Changelog

All notable changes to **HoldV** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.3.0] - 2026-12-15

### Added
- **Core Engine & 100× Search Upgrade**:
  - **SQLite v2 Cold/Hot Separation & FTS5 Trigram Search**: Separates large payloads from the hot list index with automatic lossless v1 → v2 migration (preserving a `.v1.bak` safety backup) and SQLite FTS5 trigram search.
  - **100× Search Acceleration**: Adds a 64-bit Bloom filter, incremental prefix cache, Top-K ranking, and `QuickAnalysisCache` for sub-frame filtering across thousands of clipboard records.
  - **Unified Background Task Manager & Activity HUD**: Coordinates heavy offline tasks with deduplication, cancellation, and large-file safety guards, surfaced via Notch Island progress wings and a non-notch `FloatingActivityHUD`.
- **Offline Document, Archive, PDF & Media Utilities**:
  - **Native Office Reader & Zoomable Quick Look**: Built-in pure-Swift reader for DOCX, XLSX, PPTX, and RTF documents alongside zoomable Quick Look previews.
  - **Multi-Format Archive Tree Inspector**: Hierarchical archive preview with single-file extraction, background full extraction, and Zip-Slip traversal protection.
  - **Offline PDF Toolbox**: Local PDF merge, compression, inline diagonal watermark, and HD PNG export.
  - **Media Optimization & Checksums**: Strip EXIF metadata, compact JPG, compact MP4, convert video to GIF, and compute/verify SHA-256 hashes completely offline.
  - **Developer & Batch Workflows**: Bidirectional Markdown ↔ Rich Text, JSON ↔ YAML, Cron next-5-runs preview, multi-select batch merge / ZIP / PDF creation, Screen-Share Stealth mode, macOS AirDrop / System Share picker, Find Pasteboard sync, and unlocked offline Vision Cutout & Smart Privacy Redact.

### Improved
- **120Hz Motion & UI Polish (`DesignSystem` + `LuminousMotionKit`)**:
  - Pure-GPU 120Hz gliding row hover backdrop, direction-aware Quick Peek transitions, fixed `376pt` symmetrical panel height, scroll-to-top on open, `⌘D` frosted-wave countdown delete, and fanned multi-file icons.
- **Runtime Stability & Release Footprint**:
  - Dedicated-thread `CommandVInterceptor`, bounded `AssetCache`, zero-leak floating window lifecycle, Cross-Module Optimization (CMO) + symbol stripping (`strip -x`) in Release builds, and expanded test coverage (76 tests across 16 suites).

### Changed
- **Focused Bilingual Localization (`English` & `简体中文`)**:
  - Consolidated UI localization to English and Simplified Chinese so every new preview, utility, and privacy control stays consistently translated; legacy language preferences gracefully fall back to system language.

## [1.2.0] - 2026-12-07

### Added
- **120Hz MacBook Notch Clipboard Island (Optional, Toggleable in Preferences & Menu Bar)**:
  - **Pure GPU `CADisplayLink` + `CAShapeLayer` Dynamic Island**: Symmetrically blooms straight out of the physical MacBook notch (or top-center floating pill on external monitors) with independent X/Y liquid damped springs, Retina 2× specular glass rim, live Bezier silhouette masking, and 0% idle GPU usage.
  - **Magnetic Copy-Inhale Confirmation**: Every `⌘C` smoothly stretches the notch wings to preview the copied image thumbnail, color orb, or app badge alongside an emerald checkmark before magnetically inhaling it back into the notch.
  - **Hover Deck, Drag-In / Drag-Out & 120Hz Morphing Inline Search**: Hover the notch to reveal recent clips, drag files/images/text directly into the notch to save, or drag cards straight out to paste. Click the `🔍` button to smoothly morph it into an inline live search pill (`FuzzySearchEngine` + IME-safe + `↩` instant paste) that automatically collapses back into the `🔍` icon when blurred empty.
- **Offline Vision Magic Wand (One-Click Cutout Stickers + Smart Screenshot Privacy Redact)**:
  - **Subject Lift & Die-Cut White-Border Sticker (`VNGenerateForegroundInstanceMaskRequest`)**: Lift any foreground subject completely offline on Neural Engine to paste as a transparent PNG (with an optional die-cut white sticker border + soft drop shadow) directly from Quick Peek or right-click menu.
  - **Smart Screenshot Privacy Redact (`VNDetectFaceRectanglesRequest` + Word-Level OCR + Sensitive Span Detector)**: Automatically detects and obscures faces, phone numbers, emails, China IDs (ISO 7064), bank cards (Luhn/UnionPay), API keys/JWT/`.env` secrets, IPv4 addresses, and 1-line/2-line SMS OTPs with adaptive frosted blur or mosaic blocks.
  - **Pearlescent 120Hz Reveal Animations**: Soft Apple Intelligence-inspired luminous rim, subtle floating sparkles, GPU subject contour lift sweep, and staggered privacy lock-on reveals (`↩` pastes the active cutout/redacted PNG; `Esc` restores original).
- **Live Smart Chips & Native macOS 15+ Offline Translation**:
  - **Instant Local Smart Chips**: Automatically evaluates math expressions (`2890 * 0.85`, `15% of 2800`), converts units (`68°F`, `5'11"`, `24px ↔ rem`, `2.5 GB`), converts timezones (`3pm EST`, `明天 3pm EST`), and shows offline reference currency conversions directly in Quick Peek for one-click paste.
  - **On-Device Offline Translation (`Translation.framework`)**: Clean bottom-right translate button in text Quick Peek translates foreign copy completely offline on macOS 15+ (`↩` pastes translation; `Esc` returns to original).

### Improved
- **Clickable Quick Peek Shortcut Pills with Icons**:
  - Every shortcut hint in Quick Peek (`🧭 打开 ⌘O` for links, `📄 路径 ⇧↩` & `📁 访达 ⌘O` for files, `𝐓 纯文本 ⇧↩` for rich text, `▶ 系统播放 ⌘O` for video) is now a hover-reactive clickable button alongside its keyboard shortcut.
- **Ultra-Smooth, Beginner-Friendly Onboarding & Accessibility Helper**:
  - Auto-registers HoldV into macOS Accessibility on first setup so brand-new users immediately see HoldV in System Settings ready to toggle on, paired with Touch ID/password reassurance and a progressive 12-second stale-TCC rescue link.
  - Upgraded the floating Accessibility helper pill with live magnetic tracking around System Settings, smart 4-side non-overlapping docking (never covering bottom-left `+ / −` buttons), directional pointers, and a breathing dashed `Drag me` icon cue.
  - Redesigned the post-authorization guide into a compact 3-card pure-visual animated walkthrough (`Hold ⌘V` interactive press-to-try demo, Notch Island + Drag demo, and interactive Magic Preview demo) with zero walls of text across all 5 languages.

## [1.1.4] - 2026-12-06

### Added
- **5-Language Native Localization (System Default)**:
  - Full UI localization for **English**, **Simplified Chinese (简体中文)**, **Japanese (日本語)**, **Korean (한국어)**, and **Spanish (Español)**, following macOS system language automatically by default with an instant in-app language picker in Preferences (no restart needed).
  - Localized OTP/sensitive-data patterns and Apple Vision display tags across all 5 languages while keeping bilingual search intact.
- **Double `⌘V` Repeat Paste Dock (`1–999×`) & Adaptive Top-3 Presets**:
  - Double-tap `⌘V` inside the popup to open a frosted-glass Repeat Count card docked directly beneath Quick Peek; double-tap `⌘V` again (or press `Esc`) to close it cleanly and return focus to search.
  - Starts with `[5, 10, 100]` presets plus a centered custom count input (up to `999×`), and gradually adapts the 3 quick presets to the counts you enter most often.
- **Visual Drag-to-Input for Text + Native Drag-Out for Media & Files**:
  - Dragging text, code, links, colors, or rich text out of HoldV now shows a click-through floating drag pill beside the cursor, dims HoldV out of the way, and on drop automatically focuses and pastes directly into **any** input box (browsers, Electron/WeChat, IDEs, Terminal, Notes — even unfocused inputs where Cocoa text drag fails). Hold `⌥` while dropping for plain text.
  - Images and files continue using native AppKit `NSDraggingSource` for Finder, Figma, chat attachments, and upload zones.
- **Interactive Quick Peek Upgrades**:
  - **Native Mac Image & Video Zoom/Pan**: Trackpad pinch-to-zoom (`CGEventTap` gesture interception without zooming underlying apps), two-finger Smart Zoom, scroll-wheel zoom (respecting macOS Natural Scrolling), 1:1 drag-to-pan (`openHand`/`closedHand`), 100% haptic detent, lazy high-res upgrade up to 600%, 90° image rotation, video playback speed (`0.5×–2×`), and one-click PNG frame capture.
  - **Interactive Code Formatting & Block Folding**: One-click Format / Minify / Raw toggle and Paste Formatted for JSON, SQL, HTML/XML, CSS, Swift/JS/TS/Go/Rust, Shell/cURL, Python/YAML, plus line numbers and collapsible code blocks.
  - **Base64 & SVG Image Conversion**: Toggle between rendered image and raw Base64/SVG source, convert & paste as a real image or save PNG to Desktop in one click, plus reverse Image → Base64 Data-URI copy.
  - **Richer Semantic Previews**: Markdown Preview ↔ Source, JWT Payload ↔ Header, Base64 text Decoded ↔ Raw, clickable CSV cells + Markdown/JSON export, clickable URL query params & KV values, relative timestamps, and Color WCAG contrast badge.
- **Interactive 3-Page New-User Guide & Shortcut Cheat Sheet**:
  - Upgraded post-authorization onboarding to a visual 3-page guide (*Summon & Paste*, *Shortcuts Cheat Sheet*, *Drag & Smart Preview*) with physical macOS keycaps, keyboard navigation (`←`/`→`/`↩`/`Esc`), and revisit links from Menu Bar, Popup `•••`, and Preferences.

### Improved
- **Smooth Dismiss Animations Across All Floating Windows**:
  - Rebuilt exit transitions for the main history list, Quick Peek, and Repeat Count cards with `window.alphaValue` + single-curve GPU `CALayer.transform` so behind-window vibrancy blur stays intact throughout exit, with reverse-staggered tuck-back on cancel and crisp collapse on paste commit.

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
