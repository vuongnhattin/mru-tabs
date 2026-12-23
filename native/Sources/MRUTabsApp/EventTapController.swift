import Carbon.HIToolbox
import CoreGraphics
import Foundation
import MRUTabsCore
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "eventtap")

public final class EventTapController {
    public struct Callbacks {
        public var isBrowserFrontmost: () -> Bool
        public var hasTargetClient: () -> Bool
        public var handleEvent: (InputEvent) -> (Decision, [Action])
        public var dispatchActions: ([Action]) -> Void
        public var isSessionActive: () -> Bool
        public var isOutsideVisibleOverlay: (CGPoint) -> Bool

        public init(
            isBrowserFrontmost: @escaping () -> Bool,
            hasTargetClient: @escaping () -> Bool,
            handleEvent: @escaping (InputEvent) -> (Decision, [Action]),
            dispatchActions: @escaping ([Action]) -> Void,
            isSessionActive: @escaping () -> Bool,
            isOutsideVisibleOverlay: @escaping (CGPoint) -> Bool = { _ in false }
        ) {
            self.isBrowserFrontmost = isBrowserFrontmost
            self.hasTargetClient = hasTargetClient
            self.handleEvent = handleEvent
            self.dispatchActions = dispatchActions
            self.isSessionActive = isSessionActive
            self.isOutsideVisibleOverlay = isOutsideVisibleOverlay
        }
    }

    private let callbacks: Callbacks
    private let lock = OSAllocatedUnfairLock()
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var attachedPid: pid_t?
    private var swallowedKeyCodes: Set<Int64> = []
    private var swallowedLeftMouseDown: Bool = false
    private var swallowedRightMouseDown: Bool = false
    private var lastCtrlDown: Bool = false
    private var lastShiftDown: Bool = false

    public var isRunning: Bool {
        lock.withLock { tapPort != nil }
    }

    public var currentTargetPid: pid_t? {
        lock.withLock { attachedPid }
    }

    public init(callbacks: Callbacks) {
        self.callbacks = callbacks
    }

    deinit {
        stop()
    }

    /// Attaches a per-PID CGEventTap directly to the frontmost supported browser's process.
    /// On macOS 27.3+, per-app control ("System & App Protection Override") routes browser
    /// keyboard events only through a PID-targeted event tap.
    @discardableResult
    public func start(forPid pid: pid_t? = nil) -> Bool {
        guard let pid else {
            return false
        }
        if isRunning, currentTargetPid == pid {
            return true
        }
        if isRunning {
            stop()
        }

        let eventMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let port = CGEvent.tapCreateForPid(
            pid: pid,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: userInfo
        ) else {
            logger.warning("CGEvent.tapCreateForPid(\(pid)) returned nil")
            return false
        }

        let modeDesc = "pid(\(pid))"
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        lock.withLock {
            self.tapPort = port
            self.runLoopSource = source
            self.attachedPid = pid
            self.swallowedKeyCodes.removeAll()
            self.swallowedLeftMouseDown = false
            self.swallowedRightMouseDown = false
            let initialFlags = CGEventSource.flagsState(.combinedSessionState)
            self.lastCtrlDown = initialFlags.contains(.maskControl)
            self.lastShiftDown = initialFlags.contains(.maskShift)
        }

        let readySem = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else {
                readySem.signal()
                return
            }
            let rl = CFRunLoopGetCurrent()
            self.lock.withLock {
                self.tapRunLoop = rl
            }
            if let src = source {
                CFRunLoopAddSource(rl, src, .commonModes)
            }
            CGEvent.tapEnable(tap: port, enable: true)
            let enabled = CGEvent.tapIsEnabled(tap: port)
            logger.info("CGEventTap started [\(modeDesc, privacy: .public)] enabled=\(enabled)")
            readySem.signal()
            CFRunLoopRun()
        }
        thread.name = "com.mrutabs.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = readySem.wait(timeout: .now() + 2.0)

