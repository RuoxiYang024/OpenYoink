import XCTest
@testable import OpenYoink

final class ClassicShelfHoverPolicyTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)

    func testShouldMonitorAndCanHoverRevealMatrix() {
        XCTAssertTrue(ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: true, hoverRevealEnabled: true, hoverCollapseEnabled: true, position: .right
        ))
        XCTAssertTrue(ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: true, hoverRevealEnabled: true, hoverCollapseEnabled: false, position: .left
        ))
        XCTAssertTrue(ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: true, hoverRevealEnabled: false, hoverCollapseEnabled: true, position: .custom
        ))
        // Custom placement has no attached screen edge, so hover-reveal alone does not arm monitoring.
        XCTAssertFalse(ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: true, hoverRevealEnabled: true, hoverCollapseEnabled: false, position: .custom
        ))
        XCTAssertFalse(ClassicShelfHoverPolicy.canHoverReveal(
            classicShelfEnabled: true, hoverRevealEnabled: true, position: .custom
        ))
        XCTAssertFalse(ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: true, hoverRevealEnabled: false, hoverCollapseEnabled: false, position: .right
        ))
        XCTAssertFalse(ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: false, hoverRevealEnabled: true, hoverCollapseEnabled: true, position: .right
        ))
    }

    func testHoverActivationRectIncludesEdgePinnedPointerAndTab() throws {
        let rightRect = try XCTUnwrap(ClassicShelfHoverPolicy.hoverActivationRect(
            position: .right, edgeOffset: 0.5, edgeTabEnabled: true,
            screenFrame: screen, visibleFrame: visible
        ))
        // Right screen edge pinned pointer (x == maxX) and tab center both hit.
        XCTAssertTrue(rightRect.contains(CGPoint(x: screen.maxX, y: visible.midY)))
        XCTAssertTrue(rightRect.contains(CGPoint(x: screen.maxX - 10, y: visible.midY)))
        // Far corners and interior do not accidentally trigger.
        XCTAssertFalse(rightRect.contains(CGPoint(x: screen.maxX, y: visible.maxY - 5)))
        XCTAssertFalse(rightRect.contains(CGPoint(x: screen.maxX - 60, y: visible.midY)))

        // With edge tab disabled, a narrow edge strip still activates.
        let hiddenTabRect = try XCTUnwrap(ClassicShelfHoverPolicy.hoverActivationRect(
            position: .left, edgeOffset: 0.5, edgeTabEnabled: false,
            screenFrame: screen, visibleFrame: visible
        ))
        XCTAssertTrue(hiddenTabRect.contains(CGPoint(x: screen.minX, y: visible.midY)))
        XCTAssertTrue(hiddenTabRect.contains(CGPoint(x: screen.minX + 5, y: visible.midY)))
        XCTAssertFalse(hiddenTabRect.contains(CGPoint(x: screen.minX + 30, y: visible.midY)))

        XCTAssertNil(ClassicShelfHoverPolicy.hoverActivationRect(
            position: .custom, edgeOffset: 0.5, edgeTabEnabled: true,
            screenFrame: screen, visibleFrame: visible
        ))
    }

    func testKeepExpandedFrameBridgesAttachedScreenEdge() {
        let rightPanel = CGRect(x: 1192, y: 260, width: 320, height: 420)
        let rightKeep = ClassicShelfHoverPolicy.keepExpandedFrame(
            panelFrame: rightPanel, position: .right, screenFrame: screen
        )
        XCTAssertTrue(rightKeep.contains(CGPoint(x: screen.maxX, y: rightPanel.midY)))
        XCTAssertTrue(rightKeep.contains(CGPoint(x: rightPanel.midX, y: rightPanel.midY)))
        XCTAssertFalse(rightKeep.contains(CGPoint(x: rightPanel.minX - 24, y: rightPanel.midY)))

        let leftPanel = CGRect(x: 0, y: 260, width: 320, height: 420)
        let leftKeep = ClassicShelfHoverPolicy.keepExpandedFrame(
            panelFrame: leftPanel, position: .left, screenFrame: screen
        )
        XCTAssertTrue(leftKeep.contains(CGPoint(x: screen.minX, y: leftPanel.midY)))
        XCTAssertFalse(leftKeep.contains(CGPoint(x: leftPanel.maxX + 24, y: leftPanel.midY)))
    }
}
