import SwiftUI
import XCTest
@testable import OpenYoink

@MainActor
final class IslandModuleContainerTests: XCTestCase {
    func testLifecycleIsIdempotentAndDisabledRuntimeStops() {
        let runtime = RuntimeSpy(id: .timer)
        let coordinator = IslandActivityCoordinator()
        let container = makeContainer(runtime: runtime, coordinator: coordinator)
        let enabled = IslandModuleConfiguration(
            enabledModuleIDs: [.timer], pinnedModuleIDs: [.timer]
        )

        container.apply(configuration: enabled, isActive: true)
        container.apply(configuration: enabled, isActive: true)
        XCTAssertEqual(runtime.startCount, 1)

        container.apply(configuration: .init(enabledModuleIDs: [], pinnedModuleIDs: []),
                        isActive: true)
        container.apply(configuration: .init(enabledModuleIDs: [], pinnedModuleIDs: []),
                        isActive: true)
        XCTAssertEqual(runtime.stopCount, 1)
    }

    func testEventsAreConsumedAndCancelledOnStop() async {
        let runtime = RuntimeSpy(id: .timer)
        let coordinator = IslandActivityCoordinator()
        let container = makeContainer(runtime: runtime, coordinator: coordinator)
        let enabled = IslandModuleConfiguration(
            enabledModuleIDs: [.timer], pinnedModuleIDs: []
        )
        container.apply(configuration: enabled, isActive: true)
        runtime.publish(.publishActivity(activity(id: "first")))
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(coordinator.activities["first"]?.moduleID, .timer)

        container.stopAll()
        runtime.publish(.publishActivity(activity(id: "late")))
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(coordinator.activities["first"])
        XCTAssertNil(coordinator.activities["late"])
    }

    func testActivityReplacementNotifiesOnceWithoutLosingPrimaryActivity() async {
        let runtime = CallbackIslandModuleRuntime(descriptor: IslandModuleCatalog.descriptor(for: .timer))
        let coordinator = IslandActivityCoordinator()
        let container = makeContainer(runtime: runtime, coordinator: coordinator)
        container.apply(configuration: .init(enabledModuleIDs: [.timer], pinnedModuleIDs: []),
                        isActive: true)
        let running = IslandActivity(id: "timer", moduleID: .timer, priority: .timerFinished,
                                     title: "05:00", detail: nil, systemImage: "timer", expiresAt: nil)
        let updated = IslandActivity(id: "timer", moduleID: .timer, priority: .timerFinished,
                                     title: "04:59", detail: nil, systemImage: "timer", expiresAt: nil)
        let replacementApplied = expectation(description: "Timer replacement applied")
        coordinator.publish(running)
        var observed: [IslandActivity?] = []
        coordinator.onStateDidChange = { [weak coordinator] in
            let primary = coordinator?.primaryActivity()
            observed.append(primary)
            if primary == updated { replacementApplied.fulfill() }
        }
        defer {
            coordinator.onStateDidChange = nil
            container.stopAll()
        }

        runtime.replaceActivity(updated)
        await fulfillment(of: [replacementApplied], timeout: 2)

        XCTAssertEqual(observed, [updated])
    }

    func testRuntimeCannotPublishActivityForAnotherModule() async {
        let runtime = RuntimeSpy(id: .timer)
        let coordinator = IslandActivityCoordinator()
        let container = makeContainer(runtime: runtime, coordinator: coordinator)
        container.apply(configuration: .init(enabledModuleIDs: [.timer], pinnedModuleIDs: []),
                        isActive: true)
        runtime.publish(.publishActivity(.init(
            id: "forged", moduleID: .system, priority: .systemWarning,
            title: "Forged", detail: nil, systemImage: "xmark", expiresAt: nil
        )))
        await Task.yield()
        XCTAssertNil(coordinator.activities["forged"])
    }

    private func makeContainer(
        runtime: any IslandModuleRuntime,
        coordinator: IslandActivityCoordinator
    ) -> IslandModuleContainer {
        IslandModuleContainer(
            registrations: [.init(
                descriptor: runtime.descriptor,
                runtime: runtime,
                makeContentView: { _ in AnyView(EmptyView()) }
            )],
            coordinator: coordinator
        )
    }

    private func activity(id: String) -> IslandActivity {
        .init(id: id, moduleID: .timer, priority: .timerFinished,
              title: id, detail: nil, systemImage: "timer", expiresAt: nil)
    }
}

@MainActor
private final class RuntimeSpy: IslandModuleRuntime {
    let descriptor: IslandModuleDescriptor
    let events: AsyncStream<IslandModuleRuntimeEvent>
    private let continuation: AsyncStream<IslandModuleRuntimeEvent>.Continuation
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(id: IslandModuleID) {
        descriptor = .init(id: id, title: id.rawValue,
                           systemImage: "circle", order: 0)
        let stream = AsyncStream<IslandModuleRuntimeEvent>.makeStream()
        events = stream.stream
        continuation = stream.continuation
    }

    func start() { startCount += 1 }
    func stop() { stopCount += 1 }
    func publish(_ event: IslandModuleEvent) { continuation.yield(.activity(event)) }
}
