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
    private let ipcServer = IPCServer()
    private let onboarding = OnboardingWindowController()
    private let hotKeySuppressor = SymbolicHotKeySuppressor()

    private let stateLock = OSAllocatedUnfairLock()
    private var session: SwitcherSession
    private var isBraveFrontmost: Bool = false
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
            clientsTitle = "Clients: 0 (no Brave profile connected)"
        } else if let focusedId = summary.focusedClientId {
            clientsTitle = "Clients: \(summary.totalClients) (focused: profile #\(focusedId))"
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

        // Open Brave Extensions Page
        let extItem = NSMenuItem(
            title: "Open Brave Extensions Page",
            action: #selector(openBraveExtensions),
            keyEquivalent: ""
        )
        extItem.target = self
        statusMenu.addItem(extItem)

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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Brave Browser", "brave://extensions"]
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

    private func runningBravePid() -> pid_t? {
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
        let nowBrave = targetIds.contains(bundleId)
        logger.debug("Frontmost app: \(bundleId, privacy: .public) (isBrave=\(nowBrave))")

        let wasBrave = stateLock.withLock { () -> Bool in
            let prev = isBraveFrontmost
            isBraveFrontmost = nowBrave
            return prev
        }

        if nowBrave, let pid = app?.processIdentifier, let tap = eventTap {
            if !tap.isRunning || tap.currentTargetPid != pid {
                _ = tap.start(forPid: pid)
            }
        }

        if wasBrave && !nowBrave {
            handleEventAndDispatch(.frontmostChangedAwayFromBrave)
        }
    }

    // MARK: - IPC Server

    private func setupIPC() {
        ipcServer.onConnect = { [weak self] clientId in
            self?.registry.register(clientId: clientId)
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
            isBraveFrontmost: { [weak self] in
                guard let self else { return false }
                return self.stateLock.withLock { self.isBraveFrontmost }
            },
            hasTargetClient: { [weak self] in
                self?.registry.hasTargetClient ?? false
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

        let bravePid = runningBravePid()
        if eventTap.start(forPid: bravePid) {
            logger.info("Startup: eventTap started (bravePid=\(bravePid ?? -1))")
            return
        }

        let trusted = Permissions.isAccessibilityTrusted(prompt: true)
        logger.info("Startup: eventTap failed, axTrusted=\(trusted), bravePid=\(bravePid ?? -1)")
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
        if eventTap.start(forPid: runningBravePid()) {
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
                let targetId = registry.targetClientId()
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
                let targetId = stateLock.withLock { () -> Int? in
                    let id = activeTargetClientId
                    activeTargetClientId = nil
                    return id
                } ?? registry.targetClientId()
                if let targetId {
                    ipcServer.send(.commit(sessionId: sessionId, presses: presses), to: targetId)
                }

            case let .sendCloseTab(sessionId, tabId):
                let targetId = stateLock.withLock { activeTargetClientId } ?? registry.targetClientId()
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
