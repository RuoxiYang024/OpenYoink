import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FavoriteFoldersModuleView: View {
    static func columnCount(usesWideGrid: Bool) -> Int {
        IslandGeometryResolver.folderGridColumnCount(usesWideGrid: usesWideGrid)
    }

    var isCompact = false
    var usesWideGrid = false
    var onInteract: (() -> Void)?

    @Environment(FavoriteFoldersStore.self) private var store
    @Environment(FavoriteFolderDropCoordinator.self) private var copyCoordinator
    @Environment(DropTargetState.self) private var dropTargetState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var addPanel: NSOpenPanel?
    @State private var isAddButtonHovering = false
    @State private var isClearButtonHovering = false
    @State private var isUndoButtonHovering = false
    @State private var renameTargetID: UUID?
    @State private var renameText = ""

    private var columns: [GridItem] {
        let minimum: CGFloat = isCompact ? 112 : 120
        let spacing: CGFloat = 8
        return Array(
            repeating: GridItem(.flexible(minimum: minimum), spacing: spacing),
            count: Self.columnCount(usesWideGrid: usesWideGrid)
        )
    }

    var body: some View {
        VStack(spacing: isCompact ? 12 : 10) {
            if isCompact {
                compactHeader
            } else {
                fullHeader
            }

            if let noticeMessage = store.noticeMessage {
                notice(message: noticeMessage, isError: store.noticeIsError)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if copyCoordinator.isCopying {
                HStack(spacing: 6) {
                    ProgressView(value: Double(copyCoordinator.completed), total: Double(max(1, copyCoordinator.total)))
                    Text("\(copyCoordinator.completed)/\(copyCoordinator.total)")
                        .font(.system(size: 10).monospacedDigit())
                    Button("Cancel") { copyCoordinator.cancelCopy() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                }
            } else if let message = copyCoordinator.message {
                Text(message)
                    .font(isCompact ? .system(size: 9.5) : .caption)
                    .foregroundStyle(IslandVisualStyle.secondaryText)
                    .lineLimit(isCompact ? 1 : 2)
            }

            if store.items.isEmpty {
                if isCompact {
                    VStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.white.opacity(0.30))
                        Text("No favorites")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.76))
                        Text("Add files or folders you open often.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.42))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    IslandEmptyState(
                        title: "No favorites",
                        message: "Add files or folders you open often.",
                        systemImage: "folder.badge.plus"
                    )
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(store.items) { item in
                            FavoriteFolderTile(
                                item: item,
                                isSelected: store.selectedID == item.id,
                                isUnavailable: store.isUnavailable(item.id),
                                isCompact: isCompact,
                                onInteract: onInteract,
                                onRename: {
                                    renameText = item.displayName
                                    renameTargetID = item.id
                                }
                            )
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                copyCoordinator.tileFrames[item.id] = $0
                            }
                            .onDisappear { copyCoordinator.tileFrames.removeValue(forKey: item.id) }
                        }
                    }
                    .padding(.vertical, 1)
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84),
                        value: store.items.map(\.id)
                    )
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { copyCoordinator.viewport = $0 }
                .onDisappear { copyCoordinator.viewport = .zero }
            }
        }
        .padding(isCompact ? 14 : 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            if isCompact {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        copyCoordinator.target == .addFavorite
                            ? Color.accentColor.opacity(0.11)
                            : Color.white.opacity(0.042)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                copyCoordinator.target == .addFavorite
                                    ? Color.accentColor.opacity(0.85)
                                    : copyCoordinator.target != nil
                                        ? Color.accentColor.opacity(0.40)
                                        : IslandVisualStyle.hairline,
                                lineWidth: copyCoordinator.target == .addFavorite
                                    ? 1.75
                                    : (copyCoordinator.target != nil ? 1 : 0.75)
                            )
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isCompact ? 12 : 8, style: .continuous))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { copyCoordinator.addFrame = $0 }
        .onDisappear {
            copyCoordinator.tileFrames.removeAll()
            copyCoordinator.viewport = .zero
            copyCoordinator.addFrame = .zero
            copyCoordinator.resetTarget()
        }
        .overlay {
            if !isCompact && (copyCoordinator.target == .addFavorite
                              || (copyCoordinator.target == nil && dropTargetState.isTargeted)) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.08))
                    }
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16),
                   value: store.noticeMessage)
        .alert("Rename Favorite", isPresented: renameAlertPresented) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {
                renameTargetID = nil
            }
            Button("Save") {
                if let renameTargetID {
                    store.rename(renameTargetID, to: renameText)
                }
                renameTargetID = nil
            }
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("Quick Access")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            if !store.items.isEmpty {
                Text("\(store.items.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.48))
            }
            Spacer(minLength: 4)
            if store.canUndoRemoval {
                headerActionButton(
                    symbol: "arrow.uturn.backward",
                    size: 24,
                    iconSize: 10.5,
                    isHovering: $isUndoButtonHovering,
                    isDestructive: false,
                    label: "Undo Remove",
                    identifier: "favorites.undoRemoval"
                ) {
                    onInteract?()
                    _ = store.undoLastRemoval()
                }
            }
            if !store.items.isEmpty {
                headerActionButton(
                    symbol: "xmark.bin",
                    size: 24,
                    iconSize: 10.5,
                    isHovering: $isClearButtonHovering,
                    isDestructive: true,
                    label: "Clear Quick Access",
                    identifier: "favorites.clear"
                ) {
                    onInteract?()
                    store.removeAll()
                }
            }
            Button(action: chooseFolders) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 24, height: 24)
                    .background {
                        Circle()
                            .fill(Color.accentColor.opacity(isAddButtonHovering ? 1 : 0.88))
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isAddButtonHovering = $0 }
            .accessibilityLabel(Text("Add files or folders"))
            .help(Text("Add files or folders"))
        }
        .frame(height: 24)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.canUndoRemoval)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.items.isEmpty)
    }

    private func headerActionButton(
        symbol: String,
        size: CGFloat,
        iconSize: CGFloat,
        isHovering: Binding<Bool>,
        isDestructive: Bool,
        label: LocalizedStringKey,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            isHovering.wrappedValue = false
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(
                    isDestructive && isHovering.wrappedValue
                        ? Color.red.opacity(0.95)
                        : Color.white.opacity(isHovering.wrappedValue ? 0.92 : 0.60)
                )
                .frame(width: size, height: size)
                .background {
                    Circle().fill(
                        isDestructive && isHovering.wrappedValue
                            ? Color.red.opacity(0.18)
                            : Color.white.opacity(isHovering.wrappedValue ? 0.14 : 0.07)
                    )
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering.wrappedValue = $0 }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
        .help(Text(label))
        .transition(.opacity.combined(with: .scale(scale: 0.85)))
    }

    private var fullHeader: some View {
        IslandModuleHeader(
            title: "Quick Access",
            subtitle: headerSubtitle,
            systemImage: "folder"
        )
        .overlay(alignment: .trailing) {
            HStack(spacing: 6) {
                if store.canUndoRemoval {
                    headerActionButton(
                        symbol: "arrow.uturn.backward",
                        size: 28,
                        iconSize: 11.5,
                        isHovering: $isUndoButtonHovering,
                        isDestructive: false,
                        label: "Undo Remove",
                        identifier: "favorites.undoRemoval"
                    ) {
                        onInteract?()
                        _ = store.undoLastRemoval()
                    }
                }
                if !store.items.isEmpty {
                    headerActionButton(
                        symbol: "xmark.bin",
                        size: 28,
                        iconSize: 11.5,
                        isHovering: $isClearButtonHovering,
                        isDestructive: true,
                        label: "Clear Quick Access",
                        identifier: "favorites.clear"
                    ) {
                        onInteract?()
                        store.removeAll()
                    }
                }
                Button(action: chooseFolders) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 30, height: 30)
                        .background {
                            Circle()
                                .fill(Color.accentColor.opacity(isAddButtonHovering ? 1 : 0.9))
                                .overlay {
                                    Circle()
                                        .strokeBorder(Color.white.opacity(0.3), lineWidth: 1)
                                }
                                .shadow(
                                    color: Color.accentColor.opacity(isAddButtonHovering ? 0.45 : 0.3),
                                    radius: isAddButtonHovering ? 6 : 4,
                                    y: 2
                                )
                        }
                        .contentShape(Circle())
                        .scaleEffect(isAddButtonHovering ? 1.06 : 1)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isAddButtonHovering = hovering
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14),
                           value: isAddButtonHovering)
                .accessibilityLabel(Text("Add files or folders"))
                .help(Text("Add files or folders"))
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.canUndoRemoval)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.items.isEmpty)
        }
    }

    private var headerSubtitle: String {
        if store.items.isEmpty { return String(localized: "Files & folders") }
        return String(localized: "Files & folders") + " · \(store.items.count)"
    }

    private var renameAlertPresented: Binding<Bool> {
        Binding(
            get: { renameTargetID != nil },
            set: { presented in
                if !presented { renameTargetID = nil }
            }
        )
    }

    private func notice(message: String, isError: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
            Text(message)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(IslandVisualStyle.secondaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                store.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.055))
        }
    }

    private func chooseFolders() {
        guard addPanel == nil else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add to Quick Access")
        panel.prompt = String(localized: "Add")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        addPanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            Task { @MainActor in
                addPanel = nil
                guard response == .OK else { return }
                _ = store.addFolders(panel.urls)
            }
        }
    }
}

