import AppKit
import MRUTabsCore
import MRUTabsShared
import SwiftUI

@MainActor
private final class SettingsViewModel: ObservableObject {
    static let customDelayTag = -1

    @Published var overlayDelayMs: Int
    @Published var isCustomDelay: Bool
    @Published var customDelayText: String
    @Published var focusCustomDelayRequestId: UUID?
    @Published var showingBrowsersSheet: Bool = false
    @Published var launchAtLogin: Bool
    @Published var automaticallyChecksForUpdates: Bool

    let store: BrowserStatusStore
    private let settings: AppSettings
    private let onOverlayDelayChanged: (Int) -> Void

    var selectedDelayOption: Int {
        isCustomDelay ? Self.customDelayTag : overlayDelayMs
    }

    init(
        settings: AppSettings,
        store: BrowserStatusStore,
        onOverlayDelayChanged: @escaping (Int) -> Void
    ) {
        self.settings = settings
        self.store = store
        self.onOverlayDelayChanged = onOverlayDelayChanged
        let initialDelay = settings.overlayDelayMs
        self.overlayDelayMs = initialDelay
        self.isCustomDelay = !AppSettings.overlayDelayOptionsMs.contains(initialDelay)
        self.customDelayText = String(initialDelay)
        self.launchAtLogin = settings.launchAtLogin
        self.automaticallyChecksForUpdates = settings.automaticallyChecksForUpdates
        refreshStatus()
    }

    func refreshStatus() {
        store.refresh()

        let latestDelay = settings.overlayDelayMs
        if latestDelay != overlayDelayMs {
            overlayDelayMs = latestDelay
            isCustomDelay = !AppSettings.overlayDelayOptionsMs.contains(latestDelay)
            customDelayText = String(latestDelay)
        }
        launchAtLogin = settings.launchAtLogin
        automaticallyChecksForUpdates = settings.automaticallyChecksForUpdates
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

    func openBrowsersSheet() {
        store.refresh()
        showingBrowsersSheet = true
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        settings.launchAtLogin = enabled
        launchAtLogin = settings.launchAtLogin
    }

    func updateAutomaticallyChecksForUpdates(_ enabled: Bool) {
        settings.automaticallyChecksForUpdates = enabled
        automaticallyChecksForUpdates = enabled
    }
}

private struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var store: BrowserStatusStore
    @ObservedObject var updateChecker: UpdateChecker
    let onShowUpdate: (AppRelease) -> Void
    @State private var isBrowsersRowHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Browsers")
                    .font(.headline)

