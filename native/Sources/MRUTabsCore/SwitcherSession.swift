import Foundation

public enum InputEvent: Equatable, Sendable {
    case tabDown(shift: Bool, ctrlOnly: Bool, browserFrontmost: Bool, hasTargetClient: Bool)
    case tabUp
    case arrowDown
    case arrowUp
    case shiftDown
    case enterDown
    case closeSelectedTab
    case escDown
    case otherKeyDown
    case ctrlReleased
    case frontmostChangedAwayFromBrowser
    case targetClientDisconnected
    case tabsReceived(sessionId: Int, tabIds: [Int])
    case overlayRowClicked(Int)
    case overlayCloseClicked(tabId: Int)
    case outsideOverlayClicked
    case showDelayElapsed(sessionId: Int)
}

public enum Decision: Equatable, Sendable {
    case pass
    case swallow
}

public enum Action: Equatable, Sendable {
    case sendBegin(sessionId: Int)
    case sendCommit(sessionId: Int, presses: Int)
    case sendCloseTab(sessionId: Int, tabId: Int)
    case sendCancel(sessionId: Int)
    case scheduleShowOverlay(sessionId: Int, after: TimeInterval)
    case showOverlay
    case updateSelection(index: Int?)
    case removeTab(tabId: Int, newSelectedIndex: Int?)
    case hideOverlay
}

public enum SwitcherState: Equatable, Sendable {
    case idle
    case active(sessionId: Int, presses: Int, tabIds: [Int]?, overlayVisible: Bool)
}

/// Pure, synchronous state machine for the Ctrl+Tab MRU switcher.
public struct SwitcherSession: Sendable {
    public private(set) var state: SwitcherState = .idle
    public var overlayDelay: TimeInterval
    private var nextSessionId: Int = 0
    private var swallowedTabDown: Bool = false

    public init(overlayDelay: TimeInterval = 0.100) {
        self.overlayDelay = overlayDelay
    }

    public var isActive: Bool {
        if case .active = state { return true }
        return false
    }

    public var isOverlayVisible: Bool {
        if case let .active(_, _, _, overlayVisible) = state {
            return overlayVisible
        }
        return false
    }

    public var activeSessionId: Int? {
        if case let .active(sessionId, _, _, _) = state { return sessionId }
        return nil
    }

