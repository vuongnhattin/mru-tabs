import XCTest
@testable import MRUTabsCore

final class SwitcherSessionTests: XCTestCase {
    func testFailOpenWhenConditionsNotMet() {
        var session = SwitcherSession()

        let (d1, a1) = session.handle(.tabDown(shift: false, ctrlOnly: false, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d1, .pass)
        XCTAssertTrue(a1.isEmpty)

        let (d2, a2) = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: false, hasTargetClient: true))
        XCTAssertEqual(d2, .pass)
        XCTAssertTrue(a2.isEmpty)

        let (d3, a3) = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: false))
        XCTAssertEqual(d3, .pass)
        XCTAssertTrue(a3.isEmpty)

        XCTAssertEqual(session.state, .idle)
    }

    func testQuickTapCommitsBeforeTabsArriveWithoutShowingOverlay() {
        var session = SwitcherSession(overlayDelay: 0.15)

        let (d1, a1) = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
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
        let (_, lateTabs) = session.handle(.tabsReceived(sessionId: 1, count: 5))
        XCTAssertTrue(lateTabs.isEmpty)
    }

    func testMultipleTabsAndShiftTabNegativePresses() {
        var session = SwitcherSession(overlayDelay: 0.15)

        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (_, tabsActions) = session.handle(.tabsReceived(sessionId: 1, count: 4))
        XCTAssertEqual(tabsActions, [.updateSelection(index: 1)])

        // Press Tab twice more -> presses = 3
        let (d2, a2) = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d2, .swallow)
        XCTAssertEqual(a2, [.updateSelection(index: 2)])

        let (_, a3) = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(a3, [.updateSelection(index: 3)])

        // Shift+Tab steps backward -> presses = 2
        let (_, a4) = session.handle(.tabDown(shift: true, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(a4, [.updateSelection(index: 2)])

        // Shift+Tab 3 more times -> presses = -1 -> mod 4 == 3
        _ = session.handle(.tabDown(shift: true, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        _ = session.handle(.tabDown(shift: true, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (_, aNeg) = session.handle(.tabDown(shift: true, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(aNeg, [.updateSelection(index: 3)])

        let (dCommit, aCommit) = session.handle(.ctrlReleased)
        XCTAssertEqual(dCommit, .pass)
        XCTAssertEqual(aCommit, [.sendCommit(sessionId: 1, presses: -1), .hideOverlay])
    }

    func testStartWithCtrlShiftTab() {
        var session = SwitcherSession(overlayDelay: 0.15)
        let (d1, _) = session.handle(.tabDown(shift: true, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(d1, .swallow)

        let (_, aTabs) = session.handle(.tabsReceived(sessionId: 1, count: 3))
        XCTAssertEqual(aTabs, [.updateSelection(index: 2)])

        let (_, aCommit) = session.handle(.ctrlReleased)
        XCTAssertEqual(aCommit, [.sendCommit(sessionId: 1, presses: -1), .hideOverlay])
    }

    func testEscAndOtherKeyCancel() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (dEsc, aEsc) = session.handle(.escDown)
        XCTAssertEqual(dEsc, .swallow)
        XCTAssertEqual(aEsc, [.sendCancel(sessionId: 1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)

        // Start session 2, press another key -> cancel and pass key through
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (dOther, aOther) = session.handle(.otherKeyDown)
        XCTAssertEqual(dOther, .pass)
        XCTAssertEqual(aOther, [.sendCancel(sessionId: 2), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }

    func testStaleSessionIdIgnored() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        _ = session.handle(.escDown)

        // Session 2 begins
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (_, a1) = session.handle(.tabsReceived(sessionId: 1, count: 5))
        XCTAssertTrue(a1.isEmpty)
        let (_, a2) = session.handle(.showDelayElapsed(sessionId: 1))
        XCTAssertTrue(a2.isEmpty)

        // Matching session 2 works
        let (_, a3) = session.handle(.showDelayElapsed(sessionId: 2))
        XCTAssertEqual(a3, [.showOverlay])
    }

    func testSingleTabDoesNotShowOverlay() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (_, a1) = session.handle(.tabsReceived(sessionId: 1, count: 1))
        XCTAssertTrue(a1.isEmpty)

        let (_, a2) = session.handle(.showDelayElapsed(sessionId: 1))
        XCTAssertTrue(a2.isEmpty)
    }

    func testOverlayRowClickedCommitsExactIndex() {
        var session = SwitcherSession(overlayDelay: 0)
        let (_, a1) = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        XCTAssertEqual(a1, [.sendBegin(sessionId: 1), .showOverlay])

        let (_, a2) = session.handle(.overlayRowClicked(3))
        XCTAssertEqual(a2, [.sendCommit(sessionId: 1, presses: 3), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }

    func testFrontmostChangedCancelsSession() {
        var session = SwitcherSession(overlayDelay: 0.15)
        _ = session.handle(.tabDown(shift: false, ctrlOnly: true, braveFrontmost: true, hasTargetClient: true))
        let (_, a) = session.handle(.frontmostChangedAwayFromBrave)
        XCTAssertEqual(a, [.sendCancel(sessionId: 1), .hideOverlay])
        XCTAssertEqual(session.state, .idle)
    }
}
