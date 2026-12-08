import SwiftUI

/// Unified single-screen Island dashboard: optional System Status bar on top,
/// side-by-side Quick Access (left) and always-visible Shelf (right) workspace
/// in the middle, and an independent full-width horizontal Focus strip at the bottom.
struct IslandDashboardView: View {
    @Environment(IslandActivityCoordinator.self) private var coordinator
    @Environment(IslandModuleRegistry.self) private var registry
    @Environment(FavoriteFoldersStore.self) private var favoriteFoldersStore
    @Environment(FavoriteFolderDropCoordinator.self) private var folderCopy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasSystem: Bool { registry.isEnabled(.system) }
    private var hasFolders: Bool { registry.isEnabled(.folders) }
    private var hasShelf: Bool { registry.isEnabled(.shelf) }
    private var hasTimer: Bool { registry.isEnabled(.timer) }
    private var workspaceHeight: CGFloat {
        IslandGeometryResolver.workspaceZoneHeight(
            hasFolders: hasFolders,
            hasShelf: hasShelf,
            favoriteFolderCount: favoriteFoldersStore.items.count,
            hasFavoriteNotice: favoriteFoldersStore.noticeMessage != nil,
            hasFavoriteCopyStatus: folderCopy.isCopying || folderCopy.message != nil
        )
    }
    private var hasWorkspace: Bool { workspaceHeight > 0 }
    private var timerHeight: CGFloat {
        IslandGeometryResolver.timerZoneHeight(hasTimer: hasTimer)
    }

    private var systemDetailsBinding: Binding<Bool> {
        Binding(
            get: { coordinator.isSystemDetailsExpanded },
            set: { coordinator.isSystemDetailsExpanded = $0 }
        )
    }

    var body: some View {
        VStack(spacing: IslandGeometryResolver.dashboardSectionSpacing) {
            if hasSystem {
                IslandCompactSystemBar(isExpanded: systemDetailsBinding)
            }

            if hasWorkspace {
                workspaceZone
                    .frame(height: workspaceHeight, alignment: .top)
                    .clipped()
            }

            if hasTimer {
                IslandCompactTimerCard(layout: .horizontal)
                    .frame(height: timerHeight, alignment: .top)
                    .clipped()
                    .transition(reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: coordinator.isSystemDetailsExpanded)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: workspaceHeight)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasFolders)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasShelf)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasTimer)
    }

    @ViewBuilder
    private var workspaceZone: some View {
        if hasFolders && hasShelf {
            GeometryReader { proxy in
                let spacing = IslandGeometryResolver.dashboardSectionSpacing
                let available = max(0, proxy.size.width - spacing)
                let leftWidth = (available * 0.5).rounded(.down)
                let rightWidth = max(0, available - leftWidth)
                HStack(alignment: .top, spacing: spacing) {
                    FavoriteFoldersModuleView(
                        isCompact: true,
                        usesWideGrid: IslandGeometryResolver.foldersUseWideGrid(hasShelf: true),
                        onInteract: { coordinator.focusedZone = .folders }
                    )
                    .frame(width: leftWidth, height: proxy.size.height, alignment: .top)
                    .clipped()

                    shelfCard
                        .frame(width: rightWidth, height: proxy.size.height, alignment: .top)
                        .clipped()
                }
            }
        } else if hasFolders {
            FavoriteFoldersModuleView(
                isCompact: true,
                usesWideGrid: IslandGeometryResolver.foldersUseWideGrid(hasShelf: false),
                onInteract: { coordinator.focusedZone = .folders }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        } else if hasShelf {
            shelfCard
        }
    }

    private var shelfCard: some View {
        ShelfView(
            presentationStyle: .island,
            onInteract: { coordinator.focusedZone = .shelf }
        )
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.042))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
