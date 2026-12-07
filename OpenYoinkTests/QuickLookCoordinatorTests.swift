import AppKit
import QuickLookUI
import XCTest
@testable import OpenYoink

@MainActor
final class QuickLookPanelSpy: QuickLookPanelControlling {
    var isVisible = false
    var windowNumber = 4242
    var currentPreviewItemIndex = 0
    private(set) var events: [String] = []
    private(set) weak var attachedOwner: QuickLookCoordinator?
    var onOrderOut: (@MainActor () -> Void)?

    func attach(owner: QuickLookCoordinator) {
        attachedOwner = owner
        events.append("attach")
    }

    func reloadData() {
        events.append("reload")
    }

    func makeKeyAndOrderFront() {
        isVisible = true
        events.append("orderFront")
    }

    func orderOut() {
        isVisible = false
        events.append("orderOut")
        onOrderOut?()
    }
}

@MainActor
final class QuickLookCoordinatorTests: XCTestCase {
    private var temporaryURLs: [URL] = []

    override func tearDown() {
        for url in temporaryURLs {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryURLs.removeAll()
        super.tearDown()
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false,
        timestamp: TimeInterval = 0
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: timestamp,
            windowNumber: 0,
            context: nil,
            characters: keyCode == 49 ? " " : "",
            charactersIgnoringModifiers: keyCode == 49 ? " " : "",
            isARepeat: isARepeat,
            keyCode: keyCode
        ))
    }

    private func makeCoordinator(
        store: ShelfStore = ShelfStore(),
        panel: QuickLookPanelSpy,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
        onActivate: @escaping @MainActor () -> Void = {},
        onPanelCreated: @escaping @MainActor () -> Void = {}
    ) -> QuickLookCoordinator {
        QuickLookCoordinator(
            store: store,
            bookmarkService: BookmarkService(),
            tempFileService: TempFileService(),
            panelProvider: {
                onPanelCreated()
                return panel
            },
            activateApp: onActivate,
            currentEvent: { nil },
            now: now
        )
    }

    func testOwnsWindowDoesNotLazilyCreatePanelWhenIdle() {
        let panel = QuickLookPanelSpy()
        var created = 0
        let coordinator = makeCoordinator(panel: panel, onPanelCreated: { created += 1 })

        XCTAssertFalse(coordinator.ownsWindow(windowNumber: panel.windowNumber))
        XCTAssertEqual(created, 0)
    }

    func testIslandToggleNotifiesWillPresentBeforeActivateAndOrderFront() {
        let item = ShelfItem(kind: .text, displayName: "Note", text: "hello")
        let store = ShelfStore(items: [item])
        let panel = QuickLookPanelSpy()
        var trace: [String] = []
        let coordinator = makeCoordinator(
            store: store,
            panel: panel,
            onActivate: { trace.append("activate") }
        )
        coordinator.onPanelWillPresent = { origin in
            trace.append("willPresent:\(origin)")
            // Island collapses with closeQuickLook: false; session must stay alive.
            XCTAssertFalse(panel.isVisible)
        }

        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible))
        XCTAssertTrue(coordinator.isPreviewing)
        XCTAssertEqual(coordinator.activeOrigin, .island)
        XCTAssertEqual(coordinator.activeKind, .shelf)
        XCTAssertTrue(coordinator.ownsWindow(windowNumber: panel.windowNumber))
        XCTAssertEqual(trace, ["willPresent:island", "activate"])
        XCTAssertEqual(panel.events, ["attach", "reload", "orderFront"])
    }

    func testHandlePanelKeyDownSpaceAndEscDismissCleanlyAndSwallowRepeat() throws {
        let item = ShelfItem(kind: .text, displayName: "Note", text: "hello")
        let store = ShelfStore(items: [item])
        let panel = QuickLookPanelSpy()
        var clock = ContinuousClock.now
        var closedOrigins: [QuickLookOrigin] = []
        let coordinator = makeCoordinator(store: store, panel: panel, now: { clock })
        coordinator.onPanelClosed = { closedOrigins.append($0) }

        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible))

        let repeatSpace = try makeKeyEvent(keyCode: 49, isARepeat: true)
        XCTAssertTrue(coordinator.handlePanelKeyDown(repeatSpace))
        XCTAssertTrue(coordinator.isPreviewing)
        XCTAssertTrue(closedOrigins.isEmpty)

        let space = try makeKeyEvent(keyCode: 49)
        XCTAssertTrue(coordinator.handlePanelKeyDown(space))
        XCTAssertFalse(coordinator.isPreviewing)
        XCTAssertEqual(closedOrigins, [.island])

        // Reopen within cooldown is suppressed so a bounced Space cannot flash Quick Look back open.
        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible, triggeringEvent: space))
        XCTAssertFalse(coordinator.isPreviewing)

        // After cooldown elapses, Space opens cleanly again and Esc closes.
        clock += QuickLookCoordinator.reopenCooldown + .milliseconds(10)
        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .classic, behavior: .dismissIfVisible, triggeringEvent: space))
        XCTAssertTrue(coordinator.isPreviewing)

        let esc = try makeKeyEvent(keyCode: 53)
        XCTAssertTrue(coordinator.handlePanelKeyDown(esc))
        XCTAssertFalse(coordinator.isPreviewing)
        XCTAssertEqual(closedOrigins, [.island, .classic])
    }

    func testHandlePanelWillCloseIsIdempotentAndReentrancySafe() {
        let item = ShelfItem(kind: .text, displayName: "Note", text: "hello")
        let store = ShelfStore(items: [item])
        let panel = QuickLookPanelSpy()
        var closedCount = 0
        let coordinator = makeCoordinator(store: store, panel: panel)
        coordinator.onPanelClosed = { _ in closedCount += 1 }
        // Simulate AppKit posting NSWindow.willCloseNotification synchronously inside orderOut.
        panel.onOrderOut = { coordinator.handlePanelWillClose() }

        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .classic, behavior: .dismissIfVisible))
        coordinator.dismiss()
        coordinator.handlePanelWillClose()
        XCTAssertEqual(closedCount, 1)

        // Closing via native red X (willCloseNotification alone) still closes and notifies once.
        let panel2 = QuickLookPanelSpy()
        var closedCount2 = 0
        let coordinator2 = makeCoordinator(store: store, panel: panel2)
        coordinator2.onPanelClosed = { _ in closedCount2 += 1 }
        XCTAssertTrue(coordinator2.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible))
        panel2.isVisible = false
        coordinator2.handlePanelWillClose()
        coordinator2.handlePanelWillClose()
        XCTAssertEqual(closedCount2, 1)
    }

    func testCloseForShelfHideRespectsOriginIsolationAndDoesNotNotifyClosed() {
        let item = ShelfItem(kind: .text, displayName: "Note", text: "hello")
        let store = ShelfStore(items: [item])
        let panel = QuickLookPanelSpy()
        var closedCount = 0
        let coordinator = makeCoordinator(store: store, panel: panel)
        coordinator.onPanelClosed = { _ in closedCount += 1 }

        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible))
        // Hiding the classic Side Shelf must not tear down an active Island preview.
        coordinator.closeForShelfHide(origin: .classic)
        XCTAssertTrue(coordinator.isPreviewing)

        coordinator.closeForShelfHide(origin: .island)
        XCTAssertFalse(coordinator.isPreviewing)
        XCTAssertEqual(closedCount, 0)
    }

    func testDismissIfVisibleVsSwitchOrToggleAndFavoriteFoldersRefreshGuard() {
        let first = ShelfItem(kind: .text, displayName: "First", text: "one")
        let second = ShelfItem(kind: .text, displayName: "Second", text: "two")
        let store = ShelfStore(items: [first, second])
        let panel = QuickLookPanelSpy()
        var clock = ContinuousClock.now
        let coordinator = makeCoordinator(store: store, panel: panel, now: { clock })

        // Context-menu switchOrToggle switches when targeting a different item, toggles off on same item.
        XCTAssertTrue(coordinator.toggle(contextItem: first, origin: .classic, behavior: .switchOrToggle))
        XCTAssertTrue(coordinator.toggle(contextItem: second, origin: .classic, behavior: .switchOrToggle))
        XCTAssertTrue(coordinator.isPreviewing)
        XCTAssertEqual(coordinator.numberOfPreviewItems(in: nil), 1)
        XCTAssertEqual(coordinator.previewPanel(nil, previewItemAt: 0)?.previewItemTitle, "Second")

        // Keyboard Space (dismissIfVisible) dismisses even when targeting a different item.
        XCTAssertTrue(coordinator.toggle(contextItem: first, origin: .classic, behavior: .dismissIfVisible))
        XCTAssertFalse(coordinator.isPreviewing)

        // refreshPreview must be a no-op during a Quick Access (.favoriteFolders) session.
        clock += QuickLookCoordinator.reopenCooldown + .milliseconds(10)
        let favoriteID = UUID()
        let descriptor = QuickLookPreviewDescriptor(
            id: .favoriteFolder(favoriteID),
            title: "PinnedDoc",
            content: .file(URL(fileURLWithPath: "/tmp/pinned.txt"))
        )
        XCTAssertTrue(coordinator.toggle(
            descriptors: [descriptor],
            initialIndex: 0,
            origin: .island,
            kind: .favoriteFolders,
            behavior: .dismissIfVisible
        ))
        coordinator.refreshPreview(contextItem: first)
        XCTAssertEqual(coordinator.activeKind, .favoriteFolders)
        XCTAssertEqual(coordinator.previewPanel(nil, previewItemAt: 0)?.previewItemTitle, "PinnedDoc")
    }

    func testTextPreviewDeletesTemporaryFileOnDismiss() throws {
        let item = ShelfItem(kind: .text, displayName: "TempNote", text: "ephemeral")
        let store = ShelfStore(items: [item])
        let panel = QuickLookPanelSpy()
        let coordinator = makeCoordinator(store: store, panel: panel)

        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .classic, behavior: .dismissIfVisible))
        let tempURL = try XCTUnwrap(coordinator.previewPanel(nil, previewItemAt: 0)?.previewItemURL)
        temporaryURLs.append(tempURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempURL.path))

        coordinator.dismiss()
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
    }

    func testSameTimestampKeyEventRemainsSuppressedEvenAfterCooldown() throws {
        let item = ShelfItem(kind: .text, displayName: "Note", text: "hello")
        let store = ShelfStore(items: [item])
        let panel = QuickLookPanelSpy()
        var clock = ContinuousClock.now
        let coordinator = makeCoordinator(store: store, panel: panel, now: { clock })

        let firstSpace = try makeKeyEvent(keyCode: 49, timestamp: 123.456)
        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible, triggeringEvent: firstSpace))
        XCTAssertTrue(coordinator.handlePanelKeyDown(firstSpace))
        XCTAssertFalse(coordinator.isPreviewing)

        // Even after cooldown elapses, the exact same event signature cannot reopen Quick Look.
        clock += QuickLookCoordinator.reopenCooldown + .seconds(1)
        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible, triggeringEvent: firstSpace))
        XCTAssertFalse(coordinator.isPreviewing)

        // A genuinely new Space event with a newer timestamp opens normally.
        let nextSpace = try makeKeyEvent(keyCode: 49, timestamp: 124.0)
        XCTAssertTrue(coordinator.toggle(contextItem: item, origin: .island, behavior: .dismissIfVisible, triggeringEvent: nextSpace))
        XCTAssertTrue(coordinator.isPreviewing)
    }

    func testSwitchOrToggleJumpsIndexAcrossSharedDescriptorsAndTogglesSameIndexOff() {
        let firstID = UUID()
        let secondID = UUID()
        let descriptors = [
            QuickLookPreviewDescriptor(id: .favoriteFolder(firstID), title: "A", content: .text("a")),
            QuickLookPreviewDescriptor(id: .favoriteFolder(secondID), title: "B", content: .text("b")),
        ]
        let panel = QuickLookPanelSpy()
        let coordinator = makeCoordinator(panel: panel)

        XCTAssertTrue(coordinator.toggle(
            descriptors: descriptors,
            initialIndex: 0,
            origin: .island,
            kind: .favoriteFolders,
            behavior: .switchOrToggle
        ))
        XCTAssertTrue(coordinator.isPreviewing)
        XCTAssertEqual(panel.currentPreviewItemIndex, 0)

        // Targeting another favorite in the same descriptor list switches index instead of dismissing.
        XCTAssertTrue(coordinator.toggle(
            descriptors: descriptors,
            initialIndex: 1,
            origin: .island,
            kind: .favoriteFolders,
            behavior: .switchOrToggle
        ))
        XCTAssertTrue(coordinator.isPreviewing)
        XCTAssertEqual(panel.currentPreviewItemIndex, 1)

        // Targeting the already-displayed favorite toggles Quick Look off.
        XCTAssertTrue(coordinator.toggle(
            descriptors: descriptors,
            initialIndex: 1,
            origin: .island,
            kind: .favoriteFolders,
            behavior: .switchOrToggle
        ))
        XCTAssertFalse(coordinator.isPreviewing)
    }
}
