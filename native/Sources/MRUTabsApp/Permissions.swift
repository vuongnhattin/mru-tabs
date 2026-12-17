import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

public enum Permissions {
    /// macOS 27+ restricts global Accessibility to assistive apps and uses
    /// Privacy & Security → Override System & App Protections for per-app control.
    public static var usesPerAppProtectionOverride: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        )
    }

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Probes whether we can attach a default CGEventTap to the given running process PID.
    public static func canTapProcess(pid: pid_t) -> Bool {
        let eventMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let callback: CGEventTapCallBack = { _, _, event, _ in
            Unmanaged.passUnretained(event)
        }

        guard let port = CGEvent.tapCreateForPid(
            pid: pid,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: nil
        ) else {
            return false
        }
        CFMachPortInvalidate(port)
        return true
    }

    public static func openPermissionSettings() {
        let primary = usesPerAppProtectionOverride
            ? "x-apple.systempreferences:com.apple.preference.security?Privacy_AccessibilityApps"
            : "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }
}

public enum BrowserPermissionState: Equatable {
    case granted
    case notGranted
    case notRunning
    case notInstalled
}

public struct SupportedBrowserStatus: Identifiable {
    public let bundleId: String
    public let displayName: String
    public let icon: NSImage?
    public let isInstalled: Bool
    public let runningPid: pid_t?
    public let permissionState: BrowserPermissionState

    public var id: String { bundleId }
}

private enum BrowserCatalog {
    static let displayNames: [String: String] = [
        "com.brave.Browser": "Brave Browser",
        "com.brave.Browser.beta": "Brave Browser Beta",
        "com.brave.Browser.nightly": "Brave Browser Nightly",
        "com.google.Chrome": "Google Chrome",
        "com.google.Chrome.beta": "Google Chrome Beta",
        "com.google.Chrome.dev": "Google Chrome Dev",
        "com.google.Chrome.canary": "Google Chrome Canary"
    ]

