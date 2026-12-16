import Carbon.HIToolbox
import CoreGraphics
import Foundation
import MRUTabsCore
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "eventtap")

public final class EventTapController {
    public struct Callbacks {
        public var isBraveFrontmost: () -> Bool
        public var hasTargetClient: () -> Bool
        public var handleEvent: (InputEvent) -> (Decision, [Action])
        public var dispatchActions: ([Action]) -> Void
        public var isSessionActive: () -> Bool

        public init(
            isBraveFrontmost: @escaping () -> Bool,
            hasTargetClient: @escaping () -> Bool,
            handleEvent: @escaping (InputEvent) -> (Decision, [Action]),
            dispatchActions: @escaping ([Action]) -> Void,
            isSessionActive: @escaping () -> Bool
        ) {
            self.isBraveFrontmost = isBraveFrontmost
            self.hasTargetClient = hasTargetClient
            self.handleEvent = handleEvent
            self.dispatchActions = dispatchActions
            self.isSessionActive = isSessionActive
        }
    }

    private let callbacks: Callbacks
    private let lock = OSAllocatedUnfairLock()
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var swallowedKeyCodes: Set<Int64> = []
    private var lastCtrlDown: Bool = false

    public var isRunning: Bool {
        lock.withLock { tapPort != nil }
    }

    public init(callbacks: Callbacks) {
        self.callbacks = callbacks
    }

    deinit {
        stop()
    }

    /// Attempts to start the CGEventTap on a dedicated CFRunLoop thread.
    /// Returns `true` if the tap was created successfully, `false` if Accessibility permission is missing.
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }

        let eventMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: userInfo
        ) else {
            logger.warning("CGEvent.tapCreate failed (Accessibility permission likely not granted yet)")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        lock.withLock {
            self.tapPort = port
            self.runLoopSource = source
            self.swallowedKeyCodes.removeAll()
            self.lastCtrlDown = CGEventSource.flagsState(.combinedSessionState).contains(.maskControl)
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
            readySem.signal()
            CFRunLoopRun()
        }
        thread.name = "com.mrutabs.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = readySem.wait(timeout: .now() + 2.0)

        logger.info("CGEventTap started on dedicated run loop")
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
            swallowedKeyCodes.removeAll()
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
            let ctrlNow = event.flags.contains(.maskControl)
            let wasCtrlDown = lock.withLock { () -> Bool in
                let prev = lastCtrlDown
                lastCtrlDown = ctrlNow
                return prev
            }
            // NEVER swallow flagsChanged
            if !ctrlNow && (wasCtrlDown || callbacks.isSessionActive()) {
                let (_, actions) = callbacks.handleEvent(.ctrlReleased)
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
                input = .tabDown(
                    shift: shift,
                    ctrlOnly: ctrlOnly,
                    braveFrontmost: callbacks.isBraveFrontmost(),
                    hasTargetClient: callbacks.hasTargetClient()
                )
            } else if keyCode == Int64(kVK_Escape) {
                if !callbacks.isSessionActive() {
                    return Unmanaged.passUnretained(event)
                }
                input = .escDown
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
