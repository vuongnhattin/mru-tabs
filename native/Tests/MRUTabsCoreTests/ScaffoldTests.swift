import XCTest
@testable import MRUTabsCore

final class SwitcherSessionTests: XCTestCase {
    func testFailOpenWhenConditionsNotMet() {
        var session = SwitcherSession()

        let (d1, a1) = session.handle(.tabDown(shift: false, ctrlOnly: false, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d1, .pass)
        XCTAssertTrue(a1.isEmpty)

        let (d2, a2) = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: false, hasTargetClient: true))
        XCTAssertEqual(d2, .pass)
        XCTAssertTrue(a2.isEmpty)

        let (d3, a3) = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: false))
        XCTAssertEqual(d3, .pass)
        XCTAssertTrue(a3.isEmpty)

        XCTAssertEqual(session.state, .idle)
    }

    func testQuickTapCommitsBeforeTabsArriveWithoutShowingOverlay() {
        var session = SwitcherSession(overlayDelay: 0.15)

        let (d1, a1) = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d1, .swallow)
        XCTAssertEqual(a1, [.sendBegin(sessionId: 1), .scheduleShowOverlay(sessionId: 1, after: 0.15)])

        let (d2, a2) = session.handle(.tabUp)
        XCTAssertEqual(d2, .swallow)
        XCTAssertTrue(a2.isEmpty)

        let (d3, a3) = session.handle(.ctrlReleased)
        XCTAssertEqual(d3, .pass)
        XCTAssertEqual(a3, [.sendCommit(sessionId: 1, presses: 1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)

        // Late showDelayElapsed and tabsReceived are ignored
        let (_, lateShow) = session.handle(.showDelayElapsed(sessionId: 1))
        XCTAssertTrue(lateShow.isEmpty)
        let (_, lateTabs) = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30, 40, 50]))
        XCTAssertTrue(lateTabs.isEmpty)
    }

    func testMultipleTabsAndShiftTabNegativePresses() {
        var session = SwitcherSession(overlayDelay: 0.15)

        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (_, tabsActions) = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30, 40]))
        XCTAssertEqual(tabsActions, [.updateSelection(index: 1)])

        // Press Tab twice more -> presses = 3
        let (d2, a2) = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d2, .swallow)
        XCTAssertEqual(a2, [.updateSelection(index: 2)])

        let (_, a3) = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(a3, [.updateSelection(index: 3)])

        // Shift+Tab steps backward -> presses = 2
        let (_, a4) = session.handle(.tabDown(shift: true, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(a4, [.updateSelection(index: 2)])

        // Shift+Tab 3 more times -> presses = -1 -> mod 4 == 3
        _ = session.handle(.tabDown(shift: true, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        _ = session.handle(.tabDown(shift: true, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (_, aNeg) = session.handle(.tabDown(shift: true, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(aNeg, [.updateSelection(index: 3)])

        let (dCommit, aCommit) = session.handle(.ctrlReleased)
        XCTAssertEqual(dCommit, .pass)
        XCTAssertEqual(aCommit, [.sendCommit(sessionId: 1, presses: -1), .hideOverlay])
    }

    func testStartWithCtrlShiftTab() {
        var session = SwitcherSession(overlayDelay: 0.15)
        let (d1, _) = session.handle(.tabDown(shift: true, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d1, .swallow)

        let (_, aTabs) = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30]))
        XCTAssertEqual(aTabs, [.updateSelection(index: 2)])

        let (_, aCommit) = session.handle(.ctrlReleased)
        XCTAssertEqual(aCommit, [.sendCommit(sessionId: 1, presses: -1), .hideOverlay])
    }

    func testEscAndOtherKeyCancel() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (dEsc, aEsc) = session.handle(.escDown)
        XCTAssertEqual(dEsc, .swallow)
        XCTAssertEqual(aEsc, [.sendCancel(sessionId: 1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)

        // Start session 2, press another key -> cancel and pass key through
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (dOther, aOther) = session.handle(.otherKeyDown)
        XCTAssertEqual(dOther, .pass)
        XCTAssertEqual(aOther, [.sendCancel(sessionId: 2), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }

    func testStaleSessionIdIgnored() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        _ = session.handle(.escDown)

        // Session 2 begins
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (_, a1) = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30, 40, 50]))
        XCTAssertTrue(a1.isEmpty)
        let (_, a2) = session.handle(.showDelayElapsed(sessionId: 1))
        XCTAssertTrue(a2.isEmpty)

        // Matching session 2 works
        let (_, a3) = session.handle(.showDelayElapsed(sessionId: 2))
        XCTAssertEqual(a3, [.showOverlay])
    }

    func testSingleTabDoesNotShowOverlay() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (_, a1) = session.handle(.tabsReceived(sessionId: 1, tabIds: [10]))
        XCTAssertTrue(a1.isEmpty)

        let (_, a2) = session.handle(.showDelayElapsed(sessionId: 1))
        XCTAssertTrue(a2.isEmpty)
    }

    func testOverlayRowClickedCommitsExactIndex() {
        var session = SwitcherSession(overlayDelay: 0)
        let (_, a1) = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(a1, [.sendBegin(sessionId: 1), .showOverlay])

        let (_, a2) = session.handle(.overlayRowClicked(3))
        XCTAssertEqual(a2, [.sendCommit(sessionId: 1, presses: 3), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }

    func testFrontmostChangedCancelsSession() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        let (_, a) = session.handle(.frontmostChangedAwayFromBrowser)
        XCTAssertEqual(a, [.sendCancel(sessionId: 1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }

    func testArrowNavigationAndEnterCommit() {
        var session = SwitcherSession(overlayDelay: 0)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        _ = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30, 40]))

        // Initial selection is index 1 (tab 20)
        let (dDown, aDown) = session.handle(.arrowDown)
        XCTAssertEqual(dDown, .swallow)
        XCTAssertEqual(aDown, [.updateSelection(index: 2)])

        let (dUp, aUp) = session.handle(.arrowUp)
        XCTAssertEqual(dUp, .swallow)
        XCTAssertEqual(aUp, [.updateSelection(index: 1)])

        let (dUp2, aUp2) = session.handle(.arrowUp)
        XCTAssertEqual(dUp2, .swallow)
        XCTAssertEqual(aUp2, [.updateSelection(index: 0)])

        // Wrap around upward to last tab
        let (dUp3, aUp3) = session.handle(.arrowUp)
        XCTAssertEqual(dUp3, .swallow)
        XCTAssertEqual(aUp3, [.updateSelection(index: 3)])

        // Enter commits and swallows, returning to idle
        let (dEnter, aEnter) = session.handle(.enterDown)
        XCTAssertEqual(dEnter, .swallow)
        XCTAssertEqual(aEnter, [.sendCommit(sessionId: 1, presses: -1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)

        // Subsequent Ctrl release is a no-op
        let (dRel, aRel) = session.handle(.ctrlReleased)
        XCTAssertEqual(dRel, .pass)
        XCTAssertTrue(aRel.isEmpty)
    }

    func testCloseSelectedTabWithCtrlW() {
        var session = SwitcherSession(overlayDelay: 0)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))

        // Before tabs arrive, Ctrl+W is swallowed as a no-op
        let (dEarly, aEarly) = session.handle(.closeSelectedTab)
        XCTAssertEqual(dEarly, .swallow)
        XCTAssertTrue(aEarly.isEmpty)

        _ = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30]))

        // Selected index is 1 (tab 20); closing removes 20 and selects index 1 (tab 30)
        let (d1, a1) = session.handle(.closeSelectedTab)
        XCTAssertEqual(d1, .swallow)
        XCTAssertEqual(a1, [.sendCloseTab(sessionId: 1, tabId: 20), .removeTab(tabId: 20, newSelectedIndex: 1)])

        // Closing last tab (tab 30 at index 1) clamps selection to index 0 (tab 10)
        let (d2, a2) = session.handle(.closeSelectedTab)
        XCTAssertEqual(d2, .swallow)
        XCTAssertEqual(a2, [.sendCloseTab(sessionId: 1, tabId: 30), .removeTab(tabId: 30, newSelectedIndex: 0)])

        // Closing final remaining tab (tab 10) hides overlay and ends session
        let (d3, a3) = session.handle(.closeSelectedTab)
        XCTAssertEqual(d3, .swallow)
        XCTAssertEqual(a3, [.sendCloseTab(sessionId: 1, tabId: 10), .removeTab(tabId: 10, newSelectedIndex: nil), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }

    func testOverlayCloseClickedAdjustsSelection() {
        var session = SwitcherSession(overlayDelay: 0)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        _ = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30, 40]))
        // Move to index 2 (tab 30)
        _ = session.handle(.arrowDown)

        // Close tab after selection (tab 40 at index 3): selection stays index 2 (tab 30)
        let (d1, a1) = session.handle(.overlayCloseClicked(tabId: 40))
        XCTAssertEqual(d1, .pass)
        XCTAssertEqual(a1, [.sendCloseTab(sessionId: 1, tabId: 40), .removeTab(tabId: 40, newSelectedIndex: 2)])

        // Close tab before selection (tab 10 at index 0): selection shifts down to index 1 (still tab 30)
        let (d2, a2) = session.handle(.overlayCloseClicked(tabId: 10))
        XCTAssertEqual(d2, .pass)
        XCTAssertEqual(a2, [.sendCloseTab(sessionId: 1, tabId: 10), .removeTab(tabId: 10, newSelectedIndex: 1)])

        // Releasing Ctrl commits index 1 (tab 30)
        let (_, aCommit) = session.handle(.ctrlReleased)
        XCTAssertEqual(aCommit, [.sendCommit(sessionId: 1, presses: 1), .hideOverlay])
    }

    func testShiftPressStepsBackwardWhileSessionActive() {
        var session = SwitcherSession(overlayDelay: 0)

        // Ignored when idle
        let (dIdle, aIdle) = session.handle(.shiftDown)
        XCTAssertEqual(dIdle, .pass)
        XCTAssertTrue(aIdle.isEmpty)
        XCTAssertEqual(session.state, .idle)

        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        _ = session.handle(.tabsReceived(sessionId: 1, tabIds: [10, 20, 30, 40]))
        // Advance to index 2 (tab 30)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))

        // Tap Shift -> steps back to index 1 (tab 20)
        let (d1, a1) = session.handle(.shiftDown)
        XCTAssertEqual(d1, .pass)
        XCTAssertEqual(a1, [.updateSelection(index: 1)])

        // Tap Shift -> index 0 (tab 10)
        let (_, a2) = session.handle(.shiftDown)
        XCTAssertEqual(a2, [.updateSelection(index: 0)])

        // Tap Shift -> wraps around to index 3 (tab 40)
        let (_, a3) = session.handle(.shiftDown)
        XCTAssertEqual(a3, [.updateSelection(index: 3)])

        let (_, aCommit) = session.handle(.ctrlReleased)
        XCTAssertEqual(aCommit, [.sendCommit(sessionId: 1, presses: -1), .hideOverlay])
    }

    func testOutsideOverlayClickCancelsOnlyWhenOverlayVisible() {
        var session = SwitcherSession(overlayDelay: 0.15)

        // Ignored when idle
        let (dIdle, aIdle) = session.handle(.outsideOverlayClicked)
        XCTAssertEqual(dIdle, .pass)
        XCTAssertTrue(aIdle.isEmpty)

        // Active but overlay not yet visible -> pass and stay active
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, browserFrontmost: true, hasTargetClient: true))
        XCTAssertFalse(session.isOverlayVisible)
        let (dHidden, aHidden) = session.handle(.outsideOverlayClicked)
        XCTAssertEqual(dHidden, .pass)
        XCTAssertTrue(aHidden.isEmpty)
        XCTAssertTrue(session.isActive)

        // Once overlay becomes visible -> swallow, cancel, hide, and return to idle
        let (_, aShow) = session.handle(.showDelayElapsed(sessionId: 1))
        XCTAssertEqual(aShow, [.showOverlay])
        XCTAssertTrue(session.isOverlayVisible)

        let (dOutside, aOutside) = session.handle(.outsideOverlayClicked)
        XCTAssertEqual(dOutside, .swallow)
        XCTAssertEqual(aOutside, [.sendCancel(sessionId: 1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
        XCTAssertFalse(session.isOverlayVisible)

        // Releasing Ctrl afterward does not commit
        let (dRel, aRel) = session.handle(.ctrlReleased)
        XCTAssertEqual(dRel, .pass)
        XCTAssertTrue(aRel.isEmpty)
    }
}

final class ClientRegistryTests: XCTestCase {
    func testRoutesToActiveBrowserAndNeverCrossRoutes() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 100, browserBundleId: "com.brave.Browser")
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: true, windowId: 10)

        // Chrome is frontmost without extension installed: must NOT route to Brave
        XCTAssertFalse(registry.hasTargetClient(forBrowserPid: 200, bundleId: "com.google.Chrome"))
        XCTAssertNil(registry.targetClientId(forBrowserPid: 200, bundleId: "com.google.Chrome"))

        // Brave is frontmost: routes to Brave
        XCTAssertEqual(registry.targetClientId(forBrowserPid: 100, bundleId: "com.brave.Browser"), 1)

        // Now Chrome connects too
        registry.register(clientId: 2, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.handleHello(clientId: 2, extVersion: "0.1.0", focused: false, windowId: nil)

        // Even if Chrome temporarily reports focused=false while Brave still reports focused=true,
        // routing for Chrome picks Chrome's client (#2), not Brave's (#1).
        XCTAssertEqual(registry.targetClientId(forBrowserPid: 200, bundleId: "com.google.Chrome"), 2)
    }

    func testMultiProfileRoutingWithinSameBrowser() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.register(clientId: 2, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: true, windowId: 1)
        registry.handleHello(clientId: 2, extVersion: "0.1.0", focused: false, windowId: nil)

        XCTAssertEqual(registry.targetClientId(forBrowserPid: 200, bundleId: "com.google.Chrome"), 1)

        registry.handleFocus(clientId: 1, focused: false, windowId: nil)
        registry.handleFocus(clientId: 2, focused: true, windowId: 2)
        XCTAssertEqual(registry.targetClientId(forBrowserPid: 200, bundleId: "com.google.Chrome"), 2)

        // Transient WINDOW_ID_NONE drops focused to false: falls back to most recently focused in Chrome
        registry.handleFocus(clientId: 2, focused: false, windowId: nil)
        XCTAssertEqual(registry.targetClientId(forBrowserPid: 200, bundleId: "com.google.Chrome"), 2)
        XCTAssertEqual(Set(registry.targetClientIds(forBrowserPid: 200, bundleId: "com.google.Chrome")), [1, 2])
    }

    func testTargetClientIdsBroadcastsWhenNoneFocusedAndPrefersHello() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.register(clientId: 2, browserPid: 200, browserBundleId: "com.google.Chrome")

        // Neither has hello or focus yet: both candidates returned
        XCTAssertEqual(Set(registry.targetClientIds(forBrowserPid: 200, bundleId: "com.google.Chrome")), [1, 2])

        // Client 1 receives hello (even unfocused): ordered before client 2
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: false, windowId: nil)
        XCTAssertEqual(registry.targetClientIds(forBrowserPid: 200, bundleId: "com.google.Chrome"), [1, 2])

        // Once client 2 is focused, only client 2 is targeted
        registry.handleFocus(clientId: 2, focused: true, windowId: 5)
        XCTAssertEqual(registry.targetClientIds(forBrowserPid: 200, bundleId: "com.google.Chrome"), [2])
    }

    func testTargetClientIdsBroadcastsWhenBothHellosReportFocused() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.register(clientId: 2, browserPid: 200, browserBundleId: "com.google.Chrome")

        // Both profiles report focused=true during startup hello
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: true, windowId: 10)
        registry.handleHello(clientId: 2, extVersion: "0.1.0", focused: true, windowId: 10)

        // Must broadcast to both rather than guessing only client 2
        XCTAssertEqual(Set(registry.targetClientIds(forBrowserPid: 200, bundleId: "com.google.Chrome")), [1, 2])

        // Explicit focus on client 1 narrows down to [1]
        registry.handleFocus(clientId: 1, focused: true, windowId: 10)
        XCTAssertEqual(registry.targetClientIds(forBrowserPid: 200, bundleId: "com.google.Chrome"), [1])
    }

    func testFallsBackToBundleIdIfPidDiffers() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: true, windowId: 1)

        XCTAssertEqual(registry.targetClientId(forBrowserPid: 999, bundleId: "com.google.Chrome"), 1)
    }

    func testHasIncognitoAccessIgnoresUninitializedClients() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.register(clientId: 2, browserPid: 200, browserBundleId: "com.google.Chrome")

        // Before any hello is received, incognito access is false
        XCTAssertFalse(registry.hasIncognitoAccess(forBrowserPid: 200, bundleId: "com.google.Chrome"))

        // Client 1 completes hello with incognitoAllowed=false; uninitialized client 2 must not override it
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: false, windowId: nil, incognitoAllowed: false)
        XCTAssertFalse(registry.hasIncognitoAccess(forBrowserPid: 200, bundleId: "com.google.Chrome"))

        // Once client 2 reports incognitoAllowed=true, browser has incognito access
        registry.handleHello(clientId: 2, extVersion: "0.1.0", focused: false, windowId: nil, incognitoAllowed: true)
        XCTAssertTrue(registry.hasIncognitoAccess(forBrowserPid: 200, bundleId: "com.google.Chrome"))
    }

    func testHasFocusedClientTracksFocusTransitions() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 200, browserBundleId: "com.google.Chrome")
        registry.handleHello(clientId: 1, extVersion: "0.1.0", focused: false, windowId: nil, incognitoAllowed: false)

        XCTAssertFalse(registry.hasFocusedClient(forBrowserPid: 200, bundleId: "com.google.Chrome"))

        registry.handleFocus(clientId: 1, focused: true, windowId: 10)
        XCTAssertTrue(registry.hasFocusedClient(forBrowserPid: 200, bundleId: "com.google.Chrome"))

        registry.handleFocus(clientId: 1, focused: false, windowId: nil)
        XCTAssertFalse(registry.hasFocusedClient(forBrowserPid: 200, bundleId: "com.google.Chrome"))
    }

    func testConnectedBrowserBundleIdsIncludesOnlyInitializedClients() {
        let registry = ClientRegistry()
        registry.register(clientId: 1, browserPid: 100, browserBundleId: "com.brave.Browser")
        registry.register(clientId: 2, browserPid: 200, browserBundleId: "com.google.Chrome")

        XCTAssertTrue(registry.connectedBrowserBundleIds().isEmpty)

        registry.handleHello(clientId: 1, extVersion: "0.2.0", focused: true, windowId: 1)
        XCTAssertEqual(registry.connectedBrowserBundleIds(), ["com.brave.Browser"])

        registry.handleHello(clientId: 2, extVersion: "0.2.0", focused: false, windowId: nil)
        XCTAssertEqual(registry.connectedBrowserBundleIds(), ["com.brave.Browser", "com.google.Chrome"])

        registry.unregister(clientId: 1)
        XCTAssertEqual(registry.connectedBrowserBundleIds(), ["com.google.Chrome"])
    }
}
