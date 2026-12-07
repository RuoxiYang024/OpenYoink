import AppKit
import XCTest
@testable import OpenYoink

@MainActor
final class ShelfDropHandlerTests: XCTestCase {
    func testTutorialTokenAllowsAnInternalDropAndForcesCopy() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        coordinator.isActiveTutorialToken = { $0 == "active" }
        let handler = ShelfDropHandler(store: ShelfStore(), coordinator: coordinator, notices: notices)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([PasteboardTypes.fileURL, PasteboardTypes.tutorialSession], owner: nil)
        pasteboard.setString("file:///tmp/tutorial.txt", forType: PasteboardTypes.fileURL)
        pasteboard.setString("expired", forType: PasteboardTypes.tutorialSession)

        XCTAssertFalse(handler.accepts(pasteboard, isInternal: true))
        pasteboard.setString("active", forType: PasteboardTypes.tutorialSession)
        XCTAssertTrue(handler.accepts(pasteboard, isInternal: true))
        XCTAssertEqual(handler.mode(for: pasteboard, modifiers: [.command]), .copy)
    }

    func testSynchronousDropInsertsAtTheDestinationIndex() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        let existing = ShelfItem(kind: .text, displayName: "Existing", text: "Existing")
        let store = ShelfStore(items: [existing])
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: notices)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("New", forType: .string)

        XCTAssertTrue(handler.performDrop(from: pasteboard, isInternal: false, at: 0))
        XCTAssertEqual(store.items.map(\.text), ["New", "Existing"])
    }

    func testDragContainerBlocksShelfFallthroughWhenShelfDropsDisabled() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        let store = ShelfStore()
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: notices)
        let dropTargetState = DropTargetState()
        let container = DragContainerView(
            store: store,
            dropHandler: handler,
            dropTargetState: dropTargetState,
            gridGeometry: ShelfGridGeometry(),
            dropOverride: DragContainerDropOverride(
                isActive: { false },
                canHandle: { _ in true },
                perform: { _ in true },
                fallsThroughWhenUnhandled: { false }
            ),
            acceptsShelfDrops: { false },
            contentViewController: NSViewController()
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Should not import", forType: .string)

        let context = DragContainerDropContext(
            pasteboard: pasteboard,
            location: CGPoint(x: 40, y: 40),
            isInternal: false,
            internalItems: nil
        )
        XCTAssertEqual(container.evaluateDropOperation(context: context), [])
        XCTAssertFalse(dropTargetState.isTargeted)
        XCTAssertFalse(container.performDropOperation(context: context))
        XCTAssertTrue(store.items.isEmpty)
    }

    func testDragContainerAllowsOverrideButBlocksFallbackWhenShelfDropsDisabled() {
        let notices = ShelfNoticeModel()
        let coordinator = DropImportCoordinator(
            bookmarkService: BookmarkService(), tempFileService: TempFileService(), noticeCenter: notices
        )
        let store = ShelfStore()
        let handler = ShelfDropHandler(store: store, coordinator: coordinator, notices: notices)
        let dropTargetState = DropTargetState()
        let targetRect = CGRect(x: 0, y: 0, width: 100, height: 100)
        var overridePerformed = 0
        let container = DragContainerView(
            store: store,
            dropHandler: handler,
            dropTargetState: dropTargetState,
            gridGeometry: ShelfGridGeometry(),
            dropOverride: DragContainerDropOverride(
                isActive: { true },
                canHandle: { targetRect.contains($0.location) },
                perform: { _ in
                    overridePerformed += 1
                    return true
                },
                fallsThroughWhenUnhandled: { false }
            ),
            acceptsShelfDrops: { false },
            contentViewController: NSViewController()
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Payload", forType: .string)

        let inside = DragContainerDropContext(
            pasteboard: pasteboard, location: CGPoint(x: 50, y: 50), isInternal: false, internalItems: nil
        )
        let outside = DragContainerDropContext(
            pasteboard: pasteboard, location: CGPoint(x: 150, y: 150), isInternal: false, internalItems: nil
        )

        XCTAssertEqual(container.evaluateDropOperation(context: inside), .copy)
        XCTAssertTrue(container.performDropOperation(context: inside))
        XCTAssertEqual(overridePerformed, 1)
        XCTAssertTrue(store.items.isEmpty)

        XCTAssertEqual(container.evaluateDropOperation(context: outside), [])
        XCTAssertFalse(container.performDropOperation(context: outside))
        XCTAssertEqual(overridePerformed, 1)
        XCTAssertTrue(store.items.isEmpty)
    }
}
