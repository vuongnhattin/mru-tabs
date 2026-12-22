import AppKit
import MRUTabsShared
import SwiftUI

public enum SetupStep: Int {
    case permissions = 1
    case extensionInstall = 2
}

@MainActor
private final class SetupViewModel: ObservableObject {
    @Published var step: SetupStep
    @Published var launchAtLogin: Bool

    let store: BrowserStatusStore
    private let settings: AppSettings
    private let onComplete: () -> Void

    init(
        initialStep: SetupStep = .permissions,
        store: BrowserStatusStore,
        settings: AppSettings,
        onComplete: @escaping () -> Void
    ) {
        self.step = initialStep
        self.store = store
        self.settings = settings
        self.launchAtLogin = settings.launchAtLogin
        self.onComplete = onComplete
    }

    func refresh() {
        store.refresh()
        launchAtLogin = settings.launchAtLogin
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        settings.launchAtLogin = enabled
        launchAtLogin = settings.launchAtLogin
    }

    func finishSetup() {
        settings.hasCompletedFirstLaunch = true
        onComplete()
    }
}

private struct SetupView: View {
    @ObservedObject var viewModel: SetupViewModel
    @ObservedObject var store: BrowserStatusStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            stepHeader
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 16)

            Divider()

            Group {
                switch viewModel.step {
                case .permissions:
                    permissionsStepContent
                case .extensionInstall:
                    extensionStepContent
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            Divider()

            footerBar
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 500)
    }

    private var stepHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Step \(viewModel.step.rawValue) of 2")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Spacer()

                HStack(spacing: 6) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 28, height: 4)
                    Capsule()
                        .fill(viewModel.step == .extensionInstall ? Color.accentColor : Color.primary.opacity(0.14))
                        .frame(width: 28, height: 4)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                stepIcon
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.step == .permissions ? "Allow Browser Control" : "Install Browser Extension")
                        .font(.title3.weight(.semibold))
                        .fixedSize()

                    Text(stepSubtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var stepIcon: some View {
        if viewModel.step == .permissions {
            if let appIcon = NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "hand.raised.app.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.accentColor)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    private var stepSubtitle: String {
        switch viewModel.step {
        case .permissions:
            return "Allow \(MRUTabsConstants.appDisplayName) to intercept Ctrl+Tab in your browser. Choose \"At Any Time\" when macOS asks."
        case .extensionInstall:
            if Permissions.isDeveloperBuild {
                return "Load the unpacked developer extension in your browser so \(MRUTabsConstants.appDisplayName) can read and switch tabs locally."
            }
            return "The companion extension tracks your tab order locally so Ctrl+Tab switches in most-recently-used order."
        }
    }

    private var permissionsStepContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCardContainer {
                ForEach(Array(store.browsers.enumerated()), id: \.element.id) { index, browser in
                    SetupPermissionRow(
                        browser: browser,
                        isRequesting: store.promptingBundleId == browser.bundleId,
                        onAllow: {
                            store.requestPermission(for: browser.bundleId)
                        }
                    )
                    if index < store.browsers.count - 1 {
                        Divider()
                    }
                }
            }

            if store.suppressedPromptBrowserName != nil || store.hasPendingPromptedBrowser {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text(permissionGuidanceText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Button("Open Privacy & Security…") {
                        store.openPrivacySettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(10)
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                HStack(spacing: 8) {
                    Text("You can also manage this anytime in System Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Privacy & Security…") {
                        store.openPrivacySettings()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .fixedSize()
                }
            }
        }
    }

    private var permissionGuidanceText: String {
        if let browserName = store.suppressedPromptBrowserName {
            return "macOS opened Privacy & Security instead of re-prompting. Open System & App Protection Override, select \(MRUTabsConstants.appDisplayName), and allow \(browserName) (\"At Any Time\")."
        }
        return "Didn't see a prompt or chose Ask First? Open Privacy & Security → System & App Protection Override and allow your browser (\"At Any Time\")."
    }

    private var extensionStepBrowsers: [SupportedBrowserStatus] {
        // Show allowed browsers first, then other installed browsers, then uninstalled core browsers.
        store.browsers.sorted { lhs, rhs in
            if lhs.isInstalled != rhs.isInstalled {
                return lhs.isInstalled && !rhs.isInstalled
            }
            if lhs.isPermissionGranted != rhs.isPermissionGranted {
                return lhs.isPermissionGranted && !rhs.isPermissionGranted
            }
            return false
        }
    }

    private var extensionStepContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCardContainer {
                ForEach(Array(extensionStepBrowsers.enumerated()), id: \.element.id) { index, browser in
                    SetupExtensionRow(
                        browser: browser,
                        onInstall: {
                            store.openExtensionInstall(for: browser.bundleId)
                        }
                    )
                    if index < extensionStepBrowsers.count - 1 {
                        Divider()
                    }
                }
            }

            if store.hasAnyReadyBrowser {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("All set! Press Ctrl+Tab in \(store.readyBrowserNamesList) to try it.")
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.green.opacity(0.25), lineWidth: 1)
                )
            } else if Permissions.isDeveloperBuild {
                Text("In your browser's Extensions page, enable Developer mode and click \"Load unpacked\" to select the extension/ folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Works in both Brave Browser and Google Chrome. Once installed, this page updates automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            switch viewModel.step {
            case .permissions:
                Button("Skip") {
                    viewModel.finishSetup()
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Spacer()

                if store.hasAnyAllowedBrowser {
                    Button("Continue") {
                        viewModel.step = .extensionInstall
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .fixedSize()
                } else {
                    Button("Continue") {
                        viewModel.step = .extensionInstall
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                }

            case .extensionInstall:
                Button("Back") {
                    viewModel.step = .permissions
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Spacer()

                Toggle(
                    "Launch at Login",
                    isOn: Binding(
                        get: { viewModel.launchAtLogin },
                        set: { viewModel.updateLaunchAtLogin($0) }
                    )
                )
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .fixedSize()

                Button("Done") {
                    viewModel.finishSetup()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .fixedSize()
            }
        }
    }
}

private struct SetupPermissionRow: View {
    let browser: SupportedBrowserStatus
    let isRequesting: Bool
    let onAllow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            BrowserIconView(browser: browser, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(browser.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(browser.isInstalled ? .primary : .secondary)
                    .fixedSize()

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(browser.isInstalled ? .secondary : .tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            if !browser.isInstalled {
                Text("Not Installed")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            } else if browser.isPermissionGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .fixedSize()
            } else {
                Button(isRequesting ? "Opening…" : "Allow") {
                    onAllow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isRequesting)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        if !browser.isInstalled {
            return "Not installed on this Mac"
        }
        if browser.isPermissionGranted {
            return "Permission allowed"
        }
        return "macOS permission required"
    }
}

private struct SetupExtensionRow: View {
    let browser: SupportedBrowserStatus
    let onInstall: () -> Void

    private var installButtonTitle: String {
        Permissions.isDeveloperBuild ? "Open Extensions" : "Install Extension"
    }

    var body: some View {
        HStack(spacing: 12) {
            BrowserIconView(browser: browser, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(browser.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(browser.isInstalled ? .primary : .secondary)
                    .fixedSize()

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(browser.isInstalled ? .secondary : .tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            if !browser.isInstalled {
                Text("Not Installed")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            } else if browser.isExtensionConnected {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .fixedSize()
            } else if browser.isPermissionGranted {
                Button(installButtonTitle) {
                    onInstall()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
            } else {
                Button(installButtonTitle) {
                    onInstall()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        if !browser.isInstalled {
            return "Not installed on this Mac"
        }
        if browser.isExtensionConnected {
            return browser.isPermissionGranted
                ? "Extension connected · Ready to use"
                : "Extension connected · Allow browser control in Step 1"
        }
        if !browser.isPermissionGranted {
            return "Allow browser control in Step 1 first"
        }
        return Permissions.isDeveloperBuild
            ? "Load unpacked extension in this browser"
            : "Install from Chrome Web Store"
    }
}

@MainActor
public final class SetupWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var viewModel: SetupViewModel?
    private var refreshTimer: Timer?
    private var becomeActiveObserver: NSObjectProtocol?

    private let store: BrowserStatusStore
    private let settings: AppSettings
    private let onDidClose: () -> Void

    public var isVisible: Bool {
        window?.isVisible == true
    }

    public init(
        store: BrowserStatusStore,
        settings: AppSettings,
        onDidClose: @escaping () -> Void = {}
    ) {
        self.store = store
        self.settings = settings
        self.onDidClose = onDidClose
        super.init()
    }

    public func show(step: SetupStep = .permissions) {
        NSApp.setActivationPolicy(.regular)
        store.refresh()

        if let window, let viewModel {
            viewModel.step = step
            viewModel.refresh()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            startLiveUpdates()
            return
        }

        let vm = SetupViewModel(
            initialStep: step,
            store: store,
            settings: settings,
            onComplete: { [weak self] in
                self?.window?.close()
            }
        )
        self.viewModel = vm

        let hosting = NSHostingController(rootView: SetupView(viewModel: vm, store: store))
        hosting.sizingOptions = [.preferredContentSize]
        let win = NSWindow(contentViewController: hosting)
        win.title = "\(MRUTabsConstants.appDisplayName) Setup"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
        startLiveUpdates()
    }

    public func refreshIfVisible() {
        guard isVisible else { return }
        viewModel?.refresh()
    }

    public func windowWillClose(_ notification: Notification) {
        settings.hasCompletedFirstLaunch = true
        stopLiveUpdates()
        onDidClose()
    }

    private func startLiveUpdates() {
        stopLiveUpdates()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.viewModel?.refresh()
            }
        }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.viewModel?.refresh()
            }
        }
    }

    private func stopLiveUpdates() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
            self.becomeActiveObserver = nil
        }
    }
}
