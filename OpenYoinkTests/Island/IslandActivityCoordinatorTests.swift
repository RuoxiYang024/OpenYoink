import XCTest
@testable import OpenYoink

@MainActor
final class IslandActivityCoordinatorTests: XCTestCase {
    func testRegistryCanDisableShelfWithoutDisablingIslandModules() throws {
        let suiteName = "IslandModuleRegistryTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)
        settings.islandShelfEnabled = false
        settings.islandTimerEnabled = true

        let registry = IslandModuleRegistry()
        registry.apply(settings: settings)

        XCTAssertFalse(registry.isEnabled(.shelf))
        XCTAssertTrue(registry.isEnabled(.folders))
        XCTAssertTrue(registry.isEnabled(.timer))
        XCTAssertTrue(registry.isEnabled(.system))
    }

    func testPriorityPicksDragBeforeTransferAndTimer() {
        let coordinator = IslandActivityCoordinator()
        coordinator.publish(activity(id: "timer", module: .timer, priority: .timerFinished))
        coordinator.publish(activity(id: "copy", module: .folders, priority: .transfer))
        coordinator.publish(activity(id: "drag", module: .shelf, priority: .userDrag))
        XCTAssertEqual(coordinator.primaryActivity()?.id, "drag")
        coordinator.removeActivity(id: "drag")
        XCTAssertEqual(coordinator.primaryActivity()?.id, "copy")
    }

    func testIdenticalReplacementDoesNotNotify() {
        let coordinator = IslandActivityCoordinator()
        let timer = activity(id: "timer", module: .timer, priority: .timerFinished)
        coordinator.replaceActivities(for: .timer, with: timer)
        var notifications = 0
        coordinator.onStateDidChange = { notifications += 1 }

        coordinator.replaceActivities(for: .timer, with: timer)

        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(coordinator.primaryActivity(), timer)
    }

    func testNilReplacementRemovesOnlyTargetModuleActivities() {
        let coordinator = IslandActivityCoordinator()
        let timer = activity(id: "timer", module: .timer, priority: .timerFinished)
        coordinator.publish(timer)
        coordinator.publish(activity(id: "cpu", module: .system, priority: .systemWarning))
        coordinator.publish(activity(id: "memory", module: .system, priority: .systemWarning))
        var notifications = 0
        coordinator.onStateDidChange = { notifications += 1 }

        coordinator.replaceActivities(for: .system, with: nil)

        XCTAssertEqual(coordinator.activities, [timer.id: timer])
        XCTAssertEqual(coordinator.primaryActivity(), timer)
        XCTAssertEqual(notifications, 1)
    }

    func testSelectedModuleSummaryDoesNotOverrideAnotherModule() {
        let coordinator = IslandActivityCoordinator()
        coordinator.publish(activity(id: "timer", module: .timer,
                                     priority: .selectedModule))
        XCTAssertNil(coordinator.primaryActivity())
        coordinator.selectedModule = .timer
        XCTAssertEqual(coordinator.primaryActivity()?.id, "timer")
    }

    func testExpiredActivityIsIgnoredAndPruned() {
        let coordinator = IslandActivityCoordinator()
        let now = Date(timeIntervalSince1970: 100)
        coordinator.publish(.init(id: "expired", moduleID: .system,
                                  priority: .systemWarning, title: "Load", detail: nil,
                                  systemImage: "gauge", expiresAt: now.addingTimeInterval(-1)))
        XCTAssertNil(coordinator.primaryActivity(at: now))
        coordinator.pruneExpired(at: now)
        XCTAssertTrue(coordinator.activities.isEmpty)
    }

    func testExpiringActivityPrunesItselfWithoutPolling() async throws {
        let coordinator = IslandActivityCoordinator()
        coordinator.publish(.init(id: "brief", moduleID: .system,
                                  priority: .systemWarning, title: "Load", detail: nil,
                                  systemImage: "gauge",
                                  expiresAt: Date().addingTimeInterval(0.02)))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(coordinator.activities.isEmpty)
    }

