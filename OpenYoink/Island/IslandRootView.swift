import AppKit
import SwiftUI

struct IslandRootView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(ShelfStore.self) private var shelfStore
    @Environment(TransferStore.self) private var transferStore
    @Environment(IslandActivityCoordinator.self) private var coordinator
    @Environment(IslandModuleRegistry.self) private var registry
    @Environment(IslandModuleContainer.self) private var moduleContainer
    @Environment(IslandTimerStore.self) private var timerStore
    @Environment(SystemStatusModuleStore.self) private var systemStatusStore
    @Environment(FavoriteFoldersStore.self) private var favoriteFoldersStore
    @Environment(FavoriteFolderDropCoordinator.self) private var folderCopy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCompactHovering = false
    @State private var isCollapseControlHovering = false
    @State private var isSettingsControlHovering = false
    @State private var renderedSurfaceState: IslandSurfaceState = .compact
    @State private var activeSurfaceAnimation: UUID?
    @State private var requestedSurfaceTransitionID: UInt64 = 0

    var onPerformRecovery: ((RecoveryAction) -> Void)?
    var onOpenSettings: (() -> Void)?

    var body: some View {
        ZStack(alignment: .top) {
            if renderedSurfaceState.isExpanded {
                expandedContent
                    .frame(minWidth: 0,
                           maxWidth: coordinator.currentLayout?.expandedFrame.width,
                           minHeight: 0,
                           maxHeight: .infinity,
                           alignment: .top)
                    .transition(.asymmetric(
                        insertion: .modifier(
                            active: IslandSurfaceRevealModifier(
                                progress: 0,
                                opacity: 0.82,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: hasPhysicalNotch
                            ),
                            identity: IslandSurfaceRevealModifier(
                                progress: 1,
                                opacity: 1,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: hasPhysicalNotch
                            )
                        ),
                        removal: .modifier(
                            active: IslandSurfaceRevealModifier(
                                progress: 0,
                                opacity: 0,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: hasPhysicalNotch
                            ),
                            identity: IslandSurfaceRevealModifier(
                                progress: 1,
                                opacity: 1,
                                collapsedWidth: collapsedSurfaceWidth,
                                collapsedHeight: collapsedSurfaceHeight,
                                attachedToScreenTop: hasPhysicalNotch
                            )
                        )
                    ))
            } else {
                floatingAwareCompactContent
                    // Upper bounds only: a fixed size here becomes the hosting
                    // window's minimum size, and the floating idle dot needs
                    // the panel to shrink below the pill.
                    .frame(minWidth: 0,
                           maxWidth: coordinator.currentLayout?.compactFrame.width,
                           minHeight: 0,
                           maxHeight: coordinator.currentLayout?.compactFrame.height,
                           alignment: .top)
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: .opacity
                    ))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("island.root")
        .alert("File Already Exists", isPresented: Binding(
            get: { folderCopy.conflictName != nil },
            set: { if !$0 { folderCopy.decideConflict(.cancel) } }
        )) {
            Button("Keep Both") { folderCopy.decideConflict(.keepBoth) }
            Button("Skip") { folderCopy.decideConflict(.skip) }
            Button("Cancel Copy", role: .cancel) { folderCopy.decideConflict(.cancel) }
        } message: {
            Text((folderCopy.conflictName ?? "") + "\n" + String(localized: "The existing file will not be overwritten."))
        }
        .onChange(of: coordinator.surfaceTransitionID, initial: true) {
            renderSurface(coordinator.surfaceState)
        }
        .onChange(of: settings.islandModuleConfiguration, initial: true) {
            registry.apply(settings: settings)
            moduleContainer.apply(
                configuration: settings.islandModuleConfiguration,
                isActive: settings.islandEnabled
            )
            if !registry.isEnabled(coordinator.selectedModule),
               let fallback = registry.enabledDescriptors.first?.id {
                coordinator.selectedModule = fallback
            }
        }
        .onChange(of: coordinator.selectedModule) { samplingContextChanged() }
        .onChange(of: coordinator.surfaceState) { samplingContextChanged() }
    }

    private func renderSurface(_ state: IslandSurfaceState) {
        requestedSurfaceTransitionID = coordinator.surfaceTransitionID
        if reduceMotion {
            activeSurfaceAnimation = nil
            renderedSurfaceState = state
            coordinator.completeSurfaceTransition(requestedSurfaceTransitionID)
            return
        }
        guard renderedSurfaceState != state else {
            // A coalesced close/open/close may leave the same fold running.
            // Its real completion must still precede the host-window resize.
            if activeSurfaceAnimation == nil {
                coordinator.completeSurfaceTransition(requestedSurfaceTransitionID)
            }
            return
        }
        let animationID = UUID()
        activeSurfaceAnimation = animationID
        withAnimation(surfaceAnimation(for: state), completionCriteria: .removed) {
            renderedSurfaceState = state
        } completion: {
            guard activeSurfaceAnimation == animationID else { return }
            activeSurfaceAnimation = nil
            coordinator.completeSurfaceTransition(requestedSurfaceTransitionID)
        }
    }

    private func surfaceAnimation(for state: IslandSurfaceState) -> Animation {
        if state.isExpanded {
            return .smooth(
                duration: IslandMotion.expandContentDuration,
                extraBounce: 0
            )
        }
        return .smooth(
            duration: IslandMotion.collapseContentDuration,
            extraBounce: 0
        )
    }

    private func samplingContextChanged() {
        NotificationCenter.default.post(name: .openYoinkResourcePolicyDidChange, object: nil)
    }

    private var collapsedSurfaceHeight: CGFloat {
        coordinator.currentLayout?.compactFrame.height
            ?? IslandGeometryResolver.floatingCompactSize.height
    }

    private var collapsedSurfaceWidth: CGFloat {
        coordinator.currentLayout?.compactFrame.width
            ?? IslandGeometryResolver.floatingCompactSize.width
    }

    private var silentSystemSeverityColor: Color? {
        guard registry.isEnabled(.system) else { return nil }
        return systemStatusStore.snapshot.highestSeverity.indicatorColor
    }

    /// Displays without a notch can shrink the idle pill into a dot or hide
    /// it entirely. The window controller sizes the panel.
    private var floatingAwareCompactContent: some View {
        let presentation = hasPhysicalNotch ? .capsule : coordinator.floatingPresentation
        return ZStack(alignment: .top) {
            switch presentation {
            case .capsule:
                compactContent
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.5, anchor: .top)),
                        removal: .opacity.combined(with: .scale(scale: 0.08, anchor: .top))
                    ))
            case .dot:
                floatingIdleDot
                    .transition(.opacity.combined(with: .scale(scale: 0.3, anchor: .top)))
            case .hidden:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: presentation)
    }

    private var floatingIdleDot: some View {
        let activity = coordinator.primaryActivity()
        let ring = activity != nil
            ? activityTint(activity)
            : (silentSystemSeverityColor ?? .white)
        let diameter = IslandGeometryResolver.floatingDotDiameter
        return Circle()
            .fill(Color.black.opacity(0.92))
            .overlay {
                Circle().strokeBorder(
                    ring.opacity(activity == nil && silentSystemSeverityColor == nil ? 0.32 : 0.78),
                    lineWidth: 1
                )
            }
            .frame(width: diameter, height: diameter)
            .padding(.top, (IslandGeometryResolver.floatingDotHitSize.height - diameter) / 2)
            .accessibilityElement()
            .accessibilityLabel(Text(compactAccessibilityLabel))
            .accessibilityHint(Text("Open OpenYoink Island"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { coordinator.show(module: defaultOpenModule) }
    }

    private var compactContent: some View {
        ZStack {
            Button {
                coordinator.show(module: defaultOpenModule)
            } label: {
                if hasPhysicalNotch {
                    physicalNotchCompactContent
                } else {
                    HStack(spacing: 8) {
                        compactLeading
                        compactSummary
                        Spacer(minLength: 4)
                        compactTrailing
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(compactAccessibilityLabel))
            .accessibilityHint(Text("Open OpenYoink Island"))
            .help(Text("Open OpenYoink Island"))
        }
        // The panel keeps a transparent strip below the real camera housing so
        // clicking remains easy. Only the content above draws pixels.
        .contentShape(Rectangle())
        .background {
            if !hasPhysicalNotch {
                compactSurfaceShape
                    .fill(Color.black.opacity(0.94))
            }
        }
        .overlay {
            if !hasPhysicalNotch && compactIsHighlighted {
                compactSurfaceShape
                    .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
            } else if !hasPhysicalNotch {
                compactSurfaceShape
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
        }
        .onHover { hovering in
            if reduceMotion {
                isCompactHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    isCompactHovering = hovering
                }
            }
        }
    }

    private var physicalNotchCompactContent: some View {
        ZStack(alignment: .top) {
            Color.clear
            IslandSurfaceShape(attachedToScreenTop: true, cornerRadius: 11)
                .fill(Color.black)
                .frame(height: coordinator.currentLayout?.topInset ?? 32)
            HStack(spacing: 0) {
                compactLeading
                    .frame(width: IslandGeometryResolver.compactWingWidth)
                Spacer()
                    .frame(width: coordinator.currentLayout?.cameraHousingWidth ?? 0)
                compactTrailing
                    .frame(width: IslandGeometryResolver.compactWingWidth)
            }
            .frame(maxWidth: .infinity)
            .frame(height: coordinator.currentLayout?.topInset ?? 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var compactLeading: some View {
        let activity = coordinator.primaryActivity()
        Image(systemName: activity?.systemImage
              ?? defaultModuleDescriptor?.systemImage
              ?? "tray.full")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(activityTint(activity))
            .opacity(compactIsHighlighted || activity != nil ? 1 : 0.72)
            .overlay(alignment: .topTrailing) {
                if let tint = silentSystemSeverityColor {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                        .offset(x: 3, y: -2)
                }
            }
            .accessibilityHidden(true)
    }

    private var compactTrailing: some View {
        Group {
            if transferStore.hasVisibleActivity && !reduceMotion {
                ProgressView()
                    .controlSize(.mini)
            } else if case .running = timerStore.state {
                Text(timerStore.formattedRemaining)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else if registry.isEnabled(.shelf) {
                Text("\(shelfStore.items.count)")
                    .font(.caption.monospacedDigit().weight(.semibold))
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .opacity(compactIsHighlighted || coordinator.primaryActivity() != nil ? 1 : 0.72)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var compactSummary: some View {
        if let activity = coordinator.primaryActivity() {
            VStack(alignment: .leading, spacing: 0) {
                Text(activity.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if let detail = activity.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } else if registry.isEnabled(.system),
                  let cpu = systemStatusStore.snapshot.cpuUsage,
                  let used = systemStatusStore.snapshot.memoryUsedBytes,
                  let total = systemStatusStore.snapshot.memoryTotalBytes,
                  total > 0 {
            let memPct = Int((Double(used) / Double(total) * 100).rounded())
            HStack(spacing: 4) {
                Text("CPU \(Int((cpu * 100).rounded()))% · MEM \(memPct)%")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(systemStatusStore.snapshot.memorySeverity.indicatorColor ?? .white)
                if let tint = silentSystemSeverityColor {
                    Circle().fill(tint).frame(width: 5, height: 5)
                }
            }
        } else if registry.isEnabled(.folders), !favoriteFoldersStore.items.isEmpty {
            Text("Quick Access · \(favoriteFoldersStore.items.count)")
                .font(.caption2.weight(.semibold))
        } else {
            Text(String(localized: "OpenYoink Island"))
                .font(.caption.weight(.semibold))
        }
    }

    private var expandedContent: some View {
        VStack(spacing: 10) {
            if hasPhysicalNotch {
                physicalNotchTopStrip
            } else {
                floatingTopStrip
                    .padding(.top, 8)
                    .padding(.horizontal, 14)
            }
            expandedBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .contentShape(expandedSurfaceShape)
        .background {
            ZStack {
                Color.black
                LinearGradient(
                    colors: [Color.white.opacity(0.035), .clear],
                    startPoint: .top,
                    endPoint: .center
                )
            }
            .clipShape(expandedSurfaceShape)
        }
        .overlay {
            if !hasPhysicalNotch {
                expandedSurfaceShape
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
        }
        // A physical notch is attached to the display rather than floating
        // above it, so an elevation shadow reads as a translucent rectangle.
        // Keep elevation only for the fallback pill on displays without a notch.
        .shadow(color: hasPhysicalNotch ? .clear : .black.opacity(0.30),
                radius: hasPhysicalNotch ? 0 : 16,
                y: hasPhysicalNotch ? 0 : 8)
        .contextMenu {
            Button("Settings…") {
                openSettings()
            }
            Button(pinLabel) {
                coordinator.setPinned(coordinator.surfaceState != .pinned)
            }
            Button("Collapse Island") {
                coordinator.collapse()
            }
        }
    }

    @ViewBuilder
    private var expandedBody: some View {
        if coordinator.isShowingModuleLibrary {
            IslandModuleLibraryView(
                onOpenModule: { moduleID in
                    coordinator.selectedModule = moduleID
                    coordinator.isShowingModuleLibrary = false
                },
                onOpenSettings: openSettings
            )
        } else {
            IslandDashboardView()
        }
    }

    private var hasPhysicalNotch: Bool {
        coordinator.currentLayout?.hasPhysicalNotch == true
    }

    private var compactIsHighlighted: Bool {
        isCompactHovering || coordinator.isPointerHovering
    }

    private var compactSurfaceShape: IslandSurfaceShape {
        IslandSurfaceShape(attachedToScreenTop: hasPhysicalNotch, cornerRadius: 13)
    }

    private var expandedSurfaceShape: IslandSurfaceShape {
        IslandSurfaceShape(attachedToScreenTop: hasPhysicalNotch, cornerRadius: 26)
    }

    private var physicalNotchTopStrip: some View {
        let notchWidth = coordinator.currentLayout?.cameraHousingWidth ?? 0
        let notchHeight = coordinator.currentLayout?.topInset ?? 32
        let stripHeight = notchHeight
            + IslandGeometryResolver.physicalNotchClickExtension

        return ZStack(alignment: .top) {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    settingsButton(size: 24)
                    if case .running = timerStore.state {
                        Text(timerStore.formattedRemaining)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6)
                .frame(maxWidth: .infinity, alignment: .leading)

                Color.clear
                    .frame(width: notchWidth)
                    .allowsHitTesting(false)

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if registry.isEnabled(.shelf), !shelfStore.items.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "tray.full.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text("\(shelfStore.items.count)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white.opacity(0.68))
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    pinButton(size: 24)
                }
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(height: notchHeight)
            .padding(.horizontal, 8)

            // Explicit top-most collapse chin below the physical camera housing.
            Button {
                coordinator.collapse()
            } label: {
                VStack(spacing: 0) {
                    Color.clear.frame(height: notchHeight)
                    Capsule()
                        .fill(Color.white.opacity(isCollapseControlHovering ? 0.50 : 0.22))
                        .frame(width: 30, height: 3)
                        .padding(.top, 2)
                    Spacer(minLength: 0)
                }
                .frame(width: notchWidth, height: stripHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if reduceMotion {
                    isCollapseControlHovering = hovering
                } else {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isCollapseControlHovering = hovering
                    }
                }
            }
            .accessibilityLabel(Text("Collapse Island"))
            .help(Text("Collapse Island"))
        }
        .frame(height: stripHeight)
    }

    private var floatingTopStrip: some View {
        HStack(spacing: 8) {
            settingsButton(size: 24)

            HStack(spacing: 5) {
                Text("OpenYoink")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))
                if let tint = silentSystemSeverityColor {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                }
            }

            Spacer(minLength: 4)

            if registry.isEnabled(.shelf), !shelfStore.items.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("\(shelfStore.items.count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.68))
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }

            pinButton(size: 24)

            Button {
                coordinator.collapse()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Collapse Island"))
            .help(Text("Collapse Island"))
        }
        .frame(height: 30)
    }

    private func pinButton(size: CGFloat) -> some View {
        let isPinned = coordinator.surfaceState == .pinned
        return Button {
            coordinator.setPinned(!isPinned)
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isPinned ? Color.accentColor : Color.white.opacity(0.72))
                .frame(width: size, height: size)
                .background(Circle().fill(isPinned
                                          ? Color.accentColor.opacity(0.18)
                                          : Color.white.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(pinLabel))
        .help(Text(pinLabel))
    }

    private func settingsButton(size: CGFloat) -> some View {
        let isActive = coordinator.isShowingModuleLibrary
        return Button {
            coordinator.isShowingModuleLibrary.toggle()
        } label: {
            Image(systemName: isActive ? "xmark" : "gearshape")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isActive
                                 ? Color.accentColor
                                 : Color.white.opacity(isSettingsControlHovering ? 1 : 0.72))
                .frame(width: size, height: size)
                .background {
                    Circle().fill(isActive
                                  ? Color.accentColor.opacity(0.18)
                                  : Color.white.opacity(isSettingsControlHovering ? 0.14 : 0.07))
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if reduceMotion {
                isSettingsControlHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    isSettingsControlHovering = hovering
                }
            }
        }
        .accessibilityLabel(Text("Module Library"))
        .help(Text("Module Library"))
    }

    private func openSettings() {
        // The Island panel intentionally sits above ordinary app windows.
        // Collapse it before presenting Settings so it cannot cover the
        // controls the user just asked to reach.
        coordinator.collapse()
        onOpenSettings?()
    }

    private var pinLabel: String {
        coordinator.surfaceState == .pinned
            ? String(localized: "Unpin Island")
            : String(localized: "Pin Island")
    }

    private var compactAccessibilityLabel: String {
        if let activity = coordinator.primaryActivity() {
            return [activity.title, activity.detail].compactMap { $0 }.joined(separator: ", ")
        }
        if registry.isEnabled(.shelf) {
            return String(localized: "OpenYoink Island, \(shelfStore.items.count) shelf items")
        }
        return String(localized: "OpenYoink Island")
    }

    private var defaultModuleDescriptor: IslandModuleDescriptor? {
        if registry.isEnabled(coordinator.selectedModule) {
            return registry.descriptors.first { $0.id == coordinator.selectedModule }
        }
        return registry.enabledDescriptors.first
    }

    private var defaultOpenModule: IslandModuleID {
        if let activity = coordinator.primaryActivity(), registry.isEnabled(activity.moduleID) {
            return activity.moduleID
        }
        return defaultModuleDescriptor?.id ?? .shelf
    }

    private func activityTint(_ activity: IslandActivity?) -> Color {
        switch activity?.priority {
        case .criticalBattery: return .red
        case .systemWarning: return .orange
        case .timerFinished: return .orange
        case .transfer, .userDrag: return .accentColor
        default: return .white
        }
    }
}
