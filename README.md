<div align="center">
  <img src="docs/assets/icon.png" width="96" height="96" alt="HoldV Icon" />
  <h1>HoldV</h1>
  <p><strong>Short tap <code>⌘V</code> to paste. Hold <code>⌘V</code> to browse your clipboard history.</strong></p>
  <p>A borderless, misty frosted-glass native macOS clipboard manager built in pure Swift 6 with zero third-party dependencies.</p>

  <p>
    <a href="https://github.com/bug-origin/HoldV/releases/latest"><img src="https://img.shields.io/github/v/release/bug-origin/HoldV?color=10B981&label=Download" alt="Latest Release" /></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white" alt="Swift 6.2+" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-10B981" alt="Zero Dependencies" />
    <img src="https://img.shields.io/badge/License-MIT-3B82F6" alt="MIT License" />
  </p>

  <p><strong>English</strong> · <a href="README_CN.md">简体中文</a></p>
</div>

---

## Why HoldV?

Most clipboard managers force you to memorize a new shortcut, open a heavy window in the middle of your screen, and interrupt your flow. **HoldV** disappears into the shortcut you already press a hundred times a day:

- **One-Key Muscle Memory (`⌘V`)**:
  - **Short tap `⌘V`**: Pastes your latest item instantaneously — zero popup, zero delay, zero disruption.
  - **Hold `⌘V` (~0.22s)**: A tiny, borderless misty frosted-glass list materializes **right at your text caret** (falling back seamlessly to your mouse cursor).
  - **`⌘Tab`-style Rapid Cycling**: Keep holding `⌘` and tap `V` repeatedly to step through recent copies, then release `⌘` to paste immediately.
  - **Zero extra hotkeys to memorize**: Just Hold `⌘V` (or click the menu bar icon) — nothing else to configure.
- **Zero-Friction, Borderless Craft**:
  - Softly feathered `NSVisualEffectView` mist with zero hard edges or visual clutter, GPU-composited enter/exit motion, tactile pointer-down feedback, and full Reduce Motion support.
  - Single-click any item to paste immediately, type directly to fuzzy-search across text, **image OCR/objects/QR codes**, **video keyframe subtitles/scenes**, **PDF/Word/Excel/PPT contents**, apps, and languages, or click the inline pin icon to keep favorites forever.
- **Universal Format Capture & Automatic Live Preview**:
  - Every previewable item auto-previews cleanly beside the list — live muted-loop **inline video playback** (`AVPlayerLayer` with play/pause, unmute & scrub), interactive **Word / Excel / PPT / iWork / 3D / Fonts** (`QLPreviewView`), multi-page scrollable **PDF** (`PDFView`), animated **GIFs**, **20+ language syntax highlighting**, **Markdown**, **CSV/TSV tables**, **JWT & Unix timestamps**, and zero-subprocess **ZIP** tree inspection.
- **120Hz Locked Performance**:
  - Cached `O(1)` search indexes, precomputed `Equatable` row models, progressive virtual paging, and 100% off-main-thread `@concurrent` thumbnail/PDF/folder decoding keep scrolling silky smooth even with thousands of items.
- **Local-First Privacy & Trustworthy Updates**:
  - Your clipboard history stays 100% on your Mac (SQLite WAL + SHA-256 content-addressed blobs, zero telemetry, automatic password-manager & `nspasteboard.org` filtering, plus visual masking for API keys & SMS codes). Optional read-only GitHub Releases update checks verify SHA-256 + Apple Developer ID Team ID before atomic self-update. See [SECURITY.md](SECURITY.md).

---

## Universal Format & Preview Matrix

| Content Type | Capture & Restore | Live Preview |
|---|---|---|
| **Plain & Rich Text** (`RTF` / `RTFD` / `HTML`) | Preserves original formatting; `⇧↩` or `⌥+Click` strips formatting | Rendered rich text or scrollable prose |
| **Code, JSON & Structured Text** | Preserves exact text | **20+ language syntax highlighting**, pretty **JSON**, rendered **Markdown**, **CSV/TSV** tables, **JWT** decoder, **Unix timestamps**, `.env`/headers & severity-colored logs |
| **Colors** (`HEX` / `RGB` / `HSL` / `NSColor`) | Captures text literals & macOS Color Panel swatches | Color swatch + 1-click copy for **HEX / RGB / HSL** |
| **URLs & Links** | Captures text & `public.url` | Domain highlight + query parameter breakdown + `⌘O` to open in browser |
| **Images, GIFs & Vectors** (`PNG` / `JPG` / `HEIC` / `WebP` / `GIF` / `RAW` / `SVG` / `Data-URI`) | EXIF-oriented lossless storage, including chat-app cached photos | Crisp thumbnails + high-res side preview + **animated GIF playback** |
| **PDF Documents** | File reference (`↩`) or POSIX path (`⇧↩`) | Native multi-page scrollable **`PDFView`** + page count |
| **Videos** (`MP4` / `MOV` / `M4V` / `MKV` / `WebM`…) | File reference (`↩`) or path (`⇧↩`) | **Live inline `AVPlayer` playback** (muted loop, play/pause, unmute, scrub bar) |
| **Audio** (`MP3` / `M4A` / `WAV` / `FLAC`…) | File reference (`↩`) or path (`⇧↩`) | Album art / waveform + **inline player with progress scrubber** |
| **Word, Excel, PPT, iWork, Design & 3D** (`DOCX` / `XLSX` / `PPTX` / `Pages` / `Numbers` / `Keynote` / `PSD` / `USDZ` / Fonts) | File reference (`↩`) or path (`⇧↩`) | Interactive multi-page / multi-sheet native **Quick Look (`QLPreviewView`)** |
| **Source Files, Folders & ZIP Archives** | File/folder reference (`↩`) or path (`⇧↩`) | Syntax-highlighted code, live CSV/Markdown, folder listings & **zero-extraction ZIP tree** |