    func testCancelledDragRestoresPreviousModuleAndState() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show(module: .timer, pinned: true)
        coordinator.beginDrag()
        XCTAssertEqual(coordinator.selectedModule, .shelf)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
        coordinator.endDrag(imported: false)
        XCTAssertEqual(coordinator.selectedModule, .timer)
        XCTAssertEqual(coordinator.surfaceState, .pinned)
    }

    func testSuccessfulDropStaysExpandedOnShelf() {
        let coordinator = IslandActivityCoordinator()
        coordinator.collapse()
        coordinator.beginDrag()
        coordinator.endDrag(imported: true)
        XCTAssertEqual(coordinator.selectedModule, .shelf)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
    }

    func testDeliberateCollapseSuppressesHoverRevealUntilPointerExits() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show(module: .timer)

        coordinator.collapse()
        coordinator.setPointerHovering(true)

        XCTAssertEqual(coordinator.surfaceState, .compact)
        XCTAssertFalse(coordinator.canRevealOnHover)

        coordinator.setPointerHovering(false)
        XCTAssertTrue(coordinator.canRevealOnHover)
    }

    func testProgrammaticCollapseCanLeaveHoverRevealAvailable() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show(module: .shelf)

        coordinator.collapse(suppressHoverUntilPointerExit: false)

        XCTAssertEqual(coordinator.surfaceState, .compact)
        XCTAssertTrue(coordinator.canRevealOnHover)
    }

    func testExplicitShowClearsHoverRevealSuppression() {
        let coordinator = IslandActivityCoordinator()
        coordinator.collapse()
        XCTAssertFalse(coordinator.canRevealOnHover)

        coordinator.show(module: .folders)

        XCTAssertTrue(coordinator.canRevealOnHover)
        XCTAssertEqual(coordinator.selectedModule, .folders)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
    }

    func testSurfaceWillChangeCallbackRunsBeforeObservableMutation() {
        let coordinator = IslandActivityCoordinator()
        var callbackStates: [(IslandSurfaceState, IslandSurfaceState, IslandSurfaceState)] = []
        coordinator.onSurfaceStateWillChange = { oldState, newState in
            callbackStates.append((oldState, newState, coordinator.surfaceState))
        }

        coordinator.show(module: .folders)

        XCTAssertEqual(callbackStates.count, 1)
        XCTAssertEqual(callbackStates.first?.0, .compact)
        XCTAssertEqual(callbackStates.first?.1, .expanded)
        XCTAssertEqual(callbackStates.first?.2, .compact)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
    }

    func testCollapseWaitsForItsActualAnimationCompletion() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show()
        coordinator.completeSurfaceTransition(coordinator.surfaceTransitionID)
        coordinator.collapse()
        var completions = 0
        coordinator.onSurfaceAnimationCompleted = { completions += 1 }
        XCTAssertTrue(coordinator.isSurfaceTransitionPending)
        let collapseID = coordinator.surfaceTransitionID
        coordinator.publish(activity(id: "sample", module: .system, priority: .selectedModule))
        XCTAssertTrue(coordinator.isSurfaceTransitionPending)
        XCTAssertEqual(coordinator.surfaceTransitionID, collapseID)
        coordinator.completeSurfaceTransition(collapseID)
        coordinator.completeSurfaceTransition(collapseID)
        XCTAssertFalse(coordinator.isSurfaceTransitionPending)
        XCTAssertEqual(completions, 1)
    }

    func testOldCollapseCompletionCannotFinishANewerCollapse() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show()
        coordinator.collapse()
        let oldCollapseID = coordinator.surfaceTransitionID
        coordinator.show()
        let reopenID = coordinator.surfaceTransitionID
        coordinator.collapse()
        let currentID = coordinator.surfaceTransitionID
        coordinator.completeSurfaceTransition(oldCollapseID)
        coordinator.completeSurfaceTransition(reopenID)
        XCTAssertTrue(coordinator.isSurfaceTransitionPending)
        XCTAssertEqual(coordinator.surfaceState, .compact)
        coordinator.completeSurfaceTransition(currentID)
        XCTAssertFalse(coordinator.isSurfaceTransitionPending)
    }

    func testDashboardExpansionFlagsNotifyAndResetAfterCollapseAnimation() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show()
        coordinator.completeSurfaceTransition(coordinator.surfaceTransitionID)

        var notifications = 0
        coordinator.onStateDidChange = { notifications += 1 }

        coordinator.isSystemDetailsExpanded = true
        XCTAssertEqual(notifications, 1)
        coordinator.isSystemDetailsExpanded = true
        XCTAssertEqual(notifications, 1)

        coordinator.isPanelExternalDragActive = true
        XCTAssertTrue(coordinator.isDraggingIntoIsland)
        XCTAssertEqual(notifications, 2)
        coordinator.isPanelExternalDragActive = false
        XCTAssertFalse(coordinator.isDraggingIntoIsland)

        coordinator.beginDrag()
        XCTAssertTrue(coordinator.isDraggingIntoIsland)
        coordinator.endDrag(imported: true)
        XCTAssertFalse(coordinator.isDraggingIntoIsland)

        coordinator.isShowingModuleLibrary = true
        coordinator.collapse()
        XCTAssertTrue(coordinator.isSystemDetailsExpanded)
        coordinator.completeSurfaceTransition(coordinator.surfaceTransitionID)
        XCTAssertFalse(coordinator.isSystemDetailsExpanded)
        XCTAssertFalse(coordinator.isShowingModuleLibrary)
    }

    func testBeginDragWithFoldersTargetPreservesEnabledModuleAfterImport() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show(module: .timer)
        coordinator.collapse()

        coordinator.beginDrag(targetModule: .folders)
        XCTAssertEqual(coordinator.selectedModule, .folders)
        XCTAssertEqual(coordinator.primaryActivity()?.moduleID, .folders)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
        XCTAssertFalse(coordinator.isShowingModuleLibrary)

        coordinator.endDrag(imported: true)
        XCTAssertEqual(coordinator.selectedModule, .folders)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
    }

    func testBeginDragClearsModuleLibraryBeforeExpanding() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show(module: .folders)
        coordinator.isShowingModuleLibrary = true

        coordinator.beginDrag(targetModule: .folders)

        XCTAssertFalse(coordinator.isShowingModuleLibrary)
        XCTAssertEqual(coordinator.selectedModule, .folders)
        XCTAssertEqual(coordinator.surfaceState, .expanded)
    }

    func testCancelledFoldersDragRestoresPreviousModuleAndState() {
        let coordinator = IslandActivityCoordinator()
        coordinator.show(module: .timer, pinned: true)

        coordinator.beginDrag(targetModule: .folders)
        XCTAssertEqual(coordinator.selectedModule, .folders)

        coordinator.endDrag(imported: false)
        XCTAssertEqual(coordinator.selectedModule, .timer)
        XCTAssertEqual(coordinator.surfaceState, .pinned)
    }

    func testRevealPolicyMatrixForDropTargetsAndInternalDrags() {
        let foldersOnly = IslandDragRevealPolicy.Input(
            islandEnabled: true,
            shelfEnabled: false,
            foldersEnabled: true,
            dragApproachEnabled: true
        )
        XCTAssertTrue(IslandDragRevealPolicy.hasDropTarget(shelfEnabled: false, foldersEnabled: true))
        XCTAssertEqual(
            IslandDragRevealPolicy.primaryDropTargetModule(shelfEnabled: false, foldersEnabled: true),
            .folders
        )
        XCTAssertTrue(IslandDragRevealPolicy.canRevealOnDirectPanelDrag(foldersOnly))
        XCTAssertTrue(IslandDragRevealPolicy.shouldMonitorDragApproach(foldersOnly))
        XCTAssertTrue(IslandDragRevealPolicy.canAutoRevealOnApproach(foldersOnly))

        XCTAssertEqual(
            IslandDragRevealPolicy.primaryDropTargetModule(shelfEnabled: true, foldersEnabled: true),
            .shelf
        )

        let noTargets = IslandDragRevealPolicy.Input(
            islandEnabled: true,
            shelfEnabled: false,
            foldersEnabled: false,
            dragApproachEnabled: true
        )
        XCTAssertFalse(IslandDragRevealPolicy.hasDropTarget(shelfEnabled: false, foldersEnabled: false))
        XCTAssertNil(
            IslandDragRevealPolicy.primaryDropTargetModule(shelfEnabled: false, foldersEnabled: false)
        )
        XCTAssertFalse(IslandDragRevealPolicy.canRevealOnDirectPanelDrag(noTargets))
        XCTAssertFalse(IslandDragRevealPolicy.shouldMonitorDragApproach(noTargets))
        XCTAssertFalse(IslandDragRevealPolicy.canAutoRevealOnApproach(noTargets))

        var internalDrag = foldersOnly
        internalDrag.internalDragSessionsInFlight = 1
        XCTAssertTrue(IslandDragRevealPolicy.shouldMonitorDragApproach(internalDrag))
        XCTAssertFalse(IslandDragRevealPolicy.canAutoRevealOnApproach(internalDrag))

        var approachOff = foldersOnly
        approachOff.dragApproachEnabled = false
        XCTAssertTrue(IslandDragRevealPolicy.canRevealOnDirectPanelDrag(approachOff))
        XCTAssertFalse(IslandDragRevealPolicy.shouldMonitorDragApproach(approachOff))
        XCTAssertFalse(IslandDragRevealPolicy.canAutoRevealOnApproach(approachOff))
    }

    func testRevealPolicyPasteboardTypeFilter() {
        XCTAssertTrue(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [.fileURL], shelfEnabled: true, foldersEnabled: false
        ))
        XCTAssertTrue(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [.string], shelfEnabled: true, foldersEnabled: false
        ))
        XCTAssertFalse(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [], shelfEnabled: true, foldersEnabled: true
        ))

        XCTAssertTrue(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [.fileURL], shelfEnabled: false, foldersEnabled: true
        ))
        XCTAssertTrue(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [PasteboardTypes.legacyFilenames], shelfEnabled: false, foldersEnabled: true
        ))
        XCTAssertFalse(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [.string], shelfEnabled: false, foldersEnabled: true
        ))
        XCTAssertFalse(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [PasteboardTypes.url], shelfEnabled: false, foldersEnabled: true
        ))
        XCTAssertFalse(IslandDragRevealPolicy.acceptsPasteboardTypes(
            PasteboardTypes.filePromiseTypes, shelfEnabled: false, foldersEnabled: true
        ))

        XCTAssertFalse(IslandDragRevealPolicy.acceptsPasteboardTypes(
            [.fileURL], shelfEnabled: false, foldersEnabled: false
        ))
    }

    private func activity(id: String, module: IslandModuleID,
                          priority: IslandActivityPriority, title: String? = nil) -> IslandActivity {
        .init(id: id, moduleID: module, priority: priority,
              title: title ?? id, detail: nil, systemImage: "circle", expiresAt: nil)
    }
}
