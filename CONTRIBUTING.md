# Contributing to HoldV

Thank you for your interest in contributing to **HoldV**! We welcome bug reports, UX refinements, performance improvements, and pull requests.

## Design Philosophy

Before proposing a feature, keep HoldV's core principles in mind:

1. **Zero Learning Cost**: Short tap `⌘V` pastes normally; hold `⌘V` opens history right at the cursor. Every interaction should feel immediately obvious without reading a manual.
2. **120Hz Native Performance**: Never run disk I/O, image decoding, or full-history searches on the main thread during hover or scrolling.
3. **Zero Third-Party Dependencies**: HoldV builds exclusively on Apple's native macOS frameworks (`AppKit`, `SwiftUI`, `SQLite3`, `QuickLookThumbnailing`, `PDFKit`, `AVFoundation`, `ImageIO`, `Carbon`).
4. **Trust & Privacy First**: 100% offline, local-only, and respectful of password managers and macOS Secure Event Input.

## Development Setup

### Requirements
- macOS 14.0+ (runtime)
- Swift 6.2+ / Xcode 26+ (to build with Swift 6 strict concurrency & `@concurrent`)

### Common Commands

```bash
# Run the HoldVCore Swift Testing suite
swift test

# Build Release binary and assemble signed build/HoldV.app
./scripts/build_app.sh

# Launch the locally built app
open build/HoldV.app
```

## Project Architecture

```text
Sources/
├── HoldVCore/                 # Pure, UI-free library (unit tested via Swift Testing)
│   ├── Models.swift           # ClipboardItem, ContentKind, FilePreviewCategory, AppPreferences
│   ├── ContentClassifier.swift# Color (HEX/RGB/HSL), URL, code, and title analysis
│   ├── PrivacyPolicy.swift    # Concealed pasteboard markers & ignored-app filtering
│   ├── BlobStorage.swift      # Content-addressed SHA-256 disk blobs + ImageIO thumbnails
│   ├── SQLiteStore.swift      # Zero-dependency WAL SQLite persistence & undo restore
│   ├── ClipboardRepository.swift
│   └── FuzzySearchEngine.swift# Multi-token + alias + fuzzy subsequence search
└── HoldV/                     # Native macOS AppKit + SwiftUI application
    ├── HoldVApp.swift         # Lifecycle & service wiring
    ├── AppState.swift         # Cached search, O(1) lookup indexes, pagination & auto-peek
    ├── Services/              # CommandVInterceptor, PasteboardMonitor, FilePreviewService, AssetCache, CaretLocator
    └── UI/                    # MistyGlassContainerView, FloatingPanelController, ClipboardPanelView, InspectorPaneView, SettingsView, AccessibilityGuideController
Tests/
└── HoldVCoreTests/            # Swift Testing (@Test / #expect) test suites
```

## Coding Guidelines

- Maintain **zero warnings** under Swift 6 strict concurrency.
- Write new unit tests in **Swift Testing** (`@Test`, `#expect`, `#require`) inside `Tests/HoldVCoreTests/`.
- Keep `HoldVCore` decoupled from `AppKit`/`SwiftUI` so core logic remains fast and headlessly testable.
- Respect `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` for all new motion.

## Submitting a Pull Request

1. Fork the repository and create a focused branch (`feat/...` or `fix/...`).
2. Run `swift test` and `./scripts/build_app.sh` locally to verify zero warnings and passing tests.
3. Keep PR descriptions concise and include a short screen recording or screenshot for visual/interaction changes.