private struct FavoriteFolderTile: View {
    @Environment(FavoriteFoldersStore.self) private var store
    @Environment(FavoriteFolderDropCoordinator.self) private var copyCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shelfHideAction) private var shelfHideAction
    @Environment(\.panelFocusAction) private var panelFocusAction
    @Environment(\.dragOutController) private var dragOutController
    @Environment(\.quickLookCoordinator) private var quickLookCoordinator

    @State private var isHovering = false
    @State private var isRemoveHovering = false
    @State private var activePanel: NSOpenPanel?

    let item: FavoriteFolder
    let isSelected: Bool
    let isUnavailable: Bool
    let isCompact: Bool
    let onInteract: (() -> Void)?
    let onRename: () -> Void

    var body: some View {
        HStack(spacing: isCompact ? 8 : 10) {
            Image(systemName: iconSystemName)
                .font(.system(size: isCompact ? 19 : 23, weight: .medium))
                .foregroundStyle(isUnavailable ? Color.orange : Color.accentColor)
                .frame(width: isCompact ? 24 : 30)

            VStack(alignment: .leading, spacing: isCompact ? 2 : 3) {
                Text(item.displayName)
                    .font(.system(size: isCompact ? 11.5 : 11, weight: .semibold))
                    .foregroundStyle(IslandVisualStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(isUnavailable
                     ? String(localized: "Unavailable")
                     : item.parentDisplayName)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(isUnavailable ? Color.orange.opacity(0.88)
                                     : IslandVisualStyle.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, isCompact ? 9 : 10)
        .frame(maxWidth: .infinity,
               minHeight: isCompact ? 48 : 56,
               maxHeight: isCompact ? 48 : 56)
        .background(tileBackground)
        .overlay(tileBorder)
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            if !isUnavailable, let dragOutController {
                CardDragSourceBridge(
                    itemID: item.id,
                    onClick: { _ in
                        onInteract?()
                        panelFocusAction?()
                        store.select(item.id)
                    },
                    onDoubleClick: {
                        onInteract?()
                        store.select(item.id)
                        if store.open(item.id) {
                            shelfHideAction?()
                        }
                    },
                    onDragBegin: { sourceView, event in
                        onInteract?()
                        panelFocusAction?()
                        store.select(item.id)
                        guard let shelfItem = store.dragShelfItem(for: item.id) else { return }
                        dragOutController.beginFavoriteDrag(
                            item: shelfItem,
                            favoriteID: item.id,
                            from: sourceView,
                            event: event
                        )
                    }
                )
            }
        }
        .overlay(alignment: .topTrailing) { removeButton }
        .onHover { hovering in
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.13)) { isHovering = hovering }
            }
            if !hovering { isRemoveHovering = false }
        }
        .contextMenu { contextMenu }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard isUnavailable || dragOutController == nil else { return }
            onInteract?()
            store.select(item.id)
            if store.open(item.id) {
                shelfHideAction?()
            }
        })
        .simultaneousGesture(TapGesture(count: 1).onEnded {
            guard isUnavailable || dragOutController == nil else { return }
            onInteract?()
            panelFocusAction?()
            store.select(item.id)
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.displayName))
        .accessibilityValue(Text(isUnavailable ? "Unavailable" : item.parentDisplayName))
        .accessibilityHint(Text("Double-click to open"))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityActions {
            Button("Remove from Quick Access") {
                onInteract?()
                store.remove(item.id)
            }
        }
        .help(Text(item.lastKnownPath))
    }

    private var removeButton: some View {
        let size: CGFloat = isCompact ? 18 : 22
        return Button {
            onInteract?()
            store.remove(item.id)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: isCompact ? 7.5 : 8, weight: .bold))
                .foregroundStyle(isRemoveHovering ? Color.white : Color.white.opacity(0.76))
                .frame(width: size, height: size)
                .background {
                    Circle().fill(
                        isRemoveHovering
                            ? Color.red.opacity(0.85)
                            : Color.black.opacity(0.78)
                    )
                }
                .overlay {
                    Circle().strokeBorder(
                        isRemoveHovering
                            ? Color.red.opacity(0.45)
                            : Color.white.opacity(0.16),
                        lineWidth: 0.5
                    )
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(isCompact ? 3 : 4)
        .opacity(isHovering ? 1 : 0)
        .allowsHitTesting(isHovering)
        .onHover { isRemoveHovering = $0 }
        .help(Text("Remove from Quick Access"))
        .accessibilityLabel(Text("Remove from Quick Access"))
        .accessibilityIdentifier("favorites.item.\(item.id.uuidString).remove")
    }

    private var isDropHighlighted: Bool {
        copyCoordinator.target == .folder(item.id) || copyCoordinator.target == .reorder(item.id)
    }

    private var tileBackground: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(isSelected || isDropHighlighted
                  ? IslandVisualStyle.selectedFill
                  : Color.white.opacity(isHovering ? 0.075 : 0.045))
    }

    private var tileBorder: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(
                isUnavailable ? Color.orange.opacity(0.42)
                    : isSelected || isDropHighlighted ? Color.accentColor.opacity(0.62)
                    : IslandVisualStyle.hairline,
                lineWidth: 1
            )
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Quick Look") {
            onInteract?()
            store.select(item.id)
            guard let plan = store.previewPlan(for: item.id) else { return }
            quickLookCoordinator?.toggle(
                descriptors: plan.descriptors,
                initialIndex: plan.initialIndex,
                origin: .island,
                kind: .favoriteFolders,
                behavior: .switchOrToggle
            )
        }
        .disabled(quickLookCoordinator == nil || isUnavailable)

        Button("Open") {
            store.select(item.id)
            if store.open(item.id) {
                shelfHideAction?()
            }
        }

        Button("Reveal in Finder") {
            onInteract?()
            store.select(item.id)
            if store.revealInFinder(item.id) {
                shelfHideAction?()
            }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(isUnavailable)

        Menu("Open With") {
            let applications = store.applicationURLs(for: item.id)
            let defaultApplication = store.defaultApplicationURL(for: item.id)
            ForEach(applications, id: \.self) { applicationURL in
                Button {
                    if store.open(item.id, with: applicationURL) {
                        shelfHideAction?()
                    }
                } label: {
                    Text(applicationName(
                        applicationURL,
                        isDefault: applicationURL == defaultApplication
                    ))
                }
            }
            if applications.isEmpty {
                Text("No compatible applications")
            }
            Divider()
            Button("Choose Application…") { chooseApplication() }
        }

        Divider()
        Button("Rename…", action: onRename)
        Button("Locate Again…") { locateAgain() }
        Divider()
        Button("Remove Favorite", role: .destructive) {
            store.remove(item.id)
        }
    }

    private func applicationName(_ url: URL, isDefault: Bool) -> String {
        let name = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return isDefault ? name + " " + String(localized: "(Default)") : name
    }

    private func chooseApplication() {
        guard activePanel == nil else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose an Application")
        panel.prompt = String(localized: "Open")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        activePanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            Task { @MainActor in
                activePanel = nil
                guard response == .OK, let applicationURL = panel.url else { return }
                if store.open(item.id, with: applicationURL) {
                    shelfHideAction?()
                }
            }
        }
    }

    private var iconSystemName: String {
        if isUnavailable {
            return item.isDirectory ? "folder.badge.questionmark" : "questionmark.app.dashed"
        }
        if item.isDirectory { return "folder.fill" }
        return item.lastKnownPath.lowercased().hasSuffix(".app") ? "app.fill" : "doc.fill"
    }

    private func locateAgain() {
        guard activePanel == nil else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Locate Favorite")
        panel.prompt = String(localized: "Reconnect")
        panel.directoryURL = URL(fileURLWithPath: item.lastKnownPath, isDirectory: item.isDirectory)
            .deletingLastPathComponent()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        activePanel = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            Task { @MainActor in
                activePanel = nil
                guard response == .OK, let url = panel.url else { return }
                _ = store.relocate(item.id, to: url)
            }
        }
    }
}
