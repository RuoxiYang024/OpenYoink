import AppKit
import OSLog

@MainActor
final class ShelfImporter {
    private let logger = Log.make(category: "ShelfImport")
    private let shelfStore: ShelfStore
    private let bookmarkService: BookmarkService
    private let shelfWindowController: ShelfWindowController

    init(shelfStore: ShelfStore,
         bookmarkService: BookmarkService,
         shelfWindowController: ShelfWindowController) {
        self.shelfStore = shelfStore
        self.bookmarkService = bookmarkService
        self.shelfWindowController = shelfWindowController
    }

    // MARK: - Recent items re-add

    func readdRecent(_ entry: RecentEntry) {
        switch entry.kind {
        case .file, .folder, .image:
            guard let path = entry.path else { return }
            let item = DropImportCoordinator.makeFileBackedItem(
                for: URL(fileURLWithPath: path),
                displayName: entry.displayName,
                bookmarkService: bookmarkService,
                logger: logger
            )
            shelfStore.add(item)
        case .url:
            guard let urlString = entry.urlString else { return }
            shelfStore.add(ShelfItem(kind: .url,
                                     displayName: entry.displayName,
                                     urlString: urlString))
        case .text, .stack:
            return
        }
        shelfWindowController.showPreferredShelf(animated: true)
    }
}