    static func collectStatuses(
        activeTapPid: pid_t?,
        isEventTapRunning: Bool
    ) -> [SupportedBrowserStatus] {
        let axTrusted = Permissions.isAccessibilityTrusted(prompt: false)
        let runningByBundleId = Dictionary(
            NSWorkspace.shared.runningApplications.compactMap { app -> (String, pid_t)? in
                guard let bid = app.bundleIdentifier else { return nil }
                return (bid, app.processIdentifier)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let items: [SupportedBrowserStatus] = AppSettings.defaultTargetBundleIds.map { bundleId in
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
            let isInstalled = appURL != nil
            let icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            let displayName = displayNames[bundleId]
                ?? appURL.map { FileManager.default.displayName(atPath: $0.path) }
                ?? bundleId
            let pid = runningByBundleId[bundleId]

            let state: BrowserPermissionState
            if !isInstalled {
                state = .notInstalled
            } else if axTrusted {
                state = .granted
            } else if let pid {
                if isEventTapRunning && activeTapPid == pid {
                    state = .granted
                } else {
                    state = Permissions.canTapProcess(pid: pid) ? .granted : .notGranted
                }
            } else {
                state = .notRunning
            }

            return SupportedBrowserStatus(
                bundleId: bundleId,
                displayName: displayName,
                icon: icon,
                isInstalled: isInstalled,
                runningPid: pid,
                permissionState: state
            )
        }

        // Show installed browsers first, preserving catalog order within each group.
        return items.sorted { lhs, rhs in
            if lhs.isInstalled != rhs.isInstalled {
                return lhs.isInstalled && !rhs.isInstalled
            }
            return false
        }
    }
}

private final class SettingsViewModel: ObservableObject {
    @Published var browsers: [SupportedBrowserStatus] = []
    @Published var overlayDelayMs: Int
    @Published var launchAtLogin: Bool

    let usesPerAppOverride: Bool
    private let settings: AppSettings
    private let activeTapInfo: () -> (pid: pid_t?, isRunning: Bool)
    private let onOverlayDelayChanged: (Int) -> Void
    private let onRecheckTap: () -> Void

    init(
        settings: AppSettings,
        usesPerAppOverride: Bool = Permissions.usesPerAppProtectionOverride,
        activeTapInfo: @escaping () -> (pid: pid_t?, isRunning: Bool),
        onOverlayDelayChanged: @escaping (Int) -> Void,
        onRecheckTap: @escaping () -> Void
    ) {
        self.settings = settings
        self.usesPerAppOverride = usesPerAppOverride
        self.activeTapInfo = activeTapInfo
        self.onOverlayDelayChanged = onOverlayDelayChanged
        self.onRecheckTap = onRecheckTap
        self.overlayDelayMs = settings.overlayDelayMs
        self.launchAtLogin = settings.launchAtLogin
        refresh()
    }

    func refresh() {
        onRecheckTap()
        let tap = activeTapInfo()
        browsers = BrowserCatalog.collectStatuses(
            activeTapPid: tap.pid,
            isEventTapRunning: tap.isRunning
        )
        overlayDelayMs = settings.overlayDelayMs
        launchAtLogin = settings.launchAtLogin
    }

    func updateOverlayDelay(_ ms: Int) {
        settings.overlayDelayMs = ms
        overlayDelayMs = ms
        onOverlayDelayChanged(ms)
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        settings.launchAtLogin = enabled
        launchAtLogin = settings.launchAtLogin
    }
}

private struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    private var permissionButtonTitle: String {
        viewModel.usesPerAppOverride
            ? "Open Privacy & Security Settings"
            : "Open Accessibility Settings"
    }

    private var permissionHint: String {
        if viewModel.usesPerAppOverride {
            return "On macOS 27+, go to Privacy & Security → Override System & App Protections, add MRU Tabs, and allow it to control each running browser."
        }
        return "Enable MRU Tabs in Privacy & Security → Accessibility to intercept Ctrl+Tab in supported browsers."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MRU Tabs")
                        .font(.title3.weight(.semibold))
                    Text("Supported browsers and per-app control permissions")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") {
                    viewModel.refresh()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Supported Browsers")
                    .font(.headline)

                VStack(spacing: 0) {
                    ForEach(Array(viewModel.browsers.enumerated()), id: \.element.id) { index, browser in
                        BrowserStatusRow(browser: browser)
                        if index < viewModel.browsers.count - 1 {
                            Divider()
                        }
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )

                Text(permissionHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Text("Overlay Delay:")
                        .font(.callout)
                    Picker(
                        "Overlay Delay",
                        selection: Binding(
                            get: { viewModel.overlayDelayMs },
                            set: { viewModel.updateOverlayDelay($0) }
                        )
                    ) {
                        ForEach(AppSettings.overlayDelayOptionsMs, id: \.self) { ms in
                            Text("\(ms) ms").tag(ms)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 95)
                }

                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { viewModel.launchAtLogin },
                        set: { viewModel.updateLaunchAtLogin($0) }
                    )
                )
                .toggleStyle(.checkbox)

                Spacer()

                Button(permissionButtonTitle) {
                    Permissions.openPermissionSettings()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

private struct BrowserStatusRow: View {
    let browser: SupportedBrowserStatus

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon = browser.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "globe")
                        .resizable()
                        .padding(4)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 24, height: 24)
            .opacity(browser.isInstalled ? 1.0 : 0.45)

            VStack(alignment: .leading, spacing: 1) {
                Text(browser.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(browser.isInstalled ? .primary : .secondary)
                Text(browser.bundleId)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            statusBadge
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch browser.permissionState {
        case .granted:
            Label("Granted", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .notGranted:
            Label("Not Granted", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
        case .notRunning:
            Label("Not Running", systemImage: "pause.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .notInstalled:
            Text("Not Installed")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var viewModel: SettingsViewModel?
    private var refreshTimer: Timer?

    private let settings: AppSettings
    private let activeTapInfo: () -> (pid: pid_t?, isRunning: Bool)
    private let onOverlayDelayChanged: (Int) -> Void
    private let onRecheckTap: () -> Void

    public init(
        settings: AppSettings,
        activeTapInfo: @escaping () -> (pid: pid_t?, isRunning: Bool),
        onOverlayDelayChanged: @escaping (Int) -> Void,
        onRecheckTap: @escaping () -> Void
    ) {
        self.settings = settings
        self.activeTapInfo = activeTapInfo
        self.onOverlayDelayChanged = onOverlayDelayChanged
        self.onRecheckTap = onRecheckTap
        super.init()
    }

    public func show() {
        if let window {
            viewModel?.refresh()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            startRefreshTimer()
            return
        }

        let vm = SettingsViewModel(
            settings: settings,
            activeTapInfo: activeTapInfo,
            onOverlayDelayChanged: onOverlayDelayChanged,
            onRecheckTap: onRecheckTap
        )
        self.viewModel = vm

        let hosting = NSHostingController(rootView: SettingsView(viewModel: vm))
        let win = NSWindow(contentViewController: hosting)
        win.title = "MRU Tabs Settings"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
        startRefreshTimer()
    }

    public func refreshIfVisible() {
        guard window?.isVisible == true else { return }
        viewModel?.refresh()
    }

    public func windowWillClose(_ notification: Notification) {
        stopRefreshTimer()
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.viewModel?.refresh()
        }
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
