import AppKit
import CoreGraphics
import Foundation
import MRUTabsCore
import MRUTabsShared
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "app")

public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = AppSettings()
    private let registry = ClientRegistry()
    private lazy var ipcServer = IPCServer(targetBundleIds: Set(AppSettings.defaultTargetBundleIds))
    private var browserStatusStore: BrowserStatusStore!
    private var updateChecker: UpdateChecker!
    private var setupWindowController: SetupWindowController!
    private var settingsWindowController: SettingsWindowController!
    private var updateWindowController: UpdateWindowController!
    private let hotKeySuppressor = SymbolicHotKeySuppressor()

    private struct FrontmostBrowser: Equatable {
        let pid: pid_t
        let bundleId: String
    }

    private let stateLock = OSAllocatedUnfairLock()
    private var session: SwitcherSession
    private var frontmostBrowser: FrontmostBrowser? = nil
    private var activeTargetClientId: Int? = nil
    private var pendingBroadcastClientIds: Set<Int> = []
    private var pendingBroadcastSessionId: Int? = nil

    private var eventTap: EventTapController!
    private var overlayController: OverlayController!
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()

    private var accessibilityRetryTimer: Timer?
    private var permissionRetryTimer: Timer?
    private var ungrantedClientIds: Set<Int> = []
    private var showOverlayWorkItem: DispatchWorkItem?
    private var watchdogTimer: Timer?

    public override init() {
        self.session = SwitcherSession(overlayDelay: settings.overlayDelaySeconds)
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        hotKeySuppressor.recoverOnLaunch()
        installNativeMessagingHostsIfNeeded()

        overlayController = OverlayController()
        overlayController.onRowClicked = { [weak self] index in
            self?.handleEventAndDispatch(.overlayRowClicked(index))
        }
        overlayController.onCloseTab = { [weak self] tabId in
            self?.handleEventAndDispatch(.overlayCloseClicked(tabId: tabId))
        }
        overlayController.onOpenExtensions = { [weak self] bundleId in
            self?.overlayController.hide()
            Permissions.openExtensionsSettings(forBundleId: bundleId)
        }
        overlayController.onDismissNotice = { [weak self] in
            self?.overlayController.hide()
        }

        seedInitialBrowserSelectionIfNeeded()
        setupUIControllers()
        setupMainMenu()
        setupStatusItem()
        setupFrontmostTracking()
        setupIPC()
        setupEventTap()
        updateChecker.startAutomaticChecks()

        if !settings.hasCompletedFirstLaunch {
            openSetupWindow(step: .chooseBrowsers)
        }
    }

    private func seedInitialBrowserSelectionIfNeeded() {
        guard !settings.hasConfiguredBrowsers else { return }
        let installed = BrowserCatalog.installedBundleIds()
        let alreadyGranted = installed.filter { Permissions.hasAccess(toBundleId: $0) }
        if !alreadyGranted.isEmpty {
            settings.selectedBrowserBundleIds = Set(alreadyGranted)
        } else if !settings.hasCompletedFirstLaunch && installed.count == 1 {
            settings.selectedBrowserBundleIds = Set(installed)
        } else {
            settings.selectedBrowserBundleIds = []
        }
    }

    @MainActor
    private func setupUIControllers() {
        let store = BrowserStatusStore(
            settings: settings,
            getConnectedBundleIds: { [weak self] in
                self?.registry.connectedBrowserBundleIds() ?? []
            },
            onPermissionsChanged: { [weak self] in
                self?.tryStartEventTap()
                self?.recheckAllClientPermissions()
            },
            onSelectionChanged: { [weak self] in
                self?.handleBrowserSelectionChanged()
            }
        )
        self.browserStatusStore = store

        let checker = UpdateChecker(settings: settings)
        self.updateChecker = checker

        self.updateWindowController = UpdateWindowController(
            onDidClose: { [weak self] in
                self?.updateActivationPolicyIfNoWindowsVisible()
            }
        )

        checker.onStateChanged = { [weak self] in
            self?.updateStatusItemIcon()
        }
        checker.onAutomaticUpdateFound = { [weak self] release in
            guard let self else { return }
            guard self.setupWindowController?.isVisible != true else { return }
            let isSessionActive = self.stateLock.withLock { self.session.isActive }
            guard !isSessionActive else { return }
            self.showUpdateWindow(for: release)
        }

        self.setupWindowController = SetupWindowController(
            store: store,
            settings: settings,
            onDidClose: { [weak self] in
                self?.updateActivationPolicyIfNoWindowsVisible()
            }
        )

        self.settingsWindowController = SettingsWindowController(
            settings: settings,
            store: store,
            updateChecker: checker,
            onOverlayDelayChanged: { [weak self] ms in
                guard let self else { return }
                let seconds = TimeInterval(ms) / 1000.0
                self.stateLock.withLock {
                    self.session.overlayDelay = seconds
                }
            },
            onShowUpdate: { [weak self] release in
                self?.showUpdateWindow(for: release)
            },
            onDidClose: { [weak self] in
                self?.updateActivationPolicyIfNoWindowsVisible()
            }
        )
    }

    @MainActor
    private func updateActivationPolicyIfNoWindowsVisible() {
        let hasVisible = (setupWindowController?.isVisible == true)
            || (settingsWindowController?.isVisible == true)
            || (updateWindowController?.isVisible == true)
        if !hasVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @MainActor
    private func refreshVisibleWindows() {
        setupWindowController?.refreshIfVisible()
        settingsWindowController?.refreshIfVisible()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if flag {
            if setupWindowController?.isVisible == true {
                setupWindowController.show()
            } else {
                openSettingsWindow()
            }
            return true
        }
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.button?.performClick(nil)
        }
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKeySuppressor.restore()
        updateChecker?.stopAutomaticChecks()
        accessibilityRetryTimer?.invalidate()
        stopPermissionRetryTimer()
        stopWatchdog()
        eventTap?.stop()
        ipcServer.stop()
    }

    private func installNativeMessagingHostsIfNeeded() {
        do {
            let written = try NativeMessagingHostInstaller.installIfBundled()
            if !written.isEmpty {
                logger.info("Updated native messaging host manifests: \(written.map(\.path).joined(separator: ", "), privacy: .public)")
            }
        } catch {
            logger.error("Failed to install native messaging host manifests: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Status Item & Menu

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesManually), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(MRUTabsConstants.appDisplayName)", action: #selector(quitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func makeMenuBarIcon(hasUpdateBadge: Bool = false) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let bars: [(y: CGFloat, width: CGFloat, height: CGFloat, alpha: CGFloat)] = [
                (y: 12.2, width: 10.0, height: 2.4, alpha: 0.45),
                (y: 7.8, width: 12.4, height: 2.8, alpha: 0.72),
                (y: 3.0, width: 15.0, height: 3.4, alpha: 1.0),
            ]
            for bar in bars {
                let rect = NSRect(
                    x: (size.width - bar.width) / 2.0,
                    y: bar.y,
                    width: bar.width,
                    height: bar.height
                )
                NSColor.black.withAlphaComponent(bar.alpha).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 0.9, yRadius: 0.9).fill()
            }
            if hasUpdateBadge {
                let dotRect = NSRect(x: 13.4, y: 13.4, width: 4.2, height: 4.2)
                NSColor.black.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = hasUpdateBadge
            ? "\(MRUTabsConstants.appDisplayName) (Update available)"
            : MRUTabsConstants.appDisplayName
        return image
    }

    @MainActor
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusItemIcon()
        statusMenu.delegate = self
        statusItem.menu = statusMenu
    }

    @MainActor
    private func updateStatusItemIcon() {
        guard let button = statusItem?.button else { return }
        let hasBadge = updateChecker?.hasUnacknowledgedUpdate ?? false
        button.image = makeMenuBarIcon(hasUpdateBadge: hasBadge)
    }

    public func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    @MainActor
    private func rebuildMenu() {
        statusMenu.removeAllItems()
        browserStatusStore.refresh()

        if let release = updateChecker?.availableRelease {
            let updateItem = NSMenuItem(
                title: "Update Available (v\(release.version.description))…",
                action: #selector(openAvailableUpdate),
                keyEquivalent: ""
            )
            updateItem.target = self
            updateItem.image = NSImage(
                systemSymbolName: "arrow.down.circle.fill",
                accessibilityDescription: "Update available"
            )
            statusMenu.addItem(updateItem)
            statusMenu.addItem(.separator())
        }

        if !browserStatusStore.hasAnySelectedBrowser {
            let setupAlertItem = NSMenuItem(
                title: "Finish Setup…",
                action: #selector(openSetupChooseBrowsers),
                keyEquivalent: ""
            )
            setupAlertItem.target = self
            setupAlertItem.image = NSImage(
                systemSymbolName: "exclamationmark.triangle.fill",
                accessibilityDescription: "Setup needed"
            )
            statusMenu.addItem(setupAlertItem)
            statusMenu.addItem(.separator())
        } else if let firstNeedsPerm = browserStatusStore.needsPermissionBrowsers.first {
            let title = browserStatusStore.needsPermissionBrowsers.count == 1
                ? "Allow \(firstNeedsPerm.displayName)…"
                : "Allow Selected Browsers…"
            let permAlertItem = NSMenuItem(
                title: title,
                action: #selector(openSetupPermissions),
                keyEquivalent: ""
            )
            permAlertItem.target = self
            permAlertItem.image = NSImage(
                systemSymbolName: "exclamationmark.triangle.fill",
                accessibilityDescription: "Permission needed"
            )
            statusMenu.addItem(permAlertItem)
            statusMenu.addItem(.separator())
        } else if !browserStatusStore.needsExtensionBrowsers.isEmpty {
            let extAlertItem = NSMenuItem(
                title: "Install Browser Extension…",
                action: #selector(openSetupExtension),
                keyEquivalent: ""
            )
            extAlertItem.target = self
            extAlertItem.image = NSImage(
                systemSymbolName: "puzzlepiece.extension",
                accessibilityDescription: "Extension needed"
            )
            statusMenu.addItem(extAlertItem)
            statusMenu.addItem(.separator())
        }

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        statusMenu.addItem(settingsItem)

        let setupGuideItem = NSMenuItem(title: "Setup Guide…", action: #selector(openSetupChooseBrowsers), keyEquivalent: "")
        setupGuideItem.target = self
        statusMenu.addItem(setupGuideItem)

        let isCheckingUpdates = updateChecker?.isChecking ?? false
        let checkUpdatesItem = NSMenuItem(
            title: isCheckingUpdates ? "Checking for Updates…" : "Check for Updates…",
            action: isCheckingUpdates ? nil : #selector(checkForUpdatesManually),
            keyEquivalent: ""
        )
        checkUpdatesItem.target = self
        statusMenu.addItem(checkUpdatesItem)
        statusMenu.addItem(.separator())

        // Overlay Delay submenu
        let delayMenu = NSMenu()
        let currentDelay = settings.overlayDelayMs
        for ms in AppSettings.overlayDelayOptionsMs {
            let item = NSMenuItem(title: "\(ms) ms", action: #selector(selectOverlayDelay(_:)), keyEquivalent: "")
            item.target = self
            item.tag = ms
            item.state = (ms == currentDelay) ? .on : .off
            delayMenu.addItem(item)
        }
        if !AppSettings.overlayDelayOptionsMs.contains(currentDelay) {
            let customItem = NSMenuItem(
                title: "Custom (\(currentDelay) ms)...",
                action: #selector(openCustomDelaySettings),
                keyEquivalent: ""
            )
            customItem.target = self
            customItem.state = .on
            delayMenu.addItem(customItem)
        } else {
            let customItem = NSMenuItem(
                title: "Custom...",
                action: #selector(openCustomDelaySettings),
                keyEquivalent: ""
            )
            customItem.target = self
            delayMenu.addItem(customItem)
        }
        let delayParent = NSMenuItem(title: "Overlay Delay", action: nil, keyEquivalent: "")
        delayParent.submenu = delayMenu
        statusMenu.addItem(delayParent)

        // Launch at Login
        let launchItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = settings.launchAtLogin ? .on : .off
        statusMenu.addItem(launchItem)

        statusMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit \(MRUTabsConstants.appDisplayName)", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        statusMenu.addItem(quitItem)
    }

    @MainActor
    @objc private func openSettingsWindow() {
        settingsWindowController.show()
    }

    @MainActor
    @objc private func openCustomDelaySettings() {
        settingsWindowController.show(focusCustomDelay: true)
    }

    @MainActor
    @objc private func openSetupChooseBrowsers() {
        openSetupWindow(step: .chooseBrowsers)
    }

    @MainActor
    @objc private func openSetupPermissions() {
        openSetupWindow(step: .permissions)
    }

    @MainActor
    @objc private func openSetupExtension() {
        openSetupWindow(step: .extensionInstall)
    }

    @MainActor
    private func openSetupWindow(step: SetupStep) {
        setupWindowController.show(step: step)
    }

    @MainActor
    private func showUpdateWindow(for release: AppRelease) {
        updateChecker.markNotified(release.version)
        updateWindowController.show(
            release: release,
            currentVersion: updateChecker.currentVersion,
            onSkip: { [weak self] in
                self?.updateChecker.skipVersion(release.version)
            }
        )
    }

    @MainActor
    @objc private func openAvailableUpdate() {
        guard let release = updateChecker?.availableRelease else {
            checkForUpdatesManually()
            return
        }
        showUpdateWindow(for: release)
    }

    @MainActor
    @objc private func checkForUpdatesManually() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.updateChecker.checkForUpdates(userInitiated: true)
            switch outcome {
            case let .updateAvailable(release):
                self.showUpdateWindow(for: release)
            case .upToDate:
                self.showUpToDateAlert()
            case let .failed(message):
                self.showUpdateErrorAlert(message: message)
            }
        }
    }

    @MainActor
    private func showUpToDateAlert() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "You're up to date!"
        alert.informativeText = "\(MRUTabsConstants.appDisplayName) \(updateChecker.currentVersion) is currently the newest version available."
        alert.addButton(withTitle: "OK")
        alert.runModal()
        updateActivationPolicyIfNoWindowsVisible()
    }

    @MainActor
    private func showUpdateErrorAlert(message: String) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Unable to Check for Updates"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Releases Page")
        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            NSWorkspace.shared.open(GitHubReleaseParser.releasesPageURL)
        }
        updateActivationPolicyIfNoWindowsVisible()
    }

    @objc private func selectOverlayDelay(_ sender: NSMenuItem) {
        let ms = sender.tag
        settings.overlayDelayMs = ms
        let seconds = settings.overlayDelaySeconds
        stateLock.withLock {
            session.overlayDelay = seconds
        }
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        settings.launchAtLogin = !settings.launchAtLogin
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Frontmost App Tracking

    private func setupFrontmostTracking() {
        updateFrontmost(app: NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(frontmostAppDidChange(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    @objc private func frontmostAppDidChange(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        updateFrontmost(app: app)
    }

    private func runningTargetBrowserPid() -> pid_t? {
        let targetIds = settings.selectedBrowserBundleIds
        guard !targetIds.isEmpty else { return nil }
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           targetIds.contains(bid) {
            return front.processIdentifier
        }
        return NSWorkspace.shared.runningApplications
            .first(where: { app in
                guard let bid = app.bundleIdentifier else { return false }
                return targetIds.contains(bid)
            })?
            .processIdentifier
    }

    private func handleBrowserSelectionChanged() {
        let selectedIds = settings.selectedBrowserBundleIds
        if let tap = eventTap, tap.isRunning, let pid = tap.currentTargetPid {
            let currentBundleId = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if currentBundleId.map({ !selectedIds.contains($0) }) ?? true {
                tap.stop()
            }
        }
        updateFrontmost(app: NSWorkspace.shared.frontmostApplication)
        if runningTargetBrowserPid() != nil {
            tryStartEventTap()
        }
        recheckAllClientPermissions()
    }

    private func updateFrontmost(app: NSRunningApplication?) {
        let bundleId = app?.bundleIdentifier ?? ""
        let targetIds = settings.selectedBrowserBundleIds
        let nowBrowser: FrontmostBrowser?
        if let app, targetIds.contains(bundleId) {
            nowBrowser = FrontmostBrowser(pid: app.processIdentifier, bundleId: bundleId)
        } else {
            nowBrowser = nil
        }
        logger.debug("Frontmost app: \(bundleId, privacy: .public) (isTargetBrowser=\(nowBrowser != nil))")

        let prevBrowser = stateLock.withLock { () -> FrontmostBrowser? in
            let prev = frontmostBrowser
            frontmostBrowser = nowBrowser
            return prev
        }

        if let nowBrowser, let tap = eventTap {
            if !tap.isRunning || tap.currentTargetPid != nowBrowser.pid {
                _ = tap.start(forPid: nowBrowser.pid)
            }
            recheckAllClientPermissions()
        }

        if let prevBrowser, prevBrowser != nowBrowser {
            handleEventAndDispatch(.frontmostChangedAwayFromBrowser)
        }
    }

    // MARK: - IPC Server

    private func setupIPC() {
        ipcServer.onConnect = { [weak self] clientId, browserPid, browserBundleId in
            self?.registry.register(
                clientId: clientId,
                browserPid: browserPid,
                browserBundleId: browserBundleId
            )
        }

        ipcServer.onDisconnect = { [weak self] clientId in
            guard let self else { return }
            self.registry.unregister(clientId: clientId)
            DispatchQueue.main.async {
                self.ungrantedClientIds.remove(clientId)
                if self.ungrantedClientIds.isEmpty {
                    self.stopPermissionRetryTimer()
                }
                self.refreshVisibleWindows()
            }
            let shouldCancel = self.stateLock.withLock { () -> Bool in
                self.pendingBroadcastClientIds.remove(clientId)
                if self.activeTargetClientId == clientId {
                    return true
                }
                if self.activeTargetClientId == nil,
                   let broadcastSid = self.pendingBroadcastSessionId,
                   broadcastSid == self.session.activeSessionId,
                   self.pendingBroadcastClientIds.isEmpty {
                    return true
                }
                return false
            }
            if shouldCancel {
                self.handleEventAndDispatch(.targetClientDisconnected)
            }
        }

        ipcServer.onMessage = { [weak self] clientId, message in
            self?.handleExtensionMessage(clientId: clientId, message: message)
        }

        do {
            try ipcServer.start()
        } catch {
            logger.error("Failed to start IPC server: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func handleExtensionMessage(clientId: Int, message: ExtensionMessage) {
        switch message {
        case let .hello(proto, extVersion, focused, windowId, incognitoAllowed):
            logger.info("Client #\(clientId) hello (v\(extVersion, privacy: .public), proto=\(proto), focused=\(focused))")
            registry.handleHello(
                clientId: clientId,
                extVersion: extVersion,
                focused: focused,
                windowId: windowId,
                incognitoAllowed: incognitoAllowed
            )
            sendPermissionStatus(to: clientId)
            DispatchQueue.main.async { [weak self] in
                self?.refreshVisibleWindows()
            }

        case let .focus(focused, windowId):
            registry.handleFocus(clientId: clientId, focused: focused, windowId: windowId)

        case let .tabs(sessionId, tabs):
            let shouldProcess = stateLock.withLock { () -> Bool in
                guard session.activeSessionId == sessionId else { return false }
                if let activeId = activeTargetClientId {
                    return activeId == clientId
                }
                if pendingBroadcastSessionId == sessionId, pendingBroadcastClientIds.contains(clientId) {
                    pendingBroadcastClientIds.remove(clientId)
                    if tabs.isEmpty && !pendingBroadcastClientIds.isEmpty {
                        return false
                    }
                    activeTargetClientId = clientId
                    pendingBroadcastClientIds.removeAll()
                    pendingBroadcastSessionId = nil
                    return true
                }
                return true
            }
            guard shouldProcess else { return }
            let (_, actions) = stateLock.withLock {
                session.handle(.tabsReceived(sessionId: sessionId, tabIds: tabs.map(\.tabId)))
            }
            let selectedIndex: Int? = actions.compactMap { action in
                if case let .updateSelection(idx) = action { return idx }
                return nil
            }.last

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let stillActive = self.stateLock.withLock { self.session.activeSessionId == sessionId }
                if stillActive {
                    self.overlayController.setTabs(tabs, selectedIndex: selectedIndex)
                }
                self.executeActionsOnMain(actions)
            }

        case let .icons(sessionId, icons):
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let stillActive = self.stateLock.withLock { self.session.activeSessionId == sessionId }
                if stillActive {
                    self.overlayController.applyIcons(icons)
                }
            }

        case .checkPermission:
            sendPermissionStatus(to: clientId)

        case let .error(sessionId, msg):
            logger.error("Client #\(clientId) error (session=\(sessionId ?? -1)): \(msg, privacy: .public)")
            if msg == "incognito_not_allowed" {
                let shouldShow = stateLock.withLock { () -> Bool in
                    guard sessionId == nil || session.activeSessionId == sessionId else { return false }
                    _ = session.handle(.escDown)
                    activeTargetClientId = nil
                    pendingBroadcastClientIds.removeAll()
                    pendingBroadcastSessionId = nil
                    return true
                }
                if shouldShow {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.hotKeySuppressor.restore()
                        self.cancelScheduledOverlay()
                        self.stopWatchdog()
                        self.overlayController.hide()
                    }
                }
            }
        }
    }

    // MARK: - Event Tap & Accessibility

    private func setupEventTap() {
        eventTap = EventTapController(callbacks: .init(
            isBrowserFrontmost: { [weak self] in
                guard let self else { return false }
                return self.stateLock.withLock { self.frontmostBrowser != nil }
            },
            hasTargetClient: { [weak self] in
                guard let self else { return false }
                let frontmost = self.stateLock.withLock { self.frontmostBrowser }
                guard self.registry.hasTargetClient(
                    forBrowserPid: frontmost?.pid,
                    bundleId: frontmost?.bundleId
                ) else {
                    return false
                }
                if !self.registry.hasIncognitoAccess(forBrowserPid: frontmost?.pid, bundleId: frontmost?.bundleId),
                   !self.registry.hasFocusedClient(forBrowserPid: frontmost?.pid, bundleId: frontmost?.bundleId) {
                    return false
                }
                return true
            },
            handleEvent: { [weak self] event in
                guard let self else { return (.pass, []) }
                return self.stateLock.withLock {
                    self.session.handle(event)
                }
            },
            dispatchActions: { [weak self] actions in
                self?.dispatchActions(actions)
            },
            isSessionActive: { [weak self] in
                guard let self else { return false }
                return self.stateLock.withLock { self.session.isActive }
            }
        ))

        let browserPid = runningTargetBrowserPid()
        if let browserPid, eventTap.start(forPid: browserPid) {
            logger.info("Startup: eventTap started (browserPid=\(browserPid))")
            return
        }

        logger.info("Startup: eventTap deferred (browserPid=\(browserPid ?? -1))")
        if browserPid != nil {
            startAccessibilityRetryTimer()
        }
    }

    private func startAccessibilityRetryTimer() {
        accessibilityRetryTimer?.invalidate()
        accessibilityRetryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.tryStartEventTap()
        }
    }

    private func tryStartEventTap() {
        if eventTap.start(forPid: runningTargetBrowserPid()) {
            accessibilityRetryTimer?.invalidate()
            accessibilityRetryTimer = nil
            DispatchQueue.main.async { [weak self] in
                self?.refreshVisibleWindows()
            }
            recheckAllClientPermissions()
        }
    }

    private func resolvedBundleId(for client: ClientInfo) -> String? {
        if let bundleId = client.browserBundleId, !bundleId.isEmpty {
            return bundleId
        }
        if let pid = client.browserPid {
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
        return stateLock.withLock { frontmostBrowser?.bundleId }
    }

    private func permissionDeniedMessage(for browserBundleId: String?) -> String {
        let browserName = BrowserCatalog.displayName(forBundleId: browserBundleId)
        return "Allow \(browserName) in System Settings → Privacy & Security → System & App Protection Override."
    }

    private func sendPermissionStatus(to clientId: Int) {
        guard let client = registry.clientInfo(for: clientId) else { return }
        let bundleId = resolvedBundleId(for: client)
        let isSelected = bundleId.map { settings.selectedBrowserBundleIds.contains($0) } ?? false

        let granted: Bool
        let msg: String?
        if !isSelected {
            let browserName = BrowserCatalog.displayName(forBundleId: bundleId)
            granted = false
            msg = "Enable \(browserName) in \(MRUTabsConstants.appDisplayName) Settings."
        } else if let bundleId, Permissions.hasAccess(toBundleId: bundleId) {
            granted = true
            msg = nil
        } else {
            granted = false
            msg = permissionDeniedMessage(for: bundleId)
        }

        ipcServer.send(.permissionStatus(granted: granted, message: msg), to: clientId)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if granted || !isSelected {
                self.ungrantedClientIds.remove(clientId)
                if self.ungrantedClientIds.isEmpty {
                    self.stopPermissionRetryTimer()
                }
            } else {
                self.ungrantedClientIds.insert(clientId)
                self.startPermissionRetryTimer()
            }
        }
    }

    private func recheckAllClientPermissions() {
        for client in registry.allClients() {
            sendPermissionStatus(to: client.clientId)
        }
    }

    private func startPermissionRetryTimer() {
        guard permissionRetryTimer == nil else { return }
        permissionRetryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let ids = Array(self.ungrantedClientIds)
            if ids.isEmpty {
                self.stopPermissionRetryTimer()
                return
            }
            for clientId in ids {
                self.sendPermissionStatus(to: clientId)
            }
        }
    }

    private func stopPermissionRetryTimer() {
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
    }

    // MARK: - Action Dispatch & Watchdog

    private func handleEventAndDispatch(_ event: InputEvent) {
        let (_, actions) = stateLock.withLock {
            session.handle(event)
        }
        if !actions.isEmpty {
            dispatchActions(actions)
        }
    }

    private func dispatchActions(_ actions: [Action]) {
        DispatchQueue.main.async { [weak self] in
            self?.executeActionsOnMain(actions)
        }
    }

    @MainActor
    private func executeActionsOnMain(_ actions: [Action]) {
        for action in actions {
            switch action {
            case let .sendBegin(sessionId):
                let frontmost = stateLock.withLock { frontmostBrowser }
                let targetIds = registry.targetClientIds(
                    forBrowserPid: frontmost?.pid,
                    bundleId: frontmost?.bundleId
                )
                stateLock.withLock {
                    if targetIds.count == 1 {
                        activeTargetClientId = targetIds[0]
                        pendingBroadcastClientIds.removeAll()
                        pendingBroadcastSessionId = nil
                    } else {
                        activeTargetClientId = nil
                        pendingBroadcastClientIds = Set(targetIds)
                        pendingBroadcastSessionId = targetIds.isEmpty ? nil : sessionId
                    }
                }
                hotKeySuppressor.suppressCtrlArrows()
                overlayController.resetForNewSession()
                startWatchdog()
                for targetId in targetIds {
                    ipcServer.send(.begin(sessionId: sessionId), to: targetId)
                }

            case let .sendCommit(sessionId, presses):
                hotKeySuppressor.restore()
                cancelScheduledOverlay()
                stopWatchdog()
                let (savedId, frontmost) = stateLock.withLock { () -> (Int?, FrontmostBrowser?) in
                    let id = activeTargetClientId
                    activeTargetClientId = nil
                    pendingBroadcastClientIds.removeAll()
                    pendingBroadcastSessionId = nil
                    return (id, frontmostBrowser)
                }
                let targetId = savedId ?? registry.targetClientId(
                    forBrowserPid: frontmost?.pid,
                    bundleId: frontmost?.bundleId
                )
                if let targetId {
                    ipcServer.send(.commit(sessionId: sessionId, presses: presses), to: targetId)
                }

            case let .sendCloseTab(sessionId, tabId):
                let (savedId, frontmost) = stateLock.withLock { (activeTargetClientId, frontmostBrowser) }
                let targetId = savedId ?? registry.targetClientId(
                    forBrowserPid: frontmost?.pid,
                    bundleId: frontmost?.bundleId
                )
                if let targetId {
                    ipcServer.send(.closeTab(sessionId: sessionId, tabId: tabId), to: targetId)
                }

            case let .sendCancel(sessionId):
                hotKeySuppressor.restore()
                cancelScheduledOverlay()
                stopWatchdog()
                let targetId = stateLock.withLock { () -> Int? in
                    let id = activeTargetClientId
                    activeTargetClientId = nil
                    pendingBroadcastClientIds.removeAll()
                    pendingBroadcastSessionId = nil
                    return id
                }
                if let targetId {
                    ipcServer.send(.cancel(sessionId: sessionId), to: targetId)
                }

            case let .scheduleShowOverlay(sessionId, delay):
                cancelScheduledOverlay()
                let work = DispatchWorkItem { [weak self] in
                    self?.handleEventAndDispatch(.showDelayElapsed(sessionId: sessionId))
                }
                showOverlayWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)

            case .showOverlay:
                overlayController.show()

            case let .updateSelection(index):
                overlayController.updateSelection(index)

            case let .removeTab(tabId, newSelectedIndex):
                overlayController.removeTab(tabId: tabId, selectedIndex: newSelectedIndex)

            case .hideOverlay:
                hotKeySuppressor.restore()
                cancelScheduledOverlay()
                stopWatchdog()
                stateLock.withLock {
                    if !session.isActive {
                        activeTargetClientId = nil
                        pendingBroadcastClientIds.removeAll()
                        pendingBroadcastSessionId = nil
                    }
                }
                if !overlayController.isShowingPrivateNotice {
                    overlayController.hide()
                }
            }
        }
    }

    private func cancelScheduledOverlay() {
        showOverlayWorkItem?.cancel()
        showOverlayWorkItem = nil
    }

    /// Safety net while a session is active: if a Ctrl release flagsChanged event was missed,
    /// detect it within 250ms and commit cleanly. Never runs when idle.
    private func startWatchdog() {
        guard watchdogTimer == nil else { return }
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            let active = self.stateLock.withLock { self.session.isActive }
            if !active {
                self.stopWatchdog()
                return
            }
            let ctrlHeld = CGEventSource.flagsState(.combinedSessionState).contains(.maskControl)
            if !ctrlHeld {
                logger.warning("Watchdog detected Ctrl release (missed flagsChanged)")
                self.handleEventAndDispatch(.ctrlReleased)
            }
        }
    }

    private func stopWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
    }
}
