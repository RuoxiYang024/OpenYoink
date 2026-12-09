import AppKit
import OpenYoinkModuleCore

@MainActor
final class ShelfKeyboardRouter {
    private let settings: SettingsStore
    private let store: ShelfStore
    private let interaction: ShelfInteractionState
    private let favoriteFoldersStore: FavoriteFoldersStore
    private let bookmarkService: BookmarkService
    private let notices: ShelfNoticeModel
    private let shelfActionRunner: ShelfActionRunner
    private let itemRecoveryController: ItemRecoveryController
    private let quickLookCoordinator: QuickLookCoordinator
    private let tempFileService: TempFileService
    private let hideShelf: (Bool) -> Void
    private let collapseIsland: (Bool) -> Void
    private let withUserRemoval: (() -> Bool) -> Bool
    private let openItem: @MainActor (ShelfItem, BookmarkService, TempFileService) -> Bool

    init(settings: SettingsStore,
         store: ShelfStore,
         interaction: ShelfInteractionState,
         favoriteFoldersStore: FavoriteFoldersStore,
         bookmarkService: BookmarkService,
         notices: ShelfNoticeModel,
         shelfActionRunner: ShelfActionRunner,
         itemRecoveryController: ItemRecoveryController,
         quickLookCoordinator: QuickLookCoordinator,
         tempFileService: TempFileService,
         hideShelf: @escaping (Bool) -> Void,
         collapseIsland: @escaping (Bool) -> Void,
         withUserRemoval: @escaping (() -> Bool) -> Bool,
         openItem: @escaping @MainActor (ShelfItem, BookmarkService, TempFileService) -> Bool = {
             ItemActions.open($0, bookmarkService: $1, tempFileService: $2)
         }) {
        self.settings = settings
        self.store = store
        self.interaction = interaction
        self.favoriteFoldersStore = favoriteFoldersStore
        self.bookmarkService = bookmarkService
        self.notices = notices
        self.shelfActionRunner = shelfActionRunner
        self.itemRecoveryController = itemRecoveryController
        self.quickLookCoordinator = quickLookCoordinator
        self.tempFileService = tempFileService
        self.hideShelf = hideShelf
        self.collapseIsland = collapseIsland
        self.withUserRemoval = withUserRemoval
        self.openItem = openItem
    }

    // MARK: - Item keyboard handling

    /// Complete keyboard path for the visible shelf. Focus remains independent
    /// from multi-selection; only Shift+Arrow extends selection.