        return true
    }

    public func stop() {
        let (port, source, rl) = lock.withLock { () -> (CFMachPort?, CFRunLoopSource?, CFRunLoop?) in
            let p = tapPort
            let s = runLoopSource
            let r = tapRunLoop
            tapPort = nil
            runLoopSource = nil
            tapRunLoop = nil
            attachedPid = nil
            swallowedKeyCodes.removeAll()
            swallowedLeftMouseDown = false
            swallowedRightMouseDown = false
            return (p, s, r)
        }

        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let rl {
            if let source {
                CFRunLoopRemoveSource(rl, source, .commonModes)
            }
            CFRunLoopStop(rl)
        }
    }

    fileprivate func processEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            logger.warning("Event tap disabled (\(type.rawValue)); re-enabling")
            if let port = lock.withLock({ self.tapPort }) {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .flagsChanged:
            let flags = event.flags
            let ctrlNow = flags.contains(.maskControl)
            let shiftNow = flags.contains(.maskShift)
            let (wasCtrlDown, wasShiftDown) = lock.withLock { () -> (Bool, Bool) in
                let prevCtrl = lastCtrlDown
                let prevShift = lastShiftDown
                lastCtrlDown = ctrlNow
                lastShiftDown = shiftNow
                return (prevCtrl, prevShift)
            }
            // NEVER swallow flagsChanged
            if !ctrlNow && (wasCtrlDown || callbacks.isSessionActive()) {
                let (_, actions) = callbacks.handleEvent(.ctrlReleased)
                if !actions.isEmpty {
                    callbacks.dispatchActions(actions)
                }
            } else if ctrlNow
                && !wasShiftDown
                && shiftNow
                && !flags.contains(.maskCommand)
                && !flags.contains(.maskAlternate)
                && callbacks.isSessionActive() {
                let (_, actions) = callbacks.handleEvent(.shiftDown)
                if !actions.isEmpty {
                    callbacks.dispatchActions(actions)
                }
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let shift = flags.contains(.maskShift)
            let ctrlOnly = flags.contains(.maskControl)
                && !flags.contains(.maskCommand)
                && !flags.contains(.maskAlternate)

            let input: InputEvent
            if keyCode == Int64(kVK_Tab) {
                let browserFrontmost = callbacks.isBrowserFrontmost()
                let hasClient = callbacks.hasTargetClient()
                input = .tabDown(
                    shift: shift,
                    ctrlOnly: ctrlOnly,
                    browserFrontmost: browserFrontmost,
                    hasTargetClient: hasClient
                )
                let (decision, actions) = callbacks.handleEvent(input)
                logger.debug("Tab keyDown: ctrlOnly=\(ctrlOnly) shift=\(shift) browser=\(browserFrontmost) hasClient=\(hasClient) decision=\(String(describing: decision), privacy: .public)")
                if !actions.isEmpty {
                    callbacks.dispatchActions(actions)
                }
                if decision == .swallow {
                    lock.withLock {
                        _ = swallowedKeyCodes.insert(keyCode)
                    }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            } else if keyCode == Int64(kVK_Escape) {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = .escDown
            } else if keyCode == Int64(kVK_DownArrow) {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = ctrlOnly ? .arrowDown : .otherKeyDown
            } else if keyCode == Int64(kVK_UpArrow) {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = ctrlOnly ? .arrowUp : .otherKeyDown
            } else if keyCode == Int64(kVK_Return) || keyCode == Int64(kVK_ANSI_KeypadEnter) {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = ctrlOnly ? .enterDown : .otherKeyDown
            } else if keyCode == Int64(kVK_ANSI_W) {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = ctrlOnly ? .closeSelectedTab : .otherKeyDown
            } else {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = .otherKeyDown
            }

            let (decision, actions) = callbacks.handleEvent(input)
            if !actions.isEmpty {
                callbacks.dispatchActions(actions)
            }

            if decision == .swallow {
                lock.withLock {
                    _ = swallowedKeyCodes.insert(keyCode)
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let wasSwallowed = lock.withLock {
                swallowedKeyCodes.remove(keyCode) != nil
            }
            if keyCode == Int64(kVK_Tab) {
                let (decision, actions) = callbacks.handleEvent(.tabUp)
                if !actions.isEmpty {
                    callbacks.dispatchActions(actions)
                }
                if decision == .swallow || wasSwallowed {
                    return nil
                }
            } else if wasSwallowed {
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown:
            guard event.flags.contains(.maskControl),
                  callbacks.isSessionActive(),
                  callbacks.isOutsideVisibleOverlay(event.location) else {
                return Unmanaged.passUnretained(event)
            }
            let (decision, actions) = callbacks.handleEvent(.outsideOverlayClicked)
            if !actions.isEmpty {
                callbacks.dispatchActions(actions)
            }
            if decision == .swallow {
                lock.withLock {
                    if type == .leftMouseDown {
                        swallowedLeftMouseDown = true
                    } else {
                        swallowedRightMouseDown = true
                    }
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            let wasSwallowed = lock.withLock { () -> Bool in
                let prev = swallowedLeftMouseDown
                swallowedLeftMouseDown = false
                return prev
            }
            return wasSwallowed ? nil : Unmanaged.passUnretained(event)

        case .rightMouseUp:
            let wasSwallowed = lock.withLock { () -> Bool in
                let prev = swallowedRightMouseDown
                swallowedRightMouseDown = false
                return prev
            }
            return wasSwallowed ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let controller = Unmanaged<EventTapController>.fromOpaque(userInfo).takeUnretainedValue()
    return controller.processEvent(proxy: proxy, type: type, event: event)
}