---

## Shortcuts & Gestures

| Action | Shortcut / Gesture |
|---|---|
| Normal paste (latest copy) | Short tap `⌘V` |
| Open history at cursor | **Hold `⌘V` (~0.22s)** · or left-click menu bar icon |
| Quick cycle & paste (`⌘Tab` style) | Hold `⌘` + tap `V` repeatedly, release `⌘` |
| Paste selected item | Single-click · `↩` · `⌘1`–`⌘9` |
| Paste as plain text / file path | `⌥+Click` · `⇧↩` · `⇧⌘1`–`⇧⌘9` |
| Repeat paste ×N (2–50 times) | `⌘+` / `⌘-` · right-click **Repeat Paste** |
| Drag image / file / text directly out | Click and drag any history row |
| Copy without auto-pasting | `⌘C` (copies Live Text selection on images if selected) |
| Pin / Unpin favorite | Click inline pin icon · `⌘P` |
| Delete item (with 4.5s Undo) | `⌘⌫` (then `⌘Z` to undo) |
| Open link / Reveal file in Finder | `⌘O` |
| Open Preferences | `⌘,` · `···` menu · right-click menu bar icon |

---

## Download & Install

### Homebrew (Recommended)
```bash
brew install --cask bug-origin/tap/holdv
```

> **Note for Homebrew 7+**: If prompted to trust third-party taps, run `brew trust bug-origin/tap` first.
> To upgrade later via Homebrew: `brew upgrade --cask holdv` (HoldV also supports 1-click signed in-app updates via GitHub Releases).

### Direct DMG Download
Download the latest Developer ID–signed and Apple-notarized **`HoldV-1.1.2-arm64.dmg`** from [GitHub Releases](https://github.com/bug-origin/HoldV/releases/latest), open the DMG, and drag **HoldV** into **Applications**. Future updates can be installed in one click directly inside HoldV via GitHub Releases.

### Build from Source

#### Requirements
- **Runtime**: macOS 14.0 (Sonoma) or newer (Apple Silicon)
- **Build from source**: Swift 6.2+ / Xcode 26+

```bash
git clone https://github.com/bug-origin/HoldV.git
cd HoldV

# Run Swift Testing unit tests (HoldVCore)
swift test

# Build Release binary and create build/HoldV.app
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# Launch HoldV
open build/HoldV.app

# Optional: build DMG/ZIP release artifacts or install into /Applications
./scripts/build_app.sh --dmg
./scripts/build_app.sh --install
```

### Accessibility Setup (Drag-to-Authorize)

To enable **Hold `⌘V`**, **exact caret positioning**, and **instant auto-paste**, HoldV needs macOS Accessibility permission:

1. Click the prompt inside HoldV (or **Preferences → Privacy & Permissions → Drag to Authorize**).
2. macOS **System Settings → Privacy & Security → Accessibility** opens automatically alongside a tiny floating HoldV drag card right beneath it.
3. Drag the **HoldV** icon straight up into the Accessibility list — HoldV detects the grant immediately and activates with no restart required.

> **Tip for self-built unsigned copies**: Official releases from GitHub Releases are Developer ID–signed and notarized by Apple. If you build locally without a signing identity and share the `.app`, run `xattr -cr /Applications/HoldV.app` once if Gatekeeper blocks it.

---

## Privacy & Security

Your clipboard history never leaves your Mac (`~/Library/Application Support/HoldV/`). Password managers and concealed pasteboard entries are skipped automatically, and sensitive tokens/OTP codes are masked visually by default. Optional read-only update checks query only public GitHub Releases metadata and can be disabled anytime in Preferences. Read [SECURITY.md](SECURITY.md) for full details.

## Contributing & License

Contributions are warmly welcome! Please see [CONTRIBUTING.md](CONTRIBUTING.md) and [CHANGELOG.md](CHANGELOG.md).

Released under the [MIT License](LICENSE).
