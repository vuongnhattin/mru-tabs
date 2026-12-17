import AppKit
import ApplicationServices
import CoreGraphics
import MRUTabsShared
import SwiftUI
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "permissions")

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

    /// Checks whether MRU Tabs can access the given running browser process.
    /// On macOS 27+, `AXIsProcessTrusted()` returns `true` globally as soon as
    /// permission is granted for *any* app in Override System & App Protections,
    /// and `CGEvent.tapCreateForPid` can return a non-nil port even for ungranted
    /// apps. So we must probe the target PID directly via `AXUIElement`.
    public static func hasAccessToProcess(pid: pid_t) -> Bool {
        if !usesPerAppProtectionOverride && isAccessibilityTrusted(prompt: false) {
            return true
        }
        let element = AXUIElementCreateApplication(pid)
        var roleValue: CFTypeRef?
        let roleErr = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
        var winValue: CFTypeRef?
        let winErr = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &winValue)
        logger.notice("AX check pid=\(pid): roleErr=\(roleErr.rawValue), winErr=\(winErr.rawValue)")
        return roleErr != .apiDisabled && winErr != .apiDisabled
    }

    public static func openPermissionSettings() {
        let primary = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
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
    static let supportedBrowsers: [(bundleId: String, displayName: String)] = [
        ("com.brave.Browser", "Brave Browser"),
        ("com.google.Chrome", "Google Chrome")
    ]

    static func collectStatuses() -> [SupportedBrowserStatus] {
        let useGlobalAX = !Permissions.usesPerAppProtectionOverride
            && Permissions.isAccessibilityTrusted(prompt: false)
        let runningByBundleId = Dictionary(
            NSWorkspace.shared.runningApplications.compactMap { app -> (String, pid_t)? in
                guard let bid = app.bundleIdentifier else { return nil }
                return (bid, app.processIdentifier)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let items: [SupportedBrowserStatus] = supportedBrowsers.map { entry in
            let bundleId = entry.bundleId
            let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
            let isInstalled = appURL != nil
            let icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            let pid = runningByBundleId[bundleId]

            let state: BrowserPermissionState
            if !isInstalled {
                state = .notInstalled
            } else if useGlobalAX {
                state = .granted
            } else if let pid {
                state = Permissions.hasAccessToProcess(pid: pid) ? .granted : .notGranted
            } else {
                state = .notRunning
            }

            return SupportedBrowserStatus(
                bundleId: bundleId,
                displayName: entry.displayName,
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
    static let customDelayTag = -1

    @Published var browsers: [SupportedBrowserStatus] = []
    @Published var overlayDelayMs: Int
    @Published var isCustomDelay: Bool
    @Published var customDelayText: String
    @Published var launchAtLogin: Bool

    let usesPerAppOverride: Bool
    private let settings: AppSettings
    private let onOverlayDelayChanged: (Int) -> Void
    private let onRecheckTap: () -> Void

    var selectedDelayOption: Int {
        isCustomDelay ? Self.customDelayTag : overlayDelayMs
    }

    init(
        settings: AppSettings,
        usesPerAppOverride: Bool = Permissions.usesPerAppProtectionOverride,
        onOverlayDelayChanged: @escaping (Int) -> Void,
        onRecheckTap: @escaping () -> Void
    ) {
        self.settings = settings
        self.usesPerAppOverride = usesPerAppOverride
        self.onOverlayDelayChanged = onOverlayDelayChanged
        self.onRecheckTap = onRecheckTap
        let initialDelay = settings.overlayDelayMs
        self.overlayDelayMs = initialDelay
        self.isCustomDelay = !AppSettings.overlayDelayOptionsMs.contains(initialDelay)
        self.customDelayText = String(initialDelay)
        self.launchAtLogin = settings.launchAtLogin
        refreshStatus()
    }

    func refreshStatus() {
        browsers = BrowserCatalog.collectStatuses()
        let latestDelay = settings.overlayDelayMs
        if latestDelay != overlayDelayMs {
            overlayDelayMs = latestDelay
            isCustomDelay = !AppSettings.overlayDelayOptionsMs.contains(latestDelay)
            customDelayText = String(latestDelay)
        }
        launchAtLogin = settings.launchAtLogin
    }

    func recheckAndRefresh() {
        onRecheckTap()
        refreshStatus()
    }

    func selectDelayOption(_ tag: Int) {
        if tag == Self.customDelayTag {
            isCustomDelay = true
            customDelayText = String(overlayDelayMs)
        } else {
            isCustomDelay = false
            customDelayText = String(tag)
            updateOverlayDelay(tag)
        }
    }

    func updateCustomDelayText(_ raw: String) {
        let digits = raw.filter(\.isNumber)
        customDelayText = digits
        if let value = Int(digits) {
            updateOverlayDelay(max(0, value))
        }
    }

    func updateOverlayDelay(_ ms: Int) {
        let clamped = max(0, ms)
        settings.overlayDelayMs = clamped
        overlayDelayMs = clamped
        onOverlayDelayChanged(clamped)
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

    private var permissionHint: String? {
        if viewModel.usesPerAppOverride {
            return nil
        }
        return "Enable \(MRUTabsConstants.appDisplayName) in Privacy & Security → Accessibility to intercept Ctrl+Tab in supported browsers."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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

                if let permissionHint {
                    Text(permissionHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Spacer()
                    Button(permissionButtonTitle) {
                        Permissions.openPermissionSettings()
                    }
                    .fixedSize()
                    .keyboardShortcut(.defaultAction)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("General")
                    .font(.headline)

                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Overlay Delay")
                            .font(.body)
                            .fixedSize()
                        Spacer()
                        if viewModel.isCustomDelay {
                            HStack(spacing: 4) {
                                TextField(
                                    "ms",
                                    text: Binding(
                                        get: { viewModel.customDelayText },
                                        set: { viewModel.updateCustomDelayText($0) }
                                    )
                                )
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 68)
                                Text("ms")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Picker(
                            "Overlay Delay",
                            selection: Binding(
                                get: { viewModel.selectedDelayOption },
                                set: { viewModel.selectDelayOption($0) }
                            )
                        ) {
                            ForEach(AppSettings.overlayDelayOptionsMs, id: \.self) { ms in
                                Text("\(ms) ms").tag(ms)
                            }
                            Text("Custom").tag(SettingsViewModel.customDelayTag)
                        }
                        .labelsHidden()
                        .frame(width: 100)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    Divider()

                    HStack {
                        Text("Launch at Login")
                            .font(.body)
                            .fixedSize()
                        Spacer()
                        Toggle(
                            "Launch at Login",
                            isOn: Binding(
                                get: { viewModel.launchAtLogin },
                                set: { viewModel.updateLaunchAtLogin($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }
        }
        .padding(20)
        .frame(width: 460)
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
            Label("Permission Granted", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .notGranted:
            Label("Permission Required", systemImage: "exclamationmark.triangle.fill")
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
    private let onOverlayDelayChanged: (Int) -> Void
    private let onRecheckTap: () -> Void

    public init(
        settings: AppSettings,
        onOverlayDelayChanged: @escaping (Int) -> Void,
        onRecheckTap: @escaping () -> Void
    ) {
        self.settings = settings
        self.onOverlayDelayChanged = onOverlayDelayChanged
        self.onRecheckTap = onRecheckTap
        super.init()
    }

    public func show() {
        if let window {
            viewModel?.refreshStatus()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            startRefreshTimer()
            return
        }

        let vm = SettingsViewModel(
            settings: settings,
            onOverlayDelayChanged: onOverlayDelayChanged,
            onRecheckTap: onRecheckTap
        )
        self.viewModel = vm

        let hosting = NSHostingController(rootView: SettingsView(viewModel: vm))
        let win = NSWindow(contentViewController: hosting)
        win.title = "\(MRUTabsConstants.appDisplayName) Settings"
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
        viewModel?.refreshStatus()
    }

    public func windowWillClose(_ notification: Notification) {
        stopRefreshTimer()
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.viewModel?.refreshStatus()
        }
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
