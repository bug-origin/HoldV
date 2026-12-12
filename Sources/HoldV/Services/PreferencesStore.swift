import AppKit
import HoldVCore
import Foundation
import os
import ServiceManagement

final class PreferencesStore {
    private let defaults: UserDefaults
    private let storageKey = "com.holdv.preferences.v1"
    private let onboardingKey = "com.holdv.hasCompletedOnboarding.v1"
    private let lastUpdateCheckKey = "com.holdv.lastUpdateCheckAt.v1"
    private let skippedUpdateVersionKey = "com.holdv.skippedUpdateVersion.v1"
    private let repeatRecommenderKey = "com.holdv.repeatRecommender.v1"
    private let logger = Logger(subsystem: "com.holdv.app", category: "Preferences")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: onboardingKey) }
        set { defaults.set(newValue, forKey: onboardingKey) }
    }

    var lastUpdateCheckAt: Date? {
        get { defaults.object(forKey: lastUpdateCheckKey) as? Date }
        set { defaults.set(newValue, forKey: lastUpdateCheckKey) }
    }

    var skippedUpdateVersion: String? {
        get { defaults.string(forKey: skippedUpdateVersionKey) }
        set { defaults.set(newValue, forKey: skippedUpdateVersionKey) }
    }

    func load() -> AppPreferences {
        guard let data = defaults.data(forKey: storageKey) else {
            return AppPreferences()
        }
        do {
            return try JSONDecoder().decode(AppPreferences.self, from: data)
        } catch {
            logger.error("Failed to decode preferences, using defaults: \(error.localizedDescription, privacy: .public)")
            return AppPreferences()
        }
    }

    func save(_ preferences: AppPreferences) {
        do {
            let data = try JSONEncoder().encode(preferences)
            defaults.set(data, forKey: storageKey)
        } catch {
            logger.error("Failed to persist preferences: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Synchronizes HoldV's per-app `AppleLanguages` default with HoldV's chosen language so native
    /// macOS frameworks (such as VisionKit Live Text Translate) match HoldV's UI language rather than
    /// falling back to a mismatched OS primary language (e.g. `en-JP` while HoldV UI is `zh-Hans`).
    func syncAppAppleLanguages(for language: AppLanguage) {
        switch language {
        case .zhHans:
            defaults.set(["zh-Hans", "en"], forKey: "AppleLanguages")
        case .en:
            defaults.set(["en", "zh-Hans"], forKey: "AppleLanguages")
        case .system:
            defaults.removeObject(forKey: "AppleLanguages")
        }
    }

    func loadRepeatRecommender() -> RepeatCountRecommender {
        guard let data = defaults.data(forKey: repeatRecommenderKey) else {
            return RepeatCountRecommender()
        }
        do {
            return try JSONDecoder().decode(RepeatCountRecommender.self, from: data)
        } catch {
            logger.error("Failed to decode repeat recommender, using defaults: \(error.localizedDescription, privacy: .public)")
            return RepeatCountRecommender()
        }
    }

    func saveRepeatRecommender(_ recommender: RepeatCountRecommender) {
        do {
            let data = try JSONEncoder().encode(recommender)
            defaults.set(data, forKey: repeatRecommenderKey)
        } catch {
            logger.error("Failed to persist repeat recommender: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Launch at Login

    var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            logger.error("Launch at login update failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

enum AccessibilityService {
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestPromptIfNeeded() -> Bool {
        // Use string literal directly to avoid Swift 6 global var concurrency warning on kAXTrustedCheckOptionPrompt
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

enum Haptics {
    static func tap(enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    static func commit(enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}
