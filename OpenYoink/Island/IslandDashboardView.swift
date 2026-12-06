import SwiftUI

/// Unified single-screen Island dashboard merging System Status, Quick Access,
/// and Timer without multi-tab switching, plus an elastic bottom Shelf drawer
/// that appears only when items are staged or files are being dragged in.
struct IslandDashboardView: View {
    @Environment(ShelfStore.self) private var shelfStore
    @Environment(IslandActivityCoordinator.self) private var coordinator
    @Environment(IslandModuleRegistry.self) private var registry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShowingFocusHistory = false

    private var hasSystem: Bool { registry.isEnabled(.system) }
    private var hasFolders: Bool { registry.isEnabled(.folders) }
    private var hasTimer: Bool { registry.isEnabled(.timer) }
    private var hasMiddle: Bool { hasFolders || hasTimer }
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
        VStack(spacing: 10) {
            if hasSystem {
                IslandCompactSystemBar(isExpanded: systemDetailsBinding)
            }

            if hasMiddle {
                middleZone
                    .frame(height: 250)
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
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: isShowingFocusHistory)
        .onDisappear {
            isShowingFocusHistory = false
        }
        .onChange(of: hasTimer) { _, enabled in
            if !enabled { isShowingFocusHistory = false }
        }
    }

    @ViewBuilder
    private var middleZone: some View {
        if isShowingFocusHistory && hasTimer {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "chart.dots.scatter")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(red: 0.22, green: 0.86, blue: 0.48))
                    Text("Focus history")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                    Spacer(minLength: 4)
                    Button {
                        isShowingFocusHistory = false
                    } label: {
                        Label("Back to timer", systemImage: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background(Capsule().fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(IslandPressFeedbackStyle(reduceMotion: reduceMotion))
                }
                .padding(.horizontal, 4)
                .frame(height: 22)

                IslandFocusHistoryView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(6)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                    }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if hasFolders && hasTimer {
            GeometryReader { proxy in
                let spacing: CGFloat = 12
                let available = max(0, proxy.size.width - spacing)
                let leftWidth = (available * 0.54).rounded(.down)
                let rightWidth = max(0, available - leftWidth)
                HStack(spacing: spacing) {
                    FavoriteFoldersModuleView(
                        isCompact: true,
                        onInteract: { coordinator.focusedZone = .folders }
                    )
                    .frame(width: leftWidth, height: proxy.size.height)

                    IslandCompactTimerCard(onShowHistory: {
                        isShowingFocusHistory = true
                    })
                    .frame(width: rightWidth, height: proxy.size.height)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.985)))
        } else if hasFolders {
            FavoriteFoldersModuleView(
                isCompact: true,
                onInteract: { coordinator.focusedZone = .folders }
            )
        } else if hasTimer {
            IslandCompactTimerCard(onShowHistory: {
                isShowingFocusHistory = true
            })
        }
    }

    private var shelfDrawer: some View {
        VStack(spacing: 6) {
            Rectangle()
                .fill(IslandVisualStyle.hairline)
                .frame(height: 1)
                .accessibilityHidden(true)

            ShelfView(
                presentationStyle: .island,
                onInteract: { coordinator.focusedZone = .shelf }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.03))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(IslandVisualStyle.hairline, lineWidth: 0.75)
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}
