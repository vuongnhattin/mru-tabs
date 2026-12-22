import AppKit
import ApplicationServices
import MRUTabsCore
import MRUTabsShared
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "permissions")

public enum Permissions {
    public static var isDeveloperBuild: Bool {
        #if MRUTABS_DEV
        return true
        #else
        return false
        #endif
    }

    public static let chromeWebStoreURL = URL(
        string: "https://chromewebstore.google.com/detail/\(NativeMessagingHostInstaller.chromeWebStoreExtensionId)"
    )!

    /// Checks whether MRU Tabs currently has macOS 27.3 per-app control permission
    /// for the specified browser bundle identifier (works whether or not the browser is running).
    public static func hasAccess(toBundleId bundleId: String) -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let targetKey = kAXTrustedCheckOptionTargetBundleIdentifier as String
        let options: [String: Any] = [
            promptKey: false,
            targetKey: bundleId
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// Triggers the macOS 27.3 per-app permission prompt for the specified browser bundle identifier.
    @discardableResult
    public static func requestAccess(forBundleId bundleId: String) -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let targetKey = kAXTrustedCheckOptionTargetBundleIdentifier as String
        let options: [String: Any] = [
            promptKey: true,
            targetKey: bundleId
        ]
        let trusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
        logger.notice("Requested access for \(bundleId, privacy: .public): trusted=\(trusted)")
        return trusted
    }

    /// Checks whether macOS's `universalAccessAuthWarn` consent dialog is currently visible on screen.
    public static func isSystemPermissionPromptVisible() -> Bool {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.accessibility.universalAccessAuthWarn" {
            return true
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { info in
            guard let owner = info[kCGWindowOwnerName as String] as? String else { return false }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            return owner == "universalAccessAuthWarn" && layer >= 0
        }
    }

    /// Opens System Settings → Privacy & Security so users can manage
    /// System & App Protection Override (e.g. switch Ask First → Always).
    public static func openPrivacySecuritySettings() {
        let primary = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }

    /// Opens the companion extension install destination in the specified browser:
    /// Chrome Web Store for release builds, or the browser's Extensions page for developer builds.
    public static func openExtensionInstall(forBundleId bundleId: String) {
        if isDeveloperBuild {
            openExtensionsSettings(forBundleId: bundleId)
        } else {
            openChromeWebStore(forBundleId: bundleId)
        }
    }

    public static func openChromeWebStore(forBundleId bundleId: String?) {
        if let bundleId,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([chromeWebStoreURL], withApplicationAt: appURL, configuration: config)
            return
        }
        NSWorkspace.shared.open(chromeWebStoreURL)
    }

    public static func openExtensionsSettings(forBundleId bundleId: String?) {
        let isBrave = bundleId?.hasPrefix("com.brave.") ?? false
        let urlString = isBrave ? "brave://extensions" : "chrome://extensions"

        if let bundleId,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            // Brave and Chrome do not register brave:// or chrome:// as external URL schemes,
            // so NSWorkspace.open drops the URL and only activates the app. Invoking the browser
            // executable directly forwards the internal URL to the running browser instance.
            if let executableURL = Bundle(url: appURL)?.executableURL {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = [urlString]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    if let runningApp = NSRunningApplication.runningApplications(
                        withBundleIdentifier: bundleId
                    ).first {
                        runningApp.activate()
                    }
                    return
                } catch {
                    logger.warning("Failed to open extensions in \(bundleId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }

            if let url = URL(string: urlString) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
            }
            return
        }

        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    public static func isFrontmostWindowPrivate(pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindowRef: CFTypeRef?
        let winErr = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef)
        guard winErr == .success, let focusedWindow = focusedWindowRef else {
            return false
        }
        var titleRef: CFTypeRef?
        let titleErr = AXUIElementCopyAttributeValue(focusedWindow as! AXUIElement, kAXTitleAttribute as CFString, &titleRef)
        guard titleErr == .success, let title = titleRef as? String else {
            return false
        }
        return title.hasSuffix(" — Private")
            || title.hasSuffix(" - Private")
            || title.hasSuffix(" — Incognito")
            || title.hasSuffix(" - Incognito")
            || title.contains("(Incognito)")
            || title.contains("(Private)")
            || title == "Private"
            || title == "Incognito"
    }
}

public enum BrowserSetupState: Equatable {
    case ready
    case extensionNotConnected
    case allowedNotRunning
    case needsPermission
    case disabled
    case notInstalled
}

public struct SupportedBrowserStatus: Identifiable {
    public let bundleId: String
    public let displayName: String
    public let icon: NSImage?
    public let isInstalled: Bool
    public let isSelected: Bool
    public let runningPid: pid_t?
    public let isPermissionGranted: Bool
    public let isExtensionConnected: Bool

