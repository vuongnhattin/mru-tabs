import AppKit
import SwiftUI

@MainActor
public final class BrowserStatusStore: ObservableObject {
    @Published public private(set) var browsers: [SupportedBrowserStatus] = []
    @Published public private(set) var requestedPermissionBundleIds: Set<String> = []
    @Published public private(set) var promptingBundleId: String? = nil
    @Published public private(set) var suppressedPromptBrowserName: String? = nil

    private let getConnectedBundleIds: () -> Set<String>
    private let onPermissionsChanged: () -> Void

    public init(
        getConnectedBundleIds: @escaping () -> Set<String>,
        onPermissionsChanged: @escaping () -> Void
    ) {
        self.getConnectedBundleIds = getConnectedBundleIds
        self.onPermissionsChanged = onPermissionsChanged
        refresh()
    }

    public func refresh() {
        let connected = getConnectedBundleIds()
        browsers = BrowserCatalog.collectStatuses(connectedBundleIds: connected)
        if !hasPendingPromptedBrowser {
            suppressedPromptBrowserName = nil
        }
    }

    public func requestPermission(for bundleId: String) {
        requestedPermissionBundleIds.insert(bundleId)
        promptingBundleId = bundleId
        let trusted = Permissions.requestAccess(forBundleId: bundleId)
        onPermissionsChanged()
        refresh()

        if trusted {
            promptingBundleId = nil
            suppressedPromptBrowserName = nil
            return
        }

        // macOS 27.3's universalAccessAuthWarn silently suppresses prompts when a bundle was
        // previously denied/dismissed (`recentlyDenied`). If no system dialog appears shortly
        // after requesting access, open Privacy & Security directly so the button is never a no-op.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self else { return }
            if self.promptingBundleId == bundleId {
                self.promptingBundleId = nil
            }
            self.onPermissionsChanged()
            self.refresh()
            if !Permissions.hasAccess(toBundleId: bundleId) && !Permissions.isSystemPermissionPromptVisible() {
                self.suppressedPromptBrowserName = BrowserCatalog.displayName(forBundleId: bundleId)
                Permissions.openPrivacySecuritySettings()
            }
        }

        for delay in [1.5, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.onPermissionsChanged()
                self.refresh()
            }
        }
    }

    public func openExtensionInstall(for bundleId: String) {
        Permissions.openExtensionInstall(forBundleId: bundleId)
    }

    public func openPrivacySettings() {
        Permissions.openPrivacySecuritySettings()
    }

    public var installedBrowsers: [SupportedBrowserStatus] {
        browsers.filter(\.isInstalled)
    }

    public var readyBrowsers: [SupportedBrowserStatus] {
        browsers.filter { $0.setupState == .ready }
    }

    public var allowedBrowsers: [SupportedBrowserStatus] {
        browsers.filter { $0.isInstalled && $0.isPermissionGranted }
    }

    public var needsExtensionBrowsers: [SupportedBrowserStatus] {
        browsers.filter { $0.setupState == .extensionNotConnected }
    }

    public var hasAnyReadyBrowser: Bool {
        !readyBrowsers.isEmpty
    }

    public var hasAnyAllowedBrowser: Bool {
        !allowedBrowsers.isEmpty
    }

    public var hasPendingPromptedBrowser: Bool {
        browsers.contains { browser in
            browser.isInstalled
                && !browser.isPermissionGranted
                && requestedPermissionBundleIds.contains(browser.bundleId)
        }
    }

    public var summarySubtitle: String {
        if readyBrowsers.count == 1 {
            return "\(readyBrowsers[0].displayName) ready"
        }
        if readyBrowsers.count > 1 {
            return "\(readyBrowsers.count) browsers ready"
        }
        if let firstNeedsExt = needsExtensionBrowsers.first {
            return "\(firstNeedsExt.displayName) needs extension"
        }
        if allowedBrowsers.count == 1 {
            return "\(allowedBrowsers[0].displayName) allowed · Open browser to use"
        }
        if allowedBrowsers.count > 1 {
            return "\(allowedBrowsers.count) browsers allowed · Open browser to use"
        }
        if !installedBrowsers.isEmpty {
            return "Allow a browser to start using Ctrl+Tab"
        }
        return "Install Brave Browser or Google Chrome to get started"
    }

    public var summaryBadge: (text: String, color: Color) {
        if !readyBrowsers.isEmpty {
            return ("\(readyBrowsers.count) Ready", .green)
        }
        if !needsExtensionBrowsers.isEmpty {
            return ("Extension Needed", .orange)
        }
        if !allowedBrowsers.isEmpty {
            return ("\(allowedBrowsers.count) Allowed", .green)
        }
        return ("Setup Needed", .orange)
    }

    public var iconPreviewBrowsers: [SupportedBrowserStatus] {
        let installed = installedBrowsers
        if !installed.isEmpty {
            return Array(installed.prefix(3))
        }
        return Array(browsers.prefix(2))
    }

    public var readyBrowserNamesList: String {
        let names = readyBrowsers.map(\.displayName)
        switch names.count {
        case 0: return "your browser"
        case 1: return names[0]
        case 2: return "\(names[0]) or \(names[1])"
        default: return "\(names[0]) and \(names.count - 1) other browsers"
        }
    }
}

struct BrowserIconView: View {
    let browser: SupportedBrowserStatus
    var size: CGFloat = 26

    var body: some View {
        Group {
            if let icon = browser.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "globe")
                    .resizable()
                    .padding(size * 0.16)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .opacity(browser.isInstalled ? 1.0 : 0.4)
    }
}

struct BrowserIconStack: View {
    let browsers: [SupportedBrowserStatus]

    var body: some View {
        HStack(spacing: -6) {
            ForEach(browsers) { browser in
                BrowserIconView(browser: browser, size: 22)
                    .padding(2)
                    .background(
                        Circle()
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
            }
        }
        .fixedSize()
    }
}

struct StatusPillView: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(color.opacity(0.12))
        )
        .fixedSize()
    }
}

struct SettingsCardContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}
