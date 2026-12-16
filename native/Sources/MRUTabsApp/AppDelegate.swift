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
    private lazy var ipcServer = IPCServer(targetBundleIds: settings.targetBundleIds)
    private let onboarding = OnboardingWindowController()
    private let hotKeySuppressor = SymbolicHotKeySuppressor()

    private struct FrontmostBrowser: Equatable {
        let pid: pid_t
        let bundleId: String
    }

    private let stateLock = OSAllocatedUnfairLock()
    private var session: SwitcherSession
    private var frontmostBrowser: FrontmostBrowser? = nil
    private var activeTargetClientId: Int? = nil

    private var eventTap: EventTapController!
    private var overlayController: OverlayController!
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()

    private var accessibilityRetryTimer: Timer?
    private var showOverlayWorkItem: DispatchWorkItem?
    private var watchdogTimer: Timer?

    public override init() {
        self.session = SwitcherSession(overlayDelay: settings.overlayDelaySeconds)
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        hotKeySuppressor.recoverOnLaunch()

        overlayController = OverlayController()
        overlayController.onRowClicked = { [weak self] index in
            self?.handleEventAndDispatch(.overlayRowClicked(index))
        }
        overlayController.onCloseTab = { [weak self] tabId in
            self?.handleEventAndDispatch(.overlayCloseClicked(tabId: tabId))
        }

        setupStatusItem()
        setupFrontmostTracking()
        setupIPC()
        setupEventTap()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKeySuppressor.restore()
        accessibilityRetryTimer?.invalidate()
        stopWatchdog()
        eventTap?.stop()
        ipcServer.stop()
    }

    // MARK: - Status Item & Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "MRU Tabs")
            image?.isTemplate = true
            button.image = image
        }
        statusMenu.delegate = self
        statusItem.menu = statusMenu
    }

    public func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        statusMenu.removeAllItems()

        let tapRunning = eventTap.isRunning
        let axTitle = tapRunning ? "Event Tap: Active" : "Permission Required — Click to Open Settings"
        let axItem = NSMenuItem(
            title: axTitle,
            action: tapRunning ? nil : #selector(openAccessibilitySettingsAction),
            keyEquivalent: ""
        )
        axItem.target = self
        axItem.image = NSImage(
            systemSymbolName: tapRunning ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            accessibilityDescription: nil
        )
        statusMenu.addItem(axItem)

        let summary = registry.summary()
        let clientsTitle: String
        if summary.totalClients == 0 {
            clientsTitle = "Clients: 0 (no browser profile connected)"
        } else if let focusedId = summary.focusedClientId {
            let browserName = AppSettings.browserDisplayName(forBundleId: summary.focusedBrowserBundleId) ?? "profile"
            clientsTitle = "Clients: \(summary.totalClients) (focused: \(browserName) #\(focusedId))"
        } else {
            clientsTitle = "Clients: \(summary.totalClients) (none focused)"
        }
        let clientsItem = NSMenuItem(title: clientsTitle, action: nil, keyEquivalent: "")
        clientsItem.isEnabled = false
        statusMenu.addItem(clientsItem)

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

        // Open Extensions Page submenu
        let extensionsMenu = NSMenu()
        let braveExtItem = NSMenuItem(
            title: "Brave (brave://extensions)",
            action: #selector(openBraveExtensions),
            keyEquivalent: ""
        )
        braveExtItem.target = self
        extensionsMenu.addItem(braveExtItem)

        let chromeExtItem = NSMenuItem(
            title: "Google Chrome (chrome://extensions)",
            action: #selector(openChromeExtensions),
            keyEquivalent: ""
        )
        chromeExtItem.target = self
        extensionsMenu.addItem(chromeExtItem)

        let extParent = NSMenuItem(title: "Open Extensions Page", action: nil, keyEquivalent: "")
        extParent.submenu = extensionsMenu
        statusMenu.addItem(extParent)

        statusMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit MRU Tabs", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        statusMenu.addItem(quitItem)
    }

    @objc private func openAccessibilitySettingsAction() {
        Permissions.openAccessibilitySettings()
        onboarding.show { [weak self] in
            self?.tryStartEventTap()
        }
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

    @objc private func openBraveExtensions() {
        openExtensionsPage(bundleIds: AppSettings.defaultTargetBundleIds.filter { $0.hasPrefix("com.brave.") }, fallbackAppName: "Brave Browser", urlString: "brave://extensions")
    }

    @objc private func openChromeExtensions() {
        openExtensionsPage(bundleIds: AppSettings.defaultTargetBundleIds.filter { $0.hasPrefix("com.google.Chrome") }, fallbackAppName: "Google Chrome", urlString: "chrome://extensions")
    }

    private func openExtensionsPage(bundleIds: [String], fallbackAppName: String, urlString: String) {
        let runningBundleId = NSWorkspace.shared.runningApplications
            .compactMap(\.bundleIdentifier)
            .first(where: { bundleIds.contains($0) })
        let targetBundleId = runningBundleId ?? bundleIds.first(where: {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        })

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if let targetBundleId {
            process.arguments = ["-b", targetBundleId, urlString]
        } else {
            process.arguments = ["-a", fallbackAppName, urlString]
        }
        try? process.run()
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
        let targetIds = settings.targetBundleIds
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

    private func updateFrontmost(app: NSRunningApplication?) {
        let bundleId = app?.bundleIdentifier ?? ""
        let targetIds = settings.targetBundleIds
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
            let wasActiveTarget = self.stateLock.withLock {
                self.activeTargetClientId == clientId
            }
            if wasActiveTarget {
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
        case let .hello(proto, extVersion, focused, windowId):
            logger.info("Client #\(clientId) hello (v\(extVersion, privacy: .public), proto=\(proto), focused=\(focused))")
            registry.handleHello(clientId: clientId, extVersion: extVersion, focused: focused, windowId: windowId)

        case let .focus(focused, windowId):
            registry.handleFocus(clientId: clientId, focused: focused, windowId: windowId)

        case let .tabs(sessionId, tabs):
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

        case let .error(sessionId, msg):
            logger.error("Client #\(clientId) error (session=\(sessionId ?? -1)): \(msg, privacy: .public)")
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
                return self.registry.hasTargetClient(
                    forBrowserPid: frontmost?.pid,
                    bundleId: frontmost?.bundleId
                )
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
        if eventTap.start(forPid: browserPid) {
            logger.info("Startup: eventTap started (browserPid=\(browserPid ?? -1))")
            return
        }

        let trusted = Permissions.isAccessibilityTrusted(prompt: true)
        logger.info("Startup: eventTap failed, axTrusted=\(trusted), browserPid=\(browserPid ?? -1)")
        onboarding.show { [weak self] in
            self?.tryStartEventTap()
        }
        startAccessibilityRetryTimer()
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
            onboarding.close()
        }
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
                let targetId = registry.targetClientId(
                    forBrowserPid: frontmost?.pid,
                    bundleId: frontmost?.bundleId
                )
                stateLock.withLock {
                    activeTargetClientId = targetId
                }
                hotKeySuppressor.suppressCtrlArrows()
                overlayController.resetForNewSession()
                startWatchdog()
                if let targetId {
                    ipcServer.send(.begin(sessionId: sessionId), to: targetId)
                }

            case let .sendCommit(sessionId, presses):
                hotKeySuppressor.restore()
                cancelScheduledOverlay()
                stopWatchdog()
                let (savedId, frontmost) = stateLock.withLock { () -> (Int?, FrontmostBrowser?) in
                    let id = activeTargetClientId
                    activeTargetClientId = nil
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
                    }
                }
                overlayController.hide()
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
