import SwiftUI

/// Unified single-screen Island dashboard merging System Status, Quick Access,
/// and Timer without multi-tab switching, plus an elastic bottom Shelf drawer
/// that appears only when items are staged or files are being dragged in.
struct IslandDashboardView: View {
    @Environment(ShelfStore.self) private var shelfStore
    @Environment(IslandActivityCoordinator.self) private var coordinator
    @Environment(IslandModuleRegistry.self) private var registry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasSystem: Bool { registry.isEnabled(.system) }
    private var hasFolders: Bool { registry.isEnabled(.folders) }
    private var hasTimer: Bool { registry.isEnabled(.timer) }
    private var middleHeight: CGFloat {
        IslandGeometryResolver.middleZoneHeight(hasFolders: hasFolders, hasTimer: hasTimer)
    }
    private var hasMiddle: Bool { middleHeight > 0 }
    private var hasShelf: Bool { registry.isEnabled(.shelf) }

    private var showsShelfDrawer: Bool {
        hasShelf && (
            !shelfStore.items.isEmpty
                || coordinator.isDraggingIntoIsland
                || (!hasSystem && !hasMiddle)
        )
    }

    private var systemDetailsBinding: Binding<Bool> {
        Binding(
            get: { coordinator.isSystemDetailsExpanded },
            set: { coordinator.isSystemDetailsExpanded = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            if hasSystem {
                IslandCompactSystemBar(isExpanded: systemDetailsBinding)
            }

            if hasMiddle {
                middleZone
                    .frame(height: middleHeight, alignment: .top)
                    .clipped()
            }

            if showsShelfDrawer {
                shelfDrawer
                    .transition(reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: showsShelfDrawer)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: coordinator.isSystemDetailsExpanded)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: hasTimer)
    }

    @ViewBuilder
    private var middleZone: some View {
        if hasFolders && hasTimer {
            GeometryReader { proxy in
                let spacing: CGFloat = 12
                let available = max(0, proxy.size.width - spacing)
                let leftWidth = (available * 0.5).rounded(.down)
                let rightWidth = max(0, available - leftWidth)
                HStack(alignment: .top, spacing: spacing) {
                    FavoriteFoldersModuleView(
                        isCompact: true,
                        usesWideGrid: false,
                        onInteract: { coordinator.focusedZone = .folders }
                    )
                    .frame(width: leftWidth, height: proxy.size.height, alignment: .top)
                    .clipped()

                    IslandCompactTimerCard()
                        .frame(width: rightWidth, height: proxy.size.height, alignment: .top)
                        .clipped()
                }
            }
        } else if hasFolders {
            FavoriteFoldersModuleView(
                isCompact: true,
                usesWideGrid: true,
                onInteract: { coordinator.focusedZone = .folders }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        } else if hasTimer {
            IslandCompactTimerCard()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
    }

    private var shelfDrawer: some View {
        ShelfView(
            presentationStyle: .island,
            onInteract: { coordinator.focusedZone = .shelf }
        )
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.036))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