    func handle(_ event: NSEvent, in sourcePanel: ShelfPanel, isIsland: Bool, module: IslandModuleID) -> Bool {
        if let editor = sourcePanel.firstResponder as? NSTextView, editor.isFieldEditor { return false }
        var modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        modifiers.subtract([.capsLock, .function, .numericPad])

        // The global summon shortcut is user-configurable and may equal one
        // of the fixed quick-action combinations below. In that case it keeps
        // priority; never execute a shelf action from the same key press.
        if settings.hotKeyEnabled,
           let globalShortcut = settings.hotKeyShortcut,
           HotKeyMonitor.matches(event, shortcut: globalShortcut) {
            return false
        }

        if event.keyCode == 53, modifiers.isEmpty {
            handleEscape(event: event, isIsland: isIsland, module: module)
            return true
        }

        if isIsland, module == .folders {
            return handleFavoriteFoldersKeyDown(event, modifiers: modifiers)
        }

        if modifiers == [.command, .option],
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            return performKeyboardAction(.copyPath)
        }
        if modifiers == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "j" {
            return performKeyboardAction(.revealInFinder, isIsland: isIsland)
        }
        if modifiers == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "s" {
            return performKeyboardAction(.share, relativeTo: sourcePanel.contentView, isIsland: isIsland)
        }

        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z":
                return store.undoLastRemoval()
            case "a":
                selectAllVisibleItems()
                return true
            case "c":
                return copyKeyboardItems()
            case "r":
                return performKeyboardAction(.revealInFinder, isIsland: isIsland)
            default:
                return false
            }
        }

        if modifiers.isEmpty || modifiers == .shift {
            let extending = modifiers == .shift
            let direction: ShelfArrowDirection?
            switch event.keyCode {
            case 123: direction = .left
            case 124: direction = .right
            case 125: direction = .down
            case 126: direction = .up
            default: direction = nil
            }
            if let direction {
                return moveKeyboardFocus(
                    direction,
                    extendingSelection: extending,
                    panelWidth: sourcePanel.frame.width,
                    isIsland: isIsland
                )
            }
        }

        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 49: // Space
            if event.isARepeat { return true }
            return quickLookCoordinator.toggle(
                contextItem: focusedItem(),
                origin: isIsland ? .island : .classic,
                behavior: .dismissIfVisible,
                triggeringEvent: event
            )
        case 36, 76: // Return / keypad Enter
            return openFocusedItem(isIsland: isIsland)
        case 51, 117: // Delete / Forward Delete
            return withUserRemoval { removeKeyboardItems() }
        default:
            return false
        }
    }

    private func handleEscape(event: NSEvent, isIsland: Bool, module: IslandModuleID) {
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if quickLookCoordinator.isPreviewing {
            quickLookCoordinator.dismiss(triggeringEvent: event)
        } else if isIsland, module == .folders {
            collapseIsland(animated)
        } else if interaction.isSelecting {
            interaction.isSelecting = false
            store.clearSelection()
        } else if isIsland {
            collapseIsland(animated)
        } else if interaction.expandedStackID != nil {
            interaction.exitStack()
        } else if !store.selection.isEmpty {
            store.clearSelection()
        } else {
            hideShelf(animated)
        }
    }

    private func handleFavoriteFoldersKeyDown(
        _ event: NSEvent,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if (modifiers == .command && key == "r")
            || (modifiers == [.command, .shift] && key == "j") {
            guard favoriteFoldersStore.revealSelectedInFinder() else { return false }
            collapseIsland(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            return true
        }
        if modifiers == .command && key == "z" {
            return favoriteFoldersStore.undoLastRemoval()
        }
        guard modifiers.isEmpty else { return false }
        let columnCount = FavoriteFoldersModuleView.columnCount(
            usesWideGrid: IslandGeometryResolver.foldersUseWideGrid(
                hasShelf: settings.isIslandModuleEnabled(.shelf)
            )
        )
        switch event.keyCode {
        case 49: // Space
            if event.isARepeat { return true }
            if quickLookCoordinator.isPreviewing {
                quickLookCoordinator.dismiss(triggeringEvent: event)
                return true
            }
            if quickLookCoordinator.shouldSuppressReopen(for: event) {
                return true
            }
            guard let selectedID = favoriteFoldersStore.selectedID,
                  let plan = favoriteFoldersStore.previewPlan(for: selectedID) else {
                return false
            }
            return quickLookCoordinator.toggle(
                descriptors: plan.descriptors,
                initialIndex: plan.initialIndex,
                origin: .island,
                kind: .favoriteFolders,
                behavior: .dismissIfVisible,
                triggeringEvent: event
            )
        case 123: return favoriteFoldersStore.selectRelative(delta: -1)
        case 124: return favoriteFoldersStore.selectRelative(delta: 1)
        case 125: return favoriteFoldersStore.selectRelative(delta: columnCount)
        case 126: return favoriteFoldersStore.selectRelative(delta: -columnCount)
        case 36, 76:
            guard favoriteFoldersStore.openSelected() else { return false }
            collapseIsland(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            return true
        case 51, 117: return favoriteFoldersStore.removeSelected()
        default:
            return false
        }
    }

    private func visibleKeyboardItems() -> [ShelfItem] {
        interaction.visibleItems(in: store.visibleItems)
    }

    private func focusedItem() -> ShelfItem? {
        let visible = visibleKeyboardItems()
        if let focusedItemID = interaction.focusedItemID,
           let item = visible.first(where: { $0.id == focusedItemID }) {
            return item
        }
        return nil
    }

    private func moveKeyboardFocus(_ direction: ShelfArrowDirection,
                                   extendingSelection: Bool,
                                   panelWidth: CGFloat,
                                   isIsland: Bool) -> Bool {
        let visible = visibleKeyboardItems()
        guard !visible.isEmpty else { return false }
        let currentIndex: Int
        if let focusedItemID = interaction.focusedItemID,
           let index = visible.firstIndex(where: { $0.id == focusedItemID }) {
            currentIndex = index
        } else if interaction.expandedStackID == nil,
                  let selected = visible.firstIndex(where: { store.selection.contains($0.id) }) {
            currentIndex = selected
        } else {
            currentIndex = 0
        }
        let columnCount = isIsland
            ? IslandGeometryResolver.shelfGridColumnCount(
                panelWidth: panelWidth,
                hasFolders: settings.isIslandModuleEnabled(.folders)
            )
            : ShelfLayoutEngine.columnCount(forPanelWidth: panelWidth)
        let destination = ShelfKeyboardNavigator.destinationIndex(
            currentIndex: currentIndex,
            itemCount: visible.count,
            columnCount: columnCount,
            direction: direction
        )
        interaction.focusedItemID = visible[destination].id
        if extendingSelection {
            let extendingIDs: Set<UUID> = [visible[currentIndex].id, visible[destination].id]
            if interaction.expandedStackID != nil {
                interaction.childSelection.formUnion(extendingIDs)
            } else {
                store.setSelection(store.selection.union(extendingIDs))
            }
        }
        return true
    }

    private func selectAllVisibleItems() {
        let visible = visibleKeyboardItems()
        guard !visible.isEmpty else { return }
        if interaction.expandedStackID != nil {
            interaction.childSelection = Set(visible.map(\.id))
        } else {
            store.selectAllVisible()
        }
        if interaction.focusedItemID == nil {
            interaction.focusedItemID = visible[0].id
        }
    }

    private func keyboardActionItems() -> [ShelfItem] {
        let visible = visibleKeyboardItems()
        if interaction.expandedStackID != nil {
            let selected = visible.filter { interaction.childSelection.contains($0.id) }
            if !selected.isEmpty { return selected }
        } else {
            let selected = visible.filter { store.selection.contains($0.id) }
            if !selected.isEmpty { return selected }
        }
        if interaction.isSelecting { return [] }
        guard let focusedItemID = interaction.focusedItemID,
              let focused = visible.first(where: { $0.id == focusedItemID }) else { return [] }
        return [focused]
    }

    private func copyKeyboardItems() -> Bool {
        let items = keyboardActionItems()
        guard !items.isEmpty else { return false }
        let result = ClipboardController.copy(
            items,
            bookmarkService: bookmarkService
        )
        notices.show(ClipboardController.statusMessage(for: result))
        return true
    }

    private func performKeyboardAction(_ action: ShelfAction,
                                       relativeTo anchorView: NSView? = nil,
                                       isIsland: Bool = false) -> Bool {
        let items = keyboardActionItems()
        guard !items.isEmpty, ShelfActionCatalog.canPerform(action, on: items) else {
            return false
        }
        let result = shelfActionRunner.perform(action, on: items, relativeTo: anchorView)
        if action == .revealInFinder, result.state == .completed, isIsland {
            collapseIsland(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        return true
    }

    private func openFocusedItem(isIsland: Bool) -> Bool {
        guard let item = focusedItem() else { return false }
        if interaction.isSelecting, interaction.expandedStackID == nil {
            store.toggleSelection(item.id)
            return true
        }
        if item.availability != .available {
            itemRecoveryController.recover(item)
            return true
        }
        if item.kind == .stack {
            if interaction.expandedStackID == item.id {
                interaction.exitStack()
            } else {
                interaction.enterStack(item)
            }
            return true
        }
        guard ItemActions.canOpen(item) else { return false }
        let opened = openItem(item, bookmarkService, tempFileService)
        if opened && isIsland {
            collapseIsland(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        return true
    }

    private func removeKeyboardItems() -> Bool {
        let items = keyboardActionItems()
        guard !items.isEmpty else { return false }
        let ids = Set(items.map(\.id))
        if let stackID = interaction.expandedStackID {
            guard store.removeChildrenForUser(ids: ids, fromStack: stackID) else { return false }
            interaction.childSelection.subtract(ids)
        } else {
            do {
                try store.removeBatchForUser(ids: ids)
            } catch {
                notices.show(String(localized: "Could not save a recovery copy. Nothing was removed."))
                return true
            }
        }
        interaction.normalize(for: store.items)
        quickLookCoordinator.refreshPreview(contextItem: focusedItem())
        return true
    }
}
