import Foundation

public enum InputEvent: Equatable, Sendable {
    case tabDown(shift: Bool, ctrlOnly: Bool, braveFrontmost: Bool, hasTargetClient: Bool)
    case tabUp
    case escDown
    case otherKeyDown
    case ctrlReleased
    case frontmostChangedAwayFromBrave
    case targetClientDisconnected
    case tabsReceived(sessionId: Int, count: Int)
    case overlayRowClicked(Int)
    case showDelayElapsed(sessionId: Int)
}

public enum Decision: Equatable, Sendable {
    case pass
    case swallow
}

public enum Action: Equatable, Sendable {
    case sendBegin(sessionId: Int)
    case sendCommit(sessionId: Int, presses: Int)
    case sendCancel(sessionId: Int)
    case scheduleShowOverlay(sessionId: Int, after: TimeInterval)
    case showOverlay
    case updateSelection(index: Int?)
    case hideOverlay
}

public enum SwitcherState: Equatable, Sendable {
    case idle
    case active(sessionId: Int, presses: Int, tabCount: Int?, overlayVisible: Bool)
}

/// Pure, synchronous state machine for the Ctrl+Tab MRU switcher.
public struct SwitcherSession: Sendable {
    public private(set) var state: SwitcherState = .idle
    public var overlayDelay: TimeInterval
    private var nextSessionId: Int = 0
    private var swallowedTabDown: Bool = false

    public init(overlayDelay: TimeInterval = 0.150) {
        self.overlayDelay = overlayDelay
    }

    public var isActive: Bool {
        if case .active = state { return true }
        return false
    }

    public var activeSessionId: Int? {
        if case let .active(sessionId, _, _, _) = state { return sessionId }
        return nil
    }

    public mutating func handle(_ event: InputEvent) -> (Decision, [Action]) {
        switch (state, event) {
        // MARK: - Idle state
        case let (.idle, .tabDown(shift, ctrlOnly, braveFrontmost, hasTargetClient)):
            guard ctrlOnly && braveFrontmost && hasTargetClient else {
                // Fail open: never swallow Ctrl+Tab when not ready
                return (.pass, [])
            }
            nextSessionId += 1
            let sessionId = nextSessionId
            let initialPresses = shift ? -1 : 1
            swallowedTabDown = true

            if overlayDelay <= 0 {
                state = .active(
                    sessionId: sessionId,
                    presses: initialPresses,
                    tabCount: nil,
                    overlayVisible: true
                )
                return (.swallow, [.sendBegin(sessionId: sessionId), .showOverlay])
            } else {
                state = .active(
                    sessionId: sessionId,
                    presses: initialPresses,
                    tabCount: nil,
                    overlayVisible: false
                )
                return (
                    .swallow,
                    [
                        .sendBegin(sessionId: sessionId),
                        .scheduleShowOverlay(sessionId: sessionId, after: overlayDelay)
                    ]
                )
            }

        case (.idle, .tabUp):
            if swallowedTabDown {
                swallowedTabDown = false
                return (.swallow, [])
            }
            return (.pass, [])

        case (.idle, _):
            return (.pass, [])

        // MARK: - Active state
        case let (.active(sessionId, presses, tabCount, overlayVisible), .tabDown(shift, _, _, _)):
            let nextPresses = presses + (shift ? -1 : 1)
            swallowedTabDown = true
            state = .active(
                sessionId: sessionId,
                presses: nextPresses,
                tabCount: tabCount,
                overlayVisible: overlayVisible
            )
            let idx = tabCount.flatMap { MRUIndex.resolve(presses: nextPresses, count: $0) }
            return (.swallow, [.updateSelection(index: idx)])

        case (.active, .tabUp):
            if swallowedTabDown {
                swallowedTabDown = false
                return (.swallow, [])
            }
            return (.pass, [])

        case let (.active(sessionId, _, _, _), .escDown):
            state = .idle
            return (.swallow, [.sendCancel(sessionId: sessionId), .hideOverlay])

        case let (.active(sessionId, presses, _, _), .ctrlReleased):
            state = .idle
            // Never swallow flagsChanged
            return (.pass, [.sendCommit(sessionId: sessionId, presses: presses), .hideOverlay])

        case let (.active(sessionId, _, _, _), .otherKeyDown):
            state = .idle
            return (.pass, [.sendCancel(sessionId: sessionId), .hideOverlay])

        case let (.active(sessionId, _, _, _), .frontmostChangedAwayFromBrave),
             let (.active(sessionId, _, _, _), .targetClientDisconnected):
            state = .idle
            return (.pass, [.sendCancel(sessionId: sessionId), .hideOverlay])

        case let (.active(sessionId, presses, tabCount, overlayVisible), .showDelayElapsed(id)):
            guard id == sessionId, !overlayVisible else {
                return (.pass, [])
            }
            // Don't show an empty or single-tab overlay
            if let count = tabCount, count < 2 {
                return (.pass, [])
            }
            state = .active(
                sessionId: sessionId,
                presses: presses,
                tabCount: tabCount,
                overlayVisible: true
            )
            return (.pass, [.showOverlay])

        case let (.active(sessionId, presses, _, overlayVisible), .tabsReceived(id, count)):
            guard id == sessionId else {
                return (.pass, [])
            }
            if count < 2 {
                state = .active(
                    sessionId: sessionId,
                    presses: presses,
                    tabCount: count,
                    overlayVisible: false
                )
                return (.pass, overlayVisible ? [.hideOverlay] : [])
            }
            state = .active(
                sessionId: sessionId,
                presses: presses,
                tabCount: count,
                overlayVisible: overlayVisible
            )
            let idx = MRUIndex.resolve(presses: presses, count: count)
            return (.pass, [.updateSelection(index: idx)])

        case let (.active(sessionId, _, _, _), .overlayRowClicked(index)):
            state = .idle
            return (.pass, [.sendCommit(sessionId: sessionId, presses: index), .hideOverlay])
        }
    }
}