    public var id: String { bundleId }
    public var isRunning: Bool { runningPid != nil }

    public var setupState: BrowserSetupState {
        if !isInstalled {
            return .notInstalled
        }
        if !isSelected {
            return .disabled
        }
        if !isPermissionGranted {
            return .needsPermission
        }
        if isExtensionConnected {
            return .ready
        }
        if isRunning {
            return .extensionNotConnected
        }
        return .allowedNotRunning
    }
}

public enum BrowserCatalog {
    private struct BrowserDefinition {
        let bundleId: String
        let displayName: String
        let alwaysShow: Bool
        let fallbackIconBundleId: String
    }

    private static let definitions: [BrowserDefinition] = [
        .init(bundleId: "com.brave.Browser", displayName: "Brave Browser", alwaysShow: true, fallbackIconBundleId: "com.brave.Browser"),
        .init(bundleId: "com.google.Chrome", displayName: "Google Chrome", alwaysShow: true, fallbackIconBundleId: "com.google.Chrome"),
        .init(bundleId: "com.brave.Browser.beta", displayName: "Brave Browser Beta", alwaysShow: false, fallbackIconBundleId: "com.brave.Browser"),
        .init(bundleId: "com.brave.Browser.nightly", displayName: "Brave Browser Nightly", alwaysShow: false, fallbackIconBundleId: "com.brave.Browser"),
        .init(bundleId: "com.google.Chrome.beta", displayName: "Google Chrome Beta", alwaysShow: false, fallbackIconBundleId: "com.google.Chrome"),
        .init(bundleId: "com.google.Chrome.dev", displayName: "Google Chrome Dev", alwaysShow: false, fallbackIconBundleId: "com.google.Chrome"),
        .init(bundleId: "com.google.Chrome.canary", displayName: "Google Chrome Canary", alwaysShow: false, fallbackIconBundleId: "com.google.Chrome")
    ]

    public static func displayName(forBundleId bundleId: String?) -> String {
        guard let bundleId else { return "your browser" }
        if let match = definitions.first(where: { $0.bundleId == bundleId }) {
            return match.displayName
        }
        if bundleId.hasPrefix("com.brave.") { return "Brave Browser" }
        if bundleId.hasPrefix("com.google.Chrome") { return "Google Chrome" }
        return "your browser"
    }

    public static func installedBundleIds() -> [String] {
        definitions.compactMap { entry in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleId) != nil
                ? entry.bundleId
                : nil
        }
    }

    public static func collectStatuses(
        connectedBundleIds: Set<String>,
        selectedBundleIds: Set<String>
    ) -> [SupportedBrowserStatus] {
        let runningByBundleId = Dictionary(
            NSWorkspace.shared.runningApplications.compactMap { app -> (String, pid_t)? in
                guard let bid = app.bundleIdentifier else { return nil }
                return (bid, app.processIdentifier)
            },
            uniquingKeysWith: { first, _ in first }
        )

        var items: [SupportedBrowserStatus] = []
        for entry in definitions {
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleId)
            let isInstalled = appURL != nil
            if !isInstalled && !entry.alwaysShow {
                continue
            }

            let icon: NSImage?
            if entry.alwaysShow {
                icon = bundledIcon(forBundleId: entry.bundleId)
                    ?? appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            } else {
                icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
                    ?? bundledIcon(forBundleId: entry.fallbackIconBundleId)
            }

            let pid = runningByBundleId[entry.bundleId]
            let isSelected = isInstalled && selectedBundleIds.contains(entry.bundleId)
            let isAllowed = isSelected && Permissions.hasAccess(toBundleId: entry.bundleId)
            let isConnected = isInstalled && connectedBundleIds.contains(entry.bundleId)

            items.append(SupportedBrowserStatus(
                bundleId: entry.bundleId,
                displayName: entry.displayName,
                icon: icon,
                isInstalled: isInstalled,
                isSelected: isSelected,
                runningPid: pid,
                isPermissionGranted: isAllowed,
                isExtensionConnected: isConnected
            ))
        }

        // Show installed browsers first, preserving catalog order within each group.
        return items.sorted { lhs, rhs in
            if lhs.isInstalled != rhs.isInstalled {
                return lhs.isInstalled && !rhs.isInstalled
            }
            return false
        }
    }

    private static func bundledIcon(forBundleId bundleId: String) -> NSImage? {
        guard let url = Bundle.main.url(
            forResource: bundleId,
            withExtension: "png",
            subdirectory: "BrowserIcons"
        ) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}
