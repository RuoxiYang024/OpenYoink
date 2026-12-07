import AppKit

/// Pure geometry and gating policy for Side Shelf hover reveal & exit collapse.
/// Shared between `ClassicShelfHoverController` and unit tests.
enum ClassicShelfHoverPolicy {
    static let edgeHoverThickness: CGFloat = 10
    static let edgeHoverMinHeight: CGFloat = 120
    static let keepExpandedMargin: CGFloat = 12
    /// Past the physical screen edge so pointers clamped at `maxX` or `minX`
    /// still pass `CGRect.contains`.
    static let screenEdgeOvershoot: CGFloat = 4

    static func canHoverReveal(
        classicShelfEnabled: Bool,
        hoverRevealEnabled: Bool,
        position: SettingsStore.ShelfPosition
    ) -> Bool {
        classicShelfEnabled && hoverRevealEnabled && position != .custom
    }

    static func shouldMonitor(
        classicShelfEnabled: Bool,
        hoverRevealEnabled: Bool,
        hoverCollapseEnabled: Bool,
        position: SettingsStore.ShelfPosition
    ) -> Bool {
        guard classicShelfEnabled else { return false }
        return (hoverRevealEnabled && position != .custom) || hoverCollapseEnabled
    }

    /// Hit zone along the attached screen edge (centered on the edge tab's
    /// vertical offset) that reveals the hidden Side Shelf on pointer dwell.
    static func hoverActivationRect(
        position: SettingsStore.ShelfPosition,
        edgeOffset: CGFloat,
        edgeTabEnabled: Bool,
        screenFrame: CGRect,
        visibleFrame: CGRect
    ) -> CGRect? {
        guard let tabFrame = ShelfLayoutEngine.edgeTabFrame(
            position: position,
            offset: edgeOffset,
            visibleFrame: visibleFrame
        ) else {
            return nil
        }

        let targetHeight = min(
            visibleFrame.height,
            max(tabFrame.height + 24, edgeHoverMinHeight)
        )
        let unclampedMinY = tabFrame.midY - targetHeight / 2
        let minY = min(
            max(unclampedMinY, visibleFrame.minY),
            visibleFrame.maxY - targetHeight
        )

        switch position {
        case .left:
            let minX = min(screenFrame.minX, tabFrame.minX) - screenEdgeOvershoot
            let innerEdge = edgeTabEnabled
                ? max(tabFrame.maxX + 4, screenFrame.minX + edgeHoverThickness)
                : screenFrame.minX + edgeHoverThickness
            return CGRect(x: minX, y: minY, width: innerEdge - minX, height: targetHeight)
        case .right:
            let innerEdge = edgeTabEnabled
                ? min(tabFrame.minX - 4, screenFrame.maxX - edgeHoverThickness)
                : screenFrame.maxX - edgeHoverThickness
            let maxX = max(screenFrame.maxX, tabFrame.maxX) + screenEdgeOvershoot
            return CGRect(x: innerEdge, y: minY, width: maxX - innerEdge, height: targetHeight)
        case .custom:
            return nil
        }
    }