                SettingsCardContainer {
                    Button {
                        viewModel.openBrowsersSheet()
                    } label: {
                        HStack(spacing: 12) {
                            BrowserIconStack(browsers: store.iconPreviewBrowsers)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Browsers & Permissions")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize()

                                Text(store.summarySubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            Spacer(minLength: 8)

                            let badge = store.summaryBadge
                            StatusPillView(text: badge.text, color: badge.color)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(isBrowsersRowHovered ? Color.primary.opacity(0.04) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isBrowsersRowHovered = hovering
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("General")
                    .font(.headline)

                SettingsCardContainer {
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
                                    .fixedSize()
                                Text("0–2000 ms recommended")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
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
                                    .fixedSize()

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
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Updates")
                    .font(.headline)

                SettingsCardContainer {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Version \(updateChecker.currentVersion)")
                                .font(.body)
                                .fixedSize()

                            Text(updateStatusSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        if let release = updateChecker.availableRelease {
                            StatusPillView(text: "v\(release.version.description)", color: .blue)

                            Button("View Update…") {
                                onShowUpdate(release)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                        } else {
                            Button(updateChecker.isChecking ? "Checking…" : "Check Now") {
                                Task {
                                    await updateChecker.checkForUpdates(userInitiated: true)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(updateChecker.isChecking)
                            .fixedSize()
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    Divider()

                    HStack {
                        Text("Check for Updates Automatically")
                            .font(.body)
                            .fixedSize()
                        Spacer()
                        Toggle(
                            "Check for Updates Automatically",
                            isOn: Binding(
                                get: { viewModel.automaticallyChecksForUpdates },
                                set: { viewModel.updateAutomaticallyChecksForUpdates($0) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .padding(20)
        .frame(width: 470)
        .sheet(isPresented: $viewModel.showingBrowsersSheet) {
            BrowsersPermissionsSheet(store: store)
        }
    }

    private var updateStatusSubtitle: String {
        switch updateChecker.state {
        case .idle:
            return "Checks GitHub Releases for new versions"
        case .checking:
            return "Checking for updates…"
        case .upToDate:
            return "You're up to date"
        case let .updateAvailable(release):
            return "Version \(release.version.description) is available"
        case let .failed(message):
            return message
        }
    }
}

private struct BrowsersPermissionsSheet: View {
    @ObservedObject var store: BrowserStatusStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Browsers & Permissions")
                    .font(.headline)
                    .fixedSize()
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .fixedSize()
            }

            SettingsCardContainer {
                ForEach(Array(store.browsers.enumerated()), id: \.element.id) { index, browser in
                    BrowserPermissionModalRow(
                        browser: browser,
                        isRequesting: store.promptingBundleId == browser.bundleId,
                        onToggleSelected: { selected in
                            store.setBrowserSelected(browser.bundleId, selected: selected)
                        },
                        onAllow: {
                            store.requestPermission(for: browser.bundleId)
                        },
                        onInstallExtension: {
                            store.openExtensionInstall(for: browser.bundleId)
                        }
                    )
                    if index < store.browsers.count - 1 {
                        Divider()
                    }
                }
            }

            if let browserName = store.suppressedPromptBrowserName {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text("Privacy & Security → System & App Protection Override → allow \(browserName) (\"Always\").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Spacer()

                Button("Open Privacy & Security…") {
                    store.openPrivacySettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(20)
        .frame(width: 490)
    }
}

private struct BrowserPermissionModalRow: View {
    let browser: SupportedBrowserStatus
    let isRequesting: Bool
    let onToggleSelected: (Bool) -> Void
    let onAllow: () -> Void
    let onInstallExtension: () -> Void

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

                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 10)

            switch browser.setupState {
            case .ready:
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .fixedSize()

            case .extensionNotConnected:
                Button(installButtonTitle) {
                    onInstallExtension()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()

            case .allowedNotRunning:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .fixedSize()

            case .needsPermission:
                Button(isRequesting ? "Opening…" : "Allow") {
                    onAllow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isRequesting)
                .fixedSize()

            case .disabled:
                EmptyView()

            case .notInstalled:
                Text("Not Installed")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            if browser.isInstalled {
                Toggle(
                    "Enable \(browser.displayName)",
                    isOn: Binding(
                        get: { browser.isSelected },
                        set: { onToggleSelected($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var subtitle: String? {
        switch browser.setupState {
        case .ready:
            return "Allowed · Connected"
        case .extensionNotConnected:
            return "Extension not connected"
        case .allowedNotRunning:
            return "Open browser to use"
        case .needsPermission:
            return browser.isExtensionConnected
                ? "Permission required · Connected"
                : "Permission required"
        case .disabled, .notInstalled:
            return nil
        }
    }
}

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var viewModel: SettingsViewModel?
    private var refreshTimer: Timer?
    private var becomeActiveObserver: NSObjectProtocol?

    private let settings: AppSettings
    private let store: BrowserStatusStore
    private let updateChecker: UpdateChecker
    private let onOverlayDelayChanged: (Int) -> Void
    private let onShowUpdate: (AppRelease) -> Void
    private let onDidClose: () -> Void

    public var isVisible: Bool {
        window?.isVisible == true
    }

    public init(
        settings: AppSettings,
        store: BrowserStatusStore,
        updateChecker: UpdateChecker,
        onOverlayDelayChanged: @escaping (Int) -> Void,
        onShowUpdate: @escaping (AppRelease) -> Void,
        onDidClose: @escaping () -> Void = {}
    ) {
        self.settings = settings
        self.store = store
        self.updateChecker = updateChecker
        self.onOverlayDelayChanged = onOverlayDelayChanged
        self.onShowUpdate = onShowUpdate
        self.onDidClose = onDidClose
        super.init()
    }

    public func show(focusCustomDelay: Bool = false, openBrowsersSheet: Bool = false) {
        NSApp.setActivationPolicy(.regular)
        if let window {
            viewModel?.refreshStatus()
            if focusCustomDelay {
                viewModel?.beginCustomDelayEditing()
            }
            if openBrowsersSheet {
                viewModel?.openBrowsersSheet()
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            startLiveUpdates()
            return
        }

        let vm = SettingsViewModel(
            settings: settings,
            store: store,
            onOverlayDelayChanged: onOverlayDelayChanged
        )
        if focusCustomDelay {
            vm.beginCustomDelayEditing()
        }
        if openBrowsersSheet {
            vm.openBrowsersSheet()
        }
        self.viewModel = vm

        let hosting = NSHostingController(
            rootView: SettingsView(
                viewModel: vm,
                store: store,
                updateChecker: updateChecker,
                onShowUpdate: onShowUpdate
            )
        )
        hosting.sizingOptions = [.preferredContentSize]
        let win = NSWindow(contentViewController: hosting)
        win.title = "\(MRUTabsConstants.appDisplayName) Settings"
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
        viewModel?.refreshStatus()
    }

    public func windowWillClose(_ notification: Notification) {
        stopLiveUpdates()
        onDidClose()
    }

    private func startLiveUpdates() {
        stopLiveUpdates()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.viewModel?.refreshStatus()
            }
        }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.viewModel?.refreshStatus()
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
