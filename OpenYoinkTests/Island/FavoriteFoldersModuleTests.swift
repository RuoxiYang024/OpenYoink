import AppKit
import XCTest
@testable import OpenYoink

@MainActor
final class FavoriteFoldersModuleTests: XCTestCase {
    private var temporaryURLs: [URL] = []

    override func tearDown() {
        for url in temporaryURLs {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryURLs = []
    }

    func testPersistenceRoundTripPreservesOrderAndMetadata() throws {
        let directory = try makeTemporaryDirectory()
        let persistence = FavoriteFoldersPersistenceController(directoryURL: directory)
        let firstAddedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let secondAddedAt = Date(timeIntervalSince1970: 1_700_000_001)
        let first = FavoriteFolder(
            bookmark: Data("first".utf8),
            lastKnownPath: "/tmp/First",
            customDisplayName: "Work",
            addedAt: firstAddedAt
        )
        let second = FavoriteFolder(
            bookmark: Data("second".utf8),
            lastKnownPath: "/tmp/Second",
            addedAt: secondAddedAt
        )

        try persistence.saveNow([first, second])

        XCTAssertEqual(persistence.loadResult(), .loaded([first, second]))
    }

    func testCorruptPersistenceIsQuarantinedWithoutOverwrite() throws {
        let directory = try makeTemporaryDirectory()
        let fileURL = directory.appendingPathComponent("folder-favorites.json")
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: fileURL)
        let persistence = FavoriteFoldersPersistenceController(directoryURL: directory)

        XCTAssertEqual(persistence.loadResult(), .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("folder-favorites.json.corrupt-") })
    }

    func testAddingFoldersAndFilesDeduplicatesAndRejectsMissing() throws {
        let folder = try makeTemporaryDirectory()
        let file = folder.appendingPathComponent("note.txt")
        try Data("note".utf8).write(to: file)
        let missing = folder.appendingPathComponent("does-not-exist.txt")
        let store = makeStore()
        store.start()

        let first = store.addFolders([folder, file, missing])
        XCTAssertTrue(store.noticeIsError)
        let pureAdd = try makeTemporaryDirectory()
        _ = store.addFolders([pureAdd])
        XCTAssertNil(store.noticeMessage)
        let second = store.addFolders([folder, file])

        XCTAssertEqual(first, .init(added: 2, duplicates: 0, rejected: 1))
        XCTAssertEqual(second, .init(added: 0, duplicates: 2, rejected: 0))
        XCTAssertEqual(store.items.count, 3)
        XCTAssertTrue(store.items[0].isDirectory)
        XCTAssertFalse(store.items[1].isDirectory)
        XCTAssertTrue(store.isCopyDestination(store.items[0].id))
        XCTAssertFalse(store.isCopyDestination(store.items[1].id))
        XCTAssertNil(store.copyDestinationBookmark(for: store.items[1].id))
    }

    func testLegacySnapshotWithoutIsDirectoryDefaultsToTrue() throws {
        let directory = try makeTemporaryDirectory()
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "items": [{
            "id": "\(UUID().uuidString)",
            "bookmark": "\(Data("legacy".utf8).base64EncodedString())",
            "lastKnownPath": "/tmp/Legacy",
            "addedAt": 1700000000
          }]
        }
        """
        try Data(legacyJSON.utf8).write(to: directory.appendingPathComponent("folder-favorites.json"))
        let persistence = FavoriteFoldersPersistenceController(directoryURL: directory)

        guard case .loaded(let loaded) = persistence.loadResult() else {
            return XCTFail("Expected legacy snapshot to load")
        }
        XCTAssertEqual(loaded.count, 1)
        XCTAssertTrue(loaded[0].isDirectory)
    }

    func testDefaultOpenDoesNotSpecifyFinderOrAnotherApplication() throws {
        let folder = try makeTemporaryDirectory()
        let opener = FavoriteFolderOpenerSpy()
        let store = makeStore(opener: opener)
        store.start()
        _ = store.addFolders([folder])
        let itemID = try XCTUnwrap(store.items.first?.id)

        XCTAssertTrue(store.open(itemID))
        XCTAssertEqual(opener.openedFolderURLs, [folder.standardizedFileURL])
        XCTAssertEqual(opener.applicationArguments, [nil])
    }

    func testOpenWithApplicationPassesOnlyTheExplicitOverride() throws {
        let folder = try makeTemporaryDirectory()
        let application = URL(fileURLWithPath: "/Applications/QSpace.app")
        let opener = FavoriteFolderOpenerSpy()
        let store = makeStore(opener: opener)
        store.start()
        _ = store.addFolders([folder])
        let itemID = try XCTUnwrap(store.items.first?.id)

        XCTAssertTrue(store.open(itemID, with: application))
        XCTAssertEqual(opener.applicationArguments, [application])
    }

    func testOpenFailureMarksOnlyTheFavoriteUnavailable() throws {
        let folder = try makeTemporaryDirectory()
        let opener = FavoriteFolderOpenerSpy()
        opener.nextErrorMessage = "Handler unavailable"
        let store = makeStore(opener: opener)
        store.start()
        _ = store.addFolders([folder])
        let itemID = try XCTUnwrap(store.items.first?.id)

        XCTAssertTrue(store.open(itemID))

        XCTAssertTrue(store.isUnavailable(itemID))
        XCTAssertTrue(store.noticeIsError)
    }

    func testPasteboardRoutingAcceptsFoldersAndFilesAndRejectsMissing() throws {
        let folder = try makeTemporaryDirectory()
        let file = folder.appendingPathComponent("note.txt")
        try Data("note".utf8).write(to: file)
        let missing = folder.appendingPathComponent("missing.txt")
        let store = makeStore()

        let folderPasteboard = NSPasteboard(
            name: .init("FavoriteFoldersTests-folder-\(UUID().uuidString)")
        )
        folderPasteboard.clearContents()
        folderPasteboard.writeObjects([folder as NSURL])
        let filePasteboard = NSPasteboard(
            name: .init("FavoriteFoldersTests-file-\(UUID().uuidString)")
        )
        filePasteboard.clearContents()
        filePasteboard.writeObjects([file as NSURL])
        let missingPasteboard = NSPasteboard(
            name: .init("FavoriteFoldersTests-missing-\(UUID().uuidString)")
        )
        missingPasteboard.clearContents()
        missingPasteboard.writeObjects([missing as NSURL])

        XCTAssertTrue(store.canImportFolders(from: folderPasteboard))
        XCTAssertTrue(store.canImportFolders(from: filePasteboard))
        XCTAssertFalse(store.canImportFolders(from: missingPasteboard))
    }

    func testRemoveFavoriteDoesNotDeleteOriginalFolder() throws {
        let folder = try makeTemporaryDirectory()
        let store = makeStore()
        store.start()
        _ = store.addFolders([folder])
        let itemID = try XCTUnwrap(store.items.first?.id)

        store.remove(itemID)

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testMoveRenameAndSelectionRemainOrdered() throws {
        let first = try makeTemporaryDirectory()
        let second = try makeTemporaryDirectory()
        let store = makeStore()
        store.start()
        _ = store.addFolders([first, second])
        let firstID = try XCTUnwrap(store.items.first?.id)
        let secondID = try XCTUnwrap(store.items.last?.id)

        store.move(secondID, before: firstID)
        store.rename(secondID, to: "Projects")
        store.select(secondID)

        XCTAssertEqual(store.items.map(\.id), [secondID, firstID])
        XCTAssertEqual(store.items.first?.displayName, "Projects")
        XCTAssertEqual(store.selectedID, secondID)
    }

    func testStartAndStopAreIdempotent() {
        let store = makeStore()

        store.start()
        store.start()
        XCTAssertTrue(store.isRunning)

        store.stop()
        store.stop()
        XCTAssertFalse(store.isRunning)
    }

    func testDropLocatorPrefersFolderTileAndUsesFullCardForAddingFavorites() {
        let folderID = UUID()
        let cardFrame = CGRect(x: 14, y: 66, width: 292, height: 244)
        let viewport = CGRect(x: 28, y: 116, width: 264, height: 180)
        let tileFrame = CGRect(x: 28, y: 116, width: 128, height: 48)

        XCTAssertEqual(
            FavoriteFolderDropLocator.target(
                at: CGPoint(x: 60, y: 140),
                tiles: [folderID: tileFrame],
                viewport: viewport,
                addFrame: cardFrame
            ),
            .folder(folderID)
        )
        // Header, padding, and empty space inside the Quick Access card all pin.
        XCTAssertEqual(
            FavoriteFolderDropLocator.target(
                at: CGPoint(x: 80, y: 80),
                tiles: [folderID: tileFrame],
                viewport: viewport,
                addFrame: cardFrame
            ),
            .addFavorite
        )
        XCTAssertEqual(
            FavoriteFolderDropLocator.target(
                at: CGPoint(x: 220, y: 240),
                tiles: [folderID: tileFrame],
                viewport: viewport,
                addFrame: cardFrame
            ),
            .addFavorite
        )
        // Outside the card returns nil so drops fall through to the bottom Shelf.
        XCTAssertNil(
            FavoriteFolderDropLocator.target(
                at: CGPoint(x: 220, y: 360),
                tiles: [folderID: tileFrame],
                viewport: viewport,
                addFrame: cardFrame
            )
        )
    }

    func testPreviewPlanIncludesReachableFavoritesInOrderWithTargetIndex() throws {
        let first = try makeTemporaryDirectory()
        let second = try makeTemporaryDirectory()
        let file = first.appendingPathComponent("note.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        let store = makeStore()
        _ = store.addFolders([first, file, second])
        let targetID = store.items[1].id

        let plan = try XCTUnwrap(store.previewPlan(for: targetID))
        XCTAssertEqual(plan.initialIndex, 1)
        XCTAssertEqual(
            plan.descriptors.map(\.id),
            store.items.map { QuickLookSourceID.favoriteFolder($0.id) }
        )
    }

    func testPreviewPlanMarksMissingTargetUnavailableAndSkipsUnreachableSibling() throws {
        let reachable = try makeTemporaryDirectory()
        let missing = try makeTemporaryDirectory()

        let store = makeStore()
        _ = store.addFolders([reachable, missing])
        let reachableID = store.items[0].id
        let missingID = store.items[1].id

        try FileManager.default.removeItem(at: missing)

        // Targeting the reachable item silently skips the deleted sibling without setting an error notice.
        let reachablePlan = try XCTUnwrap(store.previewPlan(for: reachableID))
        XCTAssertEqual(reachablePlan.descriptors.map(\.id), [.favoriteFolder(reachableID)])
        XCTAssertEqual(reachablePlan.initialIndex, 0)
        XCTAssertNil(store.noticeMessage)

        // Targeting the deleted item marks it unavailable, reports a notice, and returns nil.
        XCTAssertNil(store.previewPlan(for: missingID))
        XCTAssertTrue(store.isUnavailable(missingID))
        XCTAssertTrue(store.noticeIsError)
        XCTAssertNotNil(store.noticeMessage)
    }

    func testRemoveAndClearSupportSingleStepUndoWithoutDeletingOriginals() throws {
        let first = try makeTemporaryDirectory()
        let second = try makeTemporaryDirectory()
        let third = try makeTemporaryDirectory()
        let store = makeStore()
        store.start()
        _ = store.addFolders([first, second, third])
        let originalIDs = store.items.map(\.id)
        XCTAssertFalse(store.canUndoRemoval)

        // Single removal supports restoring at the original index.
        store.remove(originalIDs[1])
        XCTAssertEqual(store.items.map(\.id), [originalIDs[0], originalIDs[2]])
        XCTAssertTrue(store.canUndoRemoval)
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))

        XCTAssertTrue(store.undoLastRemoval())
        XCTAssertEqual(store.items.map(\.id), originalIDs)
        XCTAssertFalse(store.canUndoRemoval)
        XCTAssertFalse(store.undoLastRemoval())

        // Clearing all removes everything and restores full order on undo.
        store.removeAll()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.selectedID)
        XCTAssertTrue(store.canUndoRemoval)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))

        XCTAssertTrue(store.undoLastRemoval())
        XCTAssertEqual(store.items.map(\.id), originalIDs)
        XCTAssertEqual(store.selectedID, originalIDs[0])
        XCTAssertFalse(store.canUndoRemoval)

        // If the user re-adds the removed item before undoing, undo skips the duplicate.
        store.remove(originalIDs[0])
        _ = store.addFolders([first])
        XCTAssertFalse(store.undoLastRemoval())
        XCTAssertEqual(store.items.count, 3)
        XCTAssertFalse(store.canUndoRemoval)
    }

    func testDragShelfItemExportsNativeNSURLAndMarksMissingUnavailable() throws {
        let folder = try makeTemporaryDirectory()
        let imageFile = folder.appendingPathComponent("photo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imageFile)
        let missingFile = folder.appendingPathComponent("gone.txt")
        try Data("gone".utf8).write(to: missingFile)

        let bookmarks = BookmarkService()
        let store = FavoriteFoldersStore(
            bookmarkService: bookmarks,
            opener: FavoriteFolderOpenerSpy()
        )
        store.start()
        _ = store.addFolders([folder, imageFile, missingFile])
        let folderID = store.items[0].id
        let imageID = store.items[1].id
        let missingID = store.items[2].id
        store.rename(imageID, to: "Pinned Photo")

        let folderDrag = try XCTUnwrap(store.dragShelfItem(for: folderID))
        XCTAssertEqual(folderDrag.id, folderID)
        XCTAssertEqual(folderDrag.kind, .folder)
        XCTAssertEqual(
            URL(fileURLWithPath: try XCTUnwrap(folderDrag.path)).resolvingSymlinksInPath().path,
            folder.resolvingSymlinksInPath().path
        )
        XCTAssertNotNil(folderDrag.bookmark)
        XCTAssertFalse(folderDrag.isCut)
        let folderWriter = DragPayloadBuilder.makePasteboardWriter(for: folderDrag, bookmarkService: bookmarks)
        XCTAssertTrue(folderWriter is NSURL)
        XCTAssertEqual(
            (folderWriter as? NSURL)?.path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            folder.resolvingSymlinksInPath().path
        )

        // Even image files use `.file` so AppKit writes a native NSURL with sandbox read extensions.
        let imageDrag = try XCTUnwrap(store.dragShelfItem(for: imageID))
        XCTAssertEqual(imageDrag.id, imageID)
        XCTAssertEqual(imageDrag.kind, .file)
        XCTAssertEqual(imageDrag.displayName, "Pinned Photo")
        XCTAssertEqual(
            URL(fileURLWithPath: try XCTUnwrap(imageDrag.path)).resolvingSymlinksInPath().path,
            imageFile.resolvingSymlinksInPath().path
        )
        XCTAssertNotNil(imageDrag.bookmark)
        XCTAssertFalse(imageDrag.isCut)
        let imageWriter = DragPayloadBuilder.makePasteboardWriter(for: imageDrag, bookmarkService: bookmarks)
        XCTAssertTrue(imageWriter is NSURL)
        XCTAssertEqual(
            (imageWriter as? NSURL)?.path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            imageFile.resolvingSymlinksInPath().path
        )

        try FileManager.default.removeItem(at: missingFile)
        XCTAssertNil(store.dragShelfItem(for: missingID))
        XCTAssertTrue(store.isUnavailable(missingID))
        XCTAssertTrue(store.noticeIsError)
    }

    func testMoveToDestinationReordersInBothDirections() throws {
        let first = try makeTemporaryDirectory()
        let second = try makeTemporaryDirectory()
        let third = try makeTemporaryDirectory()
        let store = makeStore()
        store.start()
        _ = store.addFolders([first, second])
        let a = store.items[0].id
        let b = store.items[1].id

        store.move(a, to: b)
        XCTAssertEqual(store.items.map(\.id), [b, a])
        store.move(a, to: b)
        XCTAssertEqual(store.items.map(\.id), [a, b])

        _ = store.addFolders([third])
        let c = store.items[2].id
        store.move(a, to: c)
        XCTAssertEqual(store.items.map(\.id), [b, c, a])
        store.move(a, to: b)
        XCTAssertEqual(store.items.map(\.id), [a, b, c])
    }

    func testDropCoordinatorReordersFavoriteDragWithoutCopyingOrSelfDropping() throws {
        let folder = try makeTemporaryDirectory()
        let file = folder.appendingPathComponent("slides.pptx")
        try Data("slides".utf8).write(to: file)

        let bookmarks = BookmarkService()
        let store = FavoriteFoldersStore(
            bookmarkService: bookmarks,
            opener: FavoriteFolderOpenerSpy()
        )
        store.start()
        _ = store.addFolders([file, folder])
        let fileID = store.items[0].id
        let folderID = store.items[1].id
        let dragItem = try XCTUnwrap(store.dragShelfItem(for: fileID))

        let coordinator = FavoriteFolderDropCoordinator(folders: store, bookmarks: bookmarks)
        let cardFrame = CGRect(x: 0, y: 0, width: 320, height: 120)
        let viewport = CGRect(x: 12, y: 40, width: 296, height: 68)
        let fileTile = CGRect(x: 12, y: 44, width: 140, height: 48)
        let folderTile = CGRect(x: 160, y: 44, width: 140, height: 48)
        coordinator.addFrame = cardFrame
        coordinator.viewport = viewport
        coordinator.tileFrames = [fileID: fileTile, folderID: folderTile]

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([file as NSURL])

        // Hovering itself is rejected.
        let overSelf = DragContainerDropContext(
            pasteboard: pasteboard,
            location: CGPoint(x: 60, y: 68),
            isInternal: true,
            internalItems: [dragItem],
            originatingFavoriteFolderID: fileID
        )
        XCTAssertFalse(coordinator.update(overSelf))
        XCTAssertNil(coordinator.target)

        // Hovering empty space inside Quick Access is rejected (already pinned).
        let overBackground = DragContainerDropContext(
            pasteboard: pasteboard,
            location: CGPoint(x: 60, y: 16),
            isInternal: true,
            internalItems: [dragItem],
            originatingFavoriteFolderID: fileID
        )
        XCTAssertFalse(coordinator.update(overBackground))
        XCTAssertNil(coordinator.target)

        // Dropping onto a sibling folder tile reorders instead of copying into the folder.
        let overSiblingFolder = DragContainerDropContext(
            pasteboard: pasteboard,
            location: CGPoint(x: 200, y: 68),
            isInternal: true,
            internalItems: [dragItem],
            originatingFavoriteFolderID: fileID
        )
        XCTAssertTrue(coordinator.update(overSiblingFolder))
        XCTAssertEqual(coordinator.target, .reorder(folderID))
        XCTAssertTrue(coordinator.perform(overSiblingFolder))
        XCTAssertFalse(coordinator.isCopying)
        XCTAssertNil(coordinator.target)
        XCTAssertEqual(store.items.map(\.id), [folderID, fileID])
    }

    func testFavoriteDragSessionKeepsShelfAndSkipsAutoHideOnInternalReorder() throws {
        let suite = "OpenYoinkFavoriteDrag-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = try makeTemporaryDirectory()
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults)
        settings.dragOutRemovalPolicy = .remove
        let shelfItem = ShelfItem(kind: .file, path: "/tmp/shelf.txt", displayName: "shelf.txt")
        let shelfStore = ShelfStore(items: [shelfItem])
        let recents = RecentItemsService(directoryURL: directory)
        let transferStore = TransferStore()
        let delivery = DeliveryCoordinator(
            store: shelfStore,
            recents: recents,
            tempFileService: TempFileService(),
            transferStore: transferStore
        )

        let favoriteID = UUID()
        let draggedFavorite = ShelfItem(
            id: favoriteID,
            kind: .file,
            path: "/tmp/pinned.pptx",
            displayName: "pinned.pptx"
        )
        var successfulDrops = 0
        let externalSource = DragSessionController(
            contents: DragOutContents(items: [draggedFavorite], topLevelIDs: []),
            store: shelfStore,
            settings: settings,
            recents: recents,
            delivery: delivery,
            policyExcludedItemIDs: [draggedFavorite.id],
            keepOnShelfWhenDropped: true,
            originatingFavoriteFolderID: favoriteID,
            onSuccessfulDrop: { successfulDrops += 1 }
        )
        XCTAssertFalse(externalSource.canReorderOnShelf)
        XCTAssertEqual(externalSource.originatingFavoriteFolderID, favoriteID)

        delivery.noteDragSessionStarted()
        externalSource.completeDrag(operation: .copy)
        XCTAssertEqual(transferStore.dragSessionsInFlight, 0)
        XCTAssertFalse(transferStore.hasVisibleActivity)
        XCTAssertEqual(shelfStore.items, [shelfItem])
        XCTAssertEqual(successfulDrops, 1)

        let reorderSource = DragSessionController(
            contents: DragOutContents(items: [draggedFavorite], topLevelIDs: []),
            store: shelfStore,
            settings: settings,
            recents: recents,
            delivery: delivery,
            policyExcludedItemIDs: [draggedFavorite.id],
            keepOnShelfWhenDropped: true,
            originatingFavoriteFolderID: favoriteID,
            onSuccessfulDrop: { successfulDrops += 1 }
        )
        reorderSource.acceptedByFolderCopy = true
        delivery.noteDragSessionStarted()
        reorderSource.completeDrag(operation: .copy)
        XCTAssertEqual(transferStore.dragSessionsInFlight, 0)
        XCTAssertEqual(successfulDrops, 1)
    }

    private func makeStore(
        opener: (any FavoriteFolderOpening)? = nil
    ) -> FavoriteFoldersStore {
        FavoriteFoldersStore(
            bookmarkService: BookmarkService(),
            opener: opener ?? FavoriteFolderOpenerSpy()
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenYoink-FavoriteFoldersTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryURLs.append(url)
        return url
    }
}

@MainActor
private final class FavoriteFolderOpenerSpy: FavoriteFolderOpening {
    var defaultApplication: URL?
    var applications: [URL] = []
    private(set) var openedFolderURLs: [URL] = []
    private(set) var applicationArguments: [URL?] = []
    var nextErrorMessage: String?

    func defaultApplicationURL(for folderURL: URL) -> URL? {
        defaultApplication
    }

    func applicationURLs(for folderURL: URL) -> [URL] {
        applications
    }

    func open(
        _ folderURL: URL,
        with applicationURL: URL?,
        completion: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        openedFolderURLs.append(folderURL.standardizedFileURL)
        applicationArguments.append(applicationURL)
        completion(nextErrorMessage)
    }
}