    /// Region that keeps the visible Side Shelf open while hovered: includes
    /// the panel plus a small edge tolerance and bridges flush to the attached
    /// screen edge so moving back from the screen border never triggers collapse.
    static func keepExpandedFrame(
        panelFrame: CGRect,
        position: SettingsStore.ShelfPosition,
        screenFrame: CGRect,
        margin: CGFloat = keepExpandedMargin
    ) -> CGRect {
        var minX = panelFrame.minX - margin
        var maxX = panelFrame.maxX + margin
        let minY = panelFrame.minY - margin
        let maxY = panelFrame.maxY + margin
        switch position {
        case .left:
            minX = min(minX, screenFrame.minX - screenEdgeOvershoot)
        case .right:
            maxX = max(maxX, screenFrame.maxX + screenEdgeOvershoot)
        case .custom:
            break
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Manages optional hover-to-reveal and hover-exit auto-collapse for the
/// Classic Side Shelf without interfering with drag-driven sessions, Quick Look,
/// context menus, search input, or edge-tab repositioning.
@MainActor
final class ClassicShelfHoverController: NSObject {
    private let panel: ShelfPanel
    private let appState: AppState
    private let settings: SettingsStore
    private let dropTargetState: DropTargetState
    private let transferStore: TransferStore
    private let dragStartMonitor: DragStartMonitor
    private let quickLookCoordinator: QuickLookCoordinator
    private let activePanelFrame: @MainActor () -> NSRect
    private let onReveal: @MainActor () -> Void
    private let onCollapse: @MainActor () -> Void

    private lazy var pointerMonitor = EventMonitor(
        matching: [.mouseMoved, .leftMouseDown, .leftMouseUp],
        capture: { MouseEventSample($0) },
        handler: { [weak self] in self?.handlePointerEvent($0) }
    )

    private var hoverRevealTask: Task<Void, Never>?
    private var hoverCollapseTask: Task<Void, Never>?
    /// A deliberate dismiss suppresses hover reveal until the pointer leaves
    /// the edge activation zone, preventing immediate bounce-back.
    private var isHoverRevealSuppressed = false
    /// When opened remotely (hotkey, menu bar, or immediate drag while cursor
    /// is elsewhere), wait for the pointer to enter before auto-collapsing.
    private var requiresPointerEntryBeforeAutoCollapse = false

    init(
        panel: ShelfPanel,
        appState: AppState,
        settings: SettingsStore,
        dropTargetState: DropTargetState,
        transferStore: TransferStore,
        dragStartMonitor: DragStartMonitor,
        quickLookCoordinator: QuickLookCoordinator,
        activePanelFrame: @escaping @MainActor () -> NSRect,
        onReveal: @escaping @MainActor () -> Void,
        onCollapse: @escaping @MainActor () -> Void
    ) {
        self.panel = panel
        self.appState = appState
        self.settings = settings
        self.dropTargetState = dropTargetState
        self.transferStore = transferStore
        self.dragStartMonitor = dragStartMonitor
        self.quickLookCoordinator = quickLookCoordinator
        self.activePanelFrame = activePanelFrame
        self.onReveal = onReveal
        self.onCollapse = onCollapse
        super.init()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func applySettings() {
        let shouldRun = ClassicShelfHoverPolicy.shouldMonitor(
            classicShelfEnabled: settings.classicShelfEnabled,
            hoverRevealEnabled: settings.classicHoverRevealEnabled,
            hoverCollapseEnabled: settings.classicHoverCollapseEnabled,
            position: settings.shelfPosition
        )
        if shouldRun {
            pointerMonitor.start()
            if !settings.classicHoverRevealEnabled || settings.shelfPosition == .custom {
                cancelRevealTask()
            }
            if !settings.classicHoverCollapseEnabled {
                cancelCollapseTask()
            } else if appState.isShelfVisible {
                updateHoverAutoCollapse(at: NSEvent.mouseLocation)
            }
        } else {
            stop()
        }
    }

    func stop() {
        pointerMonitor.stop()
        cancelRevealTask()
        cancelCollapseTask()
        isHoverRevealSuppressed = false
        requiresPointerEntryBeforeAutoCollapse = false
    }

    func noteShelfShown(at point: CGPoint = NSEvent.mouseLocation) {
        cancelRevealTask()
        cancelCollapseTask()
        isHoverRevealSuppressed = false
        let keepFrame = currentKeepExpandedFrame(for: point)
        requiresPointerEntryBeforeAutoCollapse = !keepFrame.contains(point)
    }

    func noteShelfHidden(suppressHoverUntilPointerExit: Bool) {
        cancelRevealTask()
        cancelCollapseTask()
        requiresPointerEntryBeforeAutoCollapse = false
        isHoverRevealSuppressed = suppressHoverUntilPointerExit
    }

    // MARK: - Pointer handling

    private func handlePointerEvent(_ sample: MouseEventSample) {
        guard settings.classicShelfEnabled else { return }
        let point = sample.location
        switch sample.type {
        case .leftMouseDown:
            cancelRevealTask()
            if appState.isShelfVisible, !panel.frame.contains(point) {
                panel.dismissActiveFieldEditor()
            }
        case .leftMouseUp:
            if appState.isShelfVisible {
                updateHoverAutoCollapse(at: point)
            }
        case .mouseMoved:
            if appState.isShelfVisible {
                cancelRevealTask()
                updateHoverAutoCollapse(at: point)
            } else {
                cancelCollapseTask()
                updateHoverReveal(at: point)
            }
        default:
            break
        }
    }

    private func updateHoverReveal(at point: CGPoint) {
        let inActivationZone = isInHoverActivationZone(point)
        if !inActivationZone {
            isHoverRevealSuppressed = false
            cancelRevealTask()
            return
        }
        guard ClassicShelfHoverPolicy.canHoverReveal(
            classicShelfEnabled: settings.classicShelfEnabled,
            hoverRevealEnabled: settings.classicHoverRevealEnabled,
            position: settings.shelfPosition
        ),
              !isHoverRevealSuppressed,
              !appState.isEdgeTabBeingDragged,
              !isLeftMouseButtonDown(),
              !dragStartMonitor.isDragInProgress else {
            cancelRevealTask()
            return
        }
        guard hoverRevealTask == nil else { return }
        let delay = settings.classicHoverRevealDelay
        hoverRevealTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard let self, !Task.isCancelled else { return }
            self.hoverRevealTask = nil
            let currentPoint = NSEvent.mouseLocation
            guard ClassicShelfHoverPolicy.canHoverReveal(
                classicShelfEnabled: self.settings.classicShelfEnabled,
                hoverRevealEnabled: self.settings.classicHoverRevealEnabled,
                position: self.settings.shelfPosition
            ),
                  !self.appState.isShelfVisible,
                  !self.isHoverRevealSuppressed,
                  !self.appState.isEdgeTabBeingDragged,
                  !self.isLeftMouseButtonDown(),
                  !self.dragStartMonitor.isDragInProgress,
                  self.isInHoverActivationZone(currentPoint) else { return }
            self.onReveal()
        }
    }

    private func updateHoverAutoCollapse(at point: CGPoint) {
        guard settings.classicShelfEnabled,
              settings.classicHoverCollapseEnabled,
              appState.isShelfVisible else {
            cancelCollapseTask()
            return
        }
        let keepFrame = currentKeepExpandedFrame(for: point)
        if keepFrame.contains(point) {
            requiresPointerEntryBeforeAutoCollapse = false
            cancelCollapseTask()
            return
        }
        guard !requiresPointerEntryBeforeAutoCollapse,
              !shouldPauseAutoCollapse() else {
            cancelCollapseTask()
            return
        }
        guard hoverCollapseTask == nil else { return }
        let delay = settings.classicHoverCollapseDelay
        hoverCollapseTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard let self, !Task.isCancelled else { return }
            self.hoverCollapseTask = nil
            guard self.settings.classicShelfEnabled,
                  self.settings.classicHoverCollapseEnabled,
                  self.appState.isShelfVisible,
                  !self.requiresPointerEntryBeforeAutoCollapse,
                  !self.shouldPauseAutoCollapse() else { return }
            let currentPoint = NSEvent.mouseLocation
            guard !self.currentKeepExpandedFrame(for: currentPoint).contains(currentPoint) else {
                return
            }
            self.onCollapse()
        }
    }

    private func shouldPauseAutoCollapse() -> Bool {
        if isLeftMouseButtonDown() { return true }
        if dragStartMonitor.isDragInProgress { return true }
        if transferStore.dragSessionsInFlight > 0 { return true }
        if dropTargetState.isTargeted { return true }
        if quickLookCoordinator.isPreviewing, quickLookCoordinator.activeOrigin == .classic {
            return true
        }
        if !panel.sheets.isEmpty || NSApp.modalWindow != nil { return true }
        if panel.isKeyWindow,
           let editor = panel.firstResponder as? NSTextView,
           editor.isFieldEditor {
            return true
        }
        return NSApp.windows.contains { window in
            guard window.isVisible, window !== panel, window.alphaValue > 0.5 else { return false }
            let name = NSStringFromClass(type(of: window))
            return name.contains("Menu") || name.contains("Popover")
        }
    }

    private func isInHoverActivationZone(_ point: CGPoint) -> Bool {
        let screen = ShelfWindowController.screen(containing: point)
        guard let rect = ClassicShelfHoverPolicy.hoverActivationRect(
            position: settings.shelfPosition,
            edgeOffset: CGFloat(settings.shelfEdgeOffset),
            edgeTabEnabled: settings.edgeTabEnabled,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame
        ) else {
            return false
        }
        return rect.contains(point)
    }

    private func currentKeepExpandedFrame(for point: CGPoint) -> CGRect {
        let panelFrame = activePanelFrame()
        let anchorPoint = panelFrame.isEmpty ? point : CGPoint(x: panelFrame.midX, y: panelFrame.midY)
        let screen = ShelfWindowController.screen(containing: anchorPoint)
        return ClassicShelfHoverPolicy.keepExpandedFrame(
            panelFrame: panelFrame,
            position: settings.shelfPosition,
            screenFrame: screen.frame
        )
    }

    private func isLeftMouseButtonDown() -> Bool {
        (NSEvent.pressedMouseButtons & 1) != 0
            || CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private func cancelRevealTask() {
        hoverRevealTask?.cancel()
        hoverRevealTask = nil
    }

    private func cancelCollapseTask() {
        hoverCollapseTask?.cancel()
        hoverCollapseTask = nil
    }

    @objc private nonisolated func panelDidResignKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.panel.dismissActiveFieldEditor()
            if self.appState.isShelfVisible {
                self.updateHoverAutoCollapse(at: NSEvent.mouseLocation)
            }
        }
    }

    @objc private nonisolated func menuDidEndTracking(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.appState.isShelfVisible else { return }
            self.updateHoverAutoCollapse(at: NSEvent.mouseLocation)
        }
    }
}