    public mutating func handle(_ event: InputEvent) -> (Decision, [Action]) {
        switch (state, event) {
        // MARK: - Idle state
        case let (.idle, .tabDown(shift, ctrlOnly, browserFrontmost, hasTargetClient)):
            guard ctrlOnly && browserFrontmost && hasTargetClient else {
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
                    tabIds: nil,
                    overlayVisible: true
                )
                return (.swallow, [.sendBegin(sessionId: sessionId), .showOverlay])
            } else {
                state = .active(
                    sessionId: sessionId,
                    presses: initialPresses,
                    tabIds: nil,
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
        case let (.active(sessionId, presses, tabIds, overlayVisible), .tabDown(shift, _, _, _)):
            let nextPresses = presses + (shift ? -1 : 1)
            swallowedTabDown = true
            state = .active(
                sessionId: sessionId,
                presses: nextPresses,
                tabIds: tabIds,
                overlayVisible: overlayVisible
            )
            let idx = tabIds.flatMap { MRUIndex.resolve(presses: nextPresses, count: $0.count) }
            return (.swallow, [.updateSelection(index: idx)])

        case (.active, .tabUp):
            if swallowedTabDown {
                swallowedTabDown = false
                return (.swallow, [])
            }
            return (.pass, [])

        case (.active, .arrowDown):
            return stepSelection(by: 1, decision: .swallow)

        case (.active, .arrowUp):
            return stepSelection(by: -1, decision: .swallow)

        case (.active, .shiftDown):
            return stepSelection(by: -1, decision: .pass)

        case let (.active(sessionId, presses, _, _), .enterDown):
            state = .idle
            return (.swallow, [.sendCommit(sessionId: sessionId, presses: presses), .hideOverlay])

        case let (.active(sessionId, presses, tabIds, overlayVisible), .closeSelectedTab):
            guard let currentTabIds = tabIds,
                  let idx = MRUIndex.resolve(presses: presses, count: currentTabIds.count) else {
                return (.swallow, [])
            }
            let closedTabId = currentTabIds[idx]
            var remaining = currentTabIds
            remaining.remove(at: idx)
            if remaining.isEmpty {
                state = .idle
                return (
                    .swallow,
                    [
                        .sendCloseTab(sessionId: sessionId, tabId: closedTabId),
                        .removeTab(tabId: closedTabId, newSelectedIndex: nil),
                        .hideOverlay
                    ]
                )
            }
            let nextIdx = min(idx, remaining.count - 1)
            state = .active(
                sessionId: sessionId,
                presses: nextIdx,
                tabIds: remaining,
                overlayVisible: overlayVisible
            )
            return (
                .swallow,
                [
                    .sendCloseTab(sessionId: sessionId, tabId: closedTabId),
                    .removeTab(tabId: closedTabId, newSelectedIndex: nextIdx)
                ]
            )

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

        case let (.active(sessionId, _, _, _), .frontmostChangedAwayFromBrowser),
             let (.active(sessionId, _, _, _), .targetClientDisconnected):
            state = .idle
            return (.pass, [.sendCancel(sessionId: sessionId), .hideOverlay])

        case let (.active(sessionId, presses, tabIds, overlayVisible), .showDelayElapsed(id)):
            guard id == sessionId, !overlayVisible else {
                return (.pass, [])
            }
            // Don't show an empty or single-tab overlay
            if let ids = tabIds, ids.count < 2 {
                return (.pass, [])
            }
            state = .active(
                sessionId: sessionId,
                presses: presses,
                tabIds: tabIds,
                overlayVisible: true
            )
            return (.pass, [.showOverlay])

        case let (.active(sessionId, presses, _, overlayVisible), .tabsReceived(id, ids)):
            guard id == sessionId else {
                return (.pass, [])
            }
            if ids.count < 2 {
                state = .active(
                    sessionId: sessionId,
                    presses: presses,
                    tabIds: ids,
                    overlayVisible: false
                )
                return (.pass, overlayVisible ? [.hideOverlay] : [])
            }
            state = .active(
                sessionId: sessionId,
                presses: presses,
                tabIds: ids,
                overlayVisible: overlayVisible
            )
            let idx = MRUIndex.resolve(presses: presses, count: ids.count)
            return (.pass, [.updateSelection(index: idx)])

        case let (.active(sessionId, _, _, _), .overlayRowClicked(index)):
            state = .idle
            return (.pass, [.sendCommit(sessionId: sessionId, presses: index), .hideOverlay])

        case let (.active(sessionId, _, _, overlayVisible), .outsideOverlayClicked):
            guard overlayVisible else {
                return (.pass, [])
            }
            state = .idle
            return (.swallow, [.sendCancel(sessionId: sessionId), .hideOverlay])

        case let (.active(sessionId, presses, tabIds, overlayVisible), .overlayCloseClicked(tabId)):
            guard let currentTabIds = tabIds,
                  let closedIdx = currentTabIds.firstIndex(of: tabId) else {
                return (.pass, [])
            }
            let currentSelectedIdx = MRUIndex.resolve(presses: presses, count: currentTabIds.count) ?? 0
            var remaining = currentTabIds
            remaining.remove(at: closedIdx)
            if remaining.isEmpty {
                state = .idle
                return (
                    .pass,
                    [
                        .sendCloseTab(sessionId: sessionId, tabId: tabId),
                        .removeTab(tabId: tabId, newSelectedIndex: nil),
                        .hideOverlay
                    ]
                )
            }
            let nextIdx: Int
            if closedIdx < currentSelectedIdx {
                nextIdx = currentSelectedIdx - 1
            } else if closedIdx == currentSelectedIdx {
                nextIdx = min(currentSelectedIdx, remaining.count - 1)
            } else {
                nextIdx = currentSelectedIdx
            }
            state = .active(
                sessionId: sessionId,
                presses: nextIdx,
                tabIds: remaining,
                overlayVisible: overlayVisible
            )
            return (
                .pass,
                [
                    .sendCloseTab(sessionId: sessionId, tabId: tabId),
                    .removeTab(tabId: tabId, newSelectedIndex: nextIdx)
                ]
            )
        }
    }

    private mutating func stepSelection(by delta: Int, decision: Decision) -> (Decision, [Action]) {
        guard case let .active(sessionId, presses, tabIds, overlayVisible) = state else {
            return (decision, [])
        }
        let nextPresses = presses + delta
        state = .active(
            sessionId: sessionId,
            presses: nextPresses,
            tabIds: tabIds,
            overlayVisible: overlayVisible
        )
        let idx = tabIds.flatMap { MRUIndex.resolve(presses: nextPresses, count: $0.count) }
        return (decision, [.updateSelection(index: idx)])
    }
}
