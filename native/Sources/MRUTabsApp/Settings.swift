import Foundation
import ServiceManagement
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "settings")

public final class AppSettings {
    public static let overlayDelayOptionsMs = [0, 50, 100, 150, 250]
    public static let defaultTargetBundleIds: [String] = [
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary"
    ]

    public static func browserDisplayName(forBundleId bundleId: String?) -> String? {
        guard let bundleId else { return nil }
        if bundleId.hasPrefix("com.brave.") { return "Brave" }
        if bundleId.hasPrefix("com.google.Chrome") { return "Chrome" }
        return nil
    }

    private enum Keys {
        static let overlayDelayMs = "overlayDelayMs"
        static let targetBundleIds = "targetBundleIds"
        static let selectedBrowserBundleIds = "selectedBrowserBundleIds"
        static let hasCompletedFirstLaunch = "hasCompletedFirstLaunch"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var overlayDelayMs: Int {
        get {
            if defaults.object(forKey: Keys.overlayDelayMs) == nil {
                return 100
            }
            return max(0, defaults.integer(forKey: Keys.overlayDelayMs))
        }
        set {
            defaults.set(max(0, newValue), forKey: Keys.overlayDelayMs)
        }
    }

    public var overlayDelaySeconds: TimeInterval {
        TimeInterval(overlayDelayMs) / 1000.0
    }

    public var targetBundleIds: Set<String> {
        get {
            if let arr = defaults.stringArray(forKey: Keys.targetBundleIds), !arr.isEmpty {
                return Set(arr)
            }
            return Set(Self.defaultTargetBundleIds)
        }
        set {
            defaults.set(Array(newValue), forKey: Keys.targetBundleIds)
        }
    }

    public var hasConfiguredBrowsers: Bool {
        defaults.object(forKey: Keys.selectedBrowserBundleIds) != nil
    }

    public var selectedBrowserBundleIds: Set<String> {
        get {
            guard let arr = defaults.stringArray(forKey: Keys.selectedBrowserBundleIds) else {
                return []
            }
            return Set(arr)
        }
        set {
            defaults.set(Array(newValue).sorted(), forKey: Keys.selectedBrowserBundleIds)
        }
    }

    public func setBrowserSelected(_ bundleId: String, selected: Bool) {
        var current = selectedBrowserBundleIds
        if selected {
            current.insert(bundleId)
        } else {
            current.remove(bundleId)
        }
        selectedBrowserBundleIds = current
    }

    public var hasCompletedFirstLaunch: Bool {
        get {
            defaults.bool(forKey: Keys.hasCompletedFirstLaunch)
        }
        set {
            defaults.set(newValue, forKey: Keys.hasCompletedFirstLaunch)
        }
    }

    public var launchAtLogin: Bool {
        get {
            SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                logger.error("Failed to update Launch at Login (\(newValue)): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
