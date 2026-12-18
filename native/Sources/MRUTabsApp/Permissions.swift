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

    public static func openExtensionsSettings(forBundleId bundleId: String?) {
        let isBrave = bundleId?.hasPrefix("com.brave.") ?? false
        let scheme = isBrave ? "brave" : "chrome"
        guard let url = URL(string: "\(scheme)://extensions") else { return }

        if let bundleId,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
            return
        }
        NSWorkspace.shared.open(url)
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
    private static let knownGrantedKey = "knownGrantedBrowserBundleIds"

    @Published var browsers: [SupportedBrowserStatus] = []
    @Published var knownGrantedBundleIds: Set<String> = []
    @Published var overlayDelayMs: Int
    @Published var isCustomDelay: Bool
    @Published var customDelayText: String
    @Published var focusCustomDelayRequestId: UUID?
    @Published var launchAtLogin: Bool

    let usesPerAppOverride: Bool
    private let settings: AppSettings
    private let onOverlayDelayChanged: (Int) -> Void
    private let onRecheckTap: () -> Void

    var selectedDelayOption: Int {
        isCustomDelay ? Self.customDelayTag : overlayDelayMs
    }

    var enabledBrowsers: [SupportedBrowserStatus] {
        browsers.filter {
            $0.isInstalled && ($0.permissionState == .granted || knownGrantedBundleIds.contains($0.bundleId))
        }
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
        self.knownGrantedBundleIds = Set(UserDefaults.standard.stringArray(forKey: Self.knownGrantedKey) ?? [])
        let initialDelay = settings.overlayDelayMs
        self.overlayDelayMs = initialDelay
        self.isCustomDelay = !AppSettings.overlayDelayOptionsMs.contains(initialDelay)
        self.customDelayText = String(initialDelay)
        self.launchAtLogin = settings.launchAtLogin
        refreshStatus()
    }

    func refreshStatus() {
        let statuses = BrowserCatalog.collectStatuses()
        var updatedKnown = knownGrantedBundleIds
        for status in statuses {
            if status.permissionState == .granted {
                updatedKnown.insert(status.bundleId)
            } else if status.permissionState == .notGranted || !status.isInstalled {
                updatedKnown.remove(status.bundleId)
            }
        }
        if updatedKnown != knownGrantedBundleIds {
            knownGrantedBundleIds = updatedKnown
            UserDefaults.standard.set(Array(updatedKnown).sorted(), forKey: Self.knownGrantedKey)
        }
        browsers = statuses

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
            beginCustomDelayEditing()
        } else {
            isCustomDelay = false
            customDelayText = String(tag)
            updateOverlayDelay(tag)
        }
    }

    func beginCustomDelayEditing() {
        isCustomDelay = true
        customDelayText = String(overlayDelayMs)
        focusCustomDelayRequestId = UUID()
    }

    func stepCustomDelay(by delta: Int) {
        let next = min(max(0, overlayDelayMs + delta), 5000)
        customDelayText = String(next)
        updateOverlayDelay(next)
    }

    func updateCustomDelayText(_ raw: String) {
        let digits = raw.filter(\.isNumber)
        customDelayText = digits
        if let value = Int(digits) {
            updateOverlayDelay(min(max(0, value), 10000))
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
    @State private var showingSupportedBrowsers = false

    private var permissionHint: String? {
        if viewModel.usesPerAppOverride {
            return nil
        }
        return "Enable \(MRUTabsConstants.appDisplayName) in Privacy & Security → Accessibility to intercept Ctrl+Tab in supported browsers."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Enabled Browsers")
                        .font(.headline)
                    Spacer()
                    Button("Add Browser…") {
                        showingSupportedBrowsers = true
                    }
                    .controlSize(.small)
                }

                VStack(spacing: 0) {
                    if viewModel.enabledBrowsers.isEmpty {
                        Text("No browsers enabled yet. Click “Add Browser…” to grant permission.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(Array(viewModel.enabledBrowsers.enumerated()), id: \.element.id) { index, browser in
                            EnabledBrowserRow(browser: browser)
                            if index < viewModel.enabledBrowsers.count - 1 {
                                Divider()
                            }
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
            }
            .sheet(isPresented: $showingSupportedBrowsers) {
                SupportedBrowsersSheet(viewModel: viewModel)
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
                        .frame(width: 112)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    if viewModel.isCustomDelay {
                        Divider()

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Custom Delay")
                                    .font(.callout)
                                Text("0–2000 ms recommended")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            HStack(spacing: 6) {
                                CustomDelayTextField(
                                    text: Binding(
                                        get: { viewModel.customDelayText },
                                        set: { viewModel.updateCustomDelayText($0) }
                                    ),
                                    focusRequestId: viewModel.focusCustomDelayRequestId
                                )
                                .frame(width: 72, height: 22)

                                Text("ms")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)

                                Stepper(
                                    "",
                                    onIncrement: { viewModel.stepCustomDelay(by: 50) },
                                    onDecrement: { viewModel.stepCustomDelay(by: -50) }
                                )
                                .labelsHidden()
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.025))
                    }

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

private struct EnabledBrowserRow: View {
    let browser: SupportedBrowserStatus

    var body: some View {
        HStack(spacing: 10) {
            BrowserIconView(browser: browser)

            VStack(alignment: .leading, spacing: 1) {
                Text(browser.displayName)
                    .font(.body.weight(.medium))
                Text(browser.bundleId)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            switch browser.permissionState {
            case .granted:
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            case .notRunning:
                Label("Not Running", systemImage: "pause.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .notGranted, .notInstalled:
                EmptyView()
            }

            Button("Revoke…") {
                Permissions.openPermissionSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Open System Settings to revoke permission for this browser")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct SupportedBrowsersSheet: View {
    @ObservedObject var viewModel: SettingsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Supported Browsers")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }

            Text("Grant permission for a browser to enable MRU Tabs and show it in Enabled Browsers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(Array(viewModel.browsers.enumerated()), id: \.element.id) { index, browser in
                    SupportedBrowserRow(browser: browser)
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

            if viewModel.usesPerAppOverride {
                Text("A browser must be running to verify per-app permission on macOS 27+.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

private struct SupportedBrowserRow: View {
    let browser: SupportedBrowserStatus

    var body: some View {
        HStack(spacing: 10) {
            BrowserIconView(browser: browser)

            VStack(alignment: .leading, spacing: 1) {
                Text(browser.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(browser.isInstalled ? .primary : .secondary)
                Text(browser.bundleId)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            switch browser.permissionState {
            case .granted:
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            case .notGranted:
                Button("Grant…") {
                    Permissions.openPermissionSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct BrowserIconView: View {
    let browser: SupportedBrowserStatus

    var body: some View {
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

    public func show(focusCustomDelay: Bool = false) {
        if let window {
            viewModel?.refreshStatus()
            if focusCustomDelay {
                viewModel?.beginCustomDelayEditing()
            }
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
        if focusCustomDelay {
            vm.beginCustomDelayEditing()
        }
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

private struct CustomDelayTextField: NSViewRepresentable {
    @Binding var text: String
    let focusRequestId: UUID?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.placeholderString = "ms"
        field.stringValue = text
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if let focusRequestId, context.coordinator.lastHandledFocusId != focusRequestId {
            context.coordinator.lastHandledFocusId = focusRequestId
            DispatchQueue.main.async {
                guard let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
                nsView.selectText(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var lastHandledFocusId: UUID?

        init(text: Binding<String>) {
            _text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let digits = field.stringValue.filter(\.isNumber)
            if field.stringValue != digits {
                field.stringValue = digits
            }
            text = digits
        }
    }
}
