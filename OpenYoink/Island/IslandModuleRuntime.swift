import SwiftUI

enum IslandModuleRuntimeEvent: Sendable {
    case activity(IslandModuleEvent)
    case replaceActivities(IslandActivity?)
}

/// Runtime boundary shared by every first-party Island module. The event
/// stream is deliberately independent from SwiftUI so lifecycle and activity
/// routing stay testable and cancellable.
@MainActor
protocol IslandModuleRuntime: AnyObject {
    var descriptor: IslandModuleDescriptor { get }
    var events: AsyncStream<IslandModuleRuntimeEvent> { get }
    func start()
    func stop()
}

/// A registration owns all factories associated with one module. The root
/// Island view only asks the container for content and never switches on IDs.
struct IslandModuleViewContext {
    var onPerformRecovery: ((RecoveryAction) -> Void)?
}

struct IslandModuleRegistration: Identifiable {
    let descriptor: IslandModuleDescriptor
    let runtime: any IslandModuleRuntime
    let makeContentView: @MainActor (IslandModuleViewContext) -> AnyView
    let makeSettingsView: @MainActor () -> AnyView

    var id: IslandModuleID { descriptor.id }

    init(
        descriptor: IslandModuleDescriptor,
        runtime: any IslandModuleRuntime,
        makeContentView: @escaping @MainActor (IslandModuleViewContext) -> AnyView,
        makeSettingsView: @escaping @MainActor () -> AnyView = { AnyView(EmptyView()) }
    ) {
        self.descriptor = descriptor
        self.runtime = runtime
        self.makeContentView = makeContentView
        self.makeSettingsView = makeSettingsView
    }
}

/// Adapts the existing first-party stores to the stream-based module boundary.
/// Stores retain their focused responsibilities while the container becomes
/// the only consumer of activity callbacks and lifecycle methods.
@MainActor
final class CallbackIslandModuleRuntime: IslandModuleRuntime {
    let descriptor: IslandModuleDescriptor
    let events: AsyncStream<IslandModuleRuntimeEvent>

    private let continuation: AsyncStream<IslandModuleRuntimeEvent>.Continuation
    private let startAction: @MainActor () -> Void
    private let stopAction: @MainActor () -> Void
    private(set) var isRunning = false

    init(
        descriptor: IslandModuleDescriptor,
        start: @escaping @MainActor () -> Void = {},
        stop: @escaping @MainActor () -> Void = {}
    ) {
        self.descriptor = descriptor
        self.startAction = start
        self.stopAction = stop
        let stream = AsyncStream<IslandModuleRuntimeEvent>.makeStream()
        events = stream.stream
        continuation = stream.continuation
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        startAction()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        stopAction()
    }

    func replaceActivity(_ activity: IslandActivity?) {
        continuation.yield(.replaceActivities(activity))
    }

    func publish(_ event: IslandModuleEvent) {
        continuation.yield(.activity(event))
    }
}

@MainActor
@Observable
final class IslandModuleContainer {
    private(set) var registrations: [IslandModuleRegistration]
    private(set) var runningModuleIDs: Set<IslandModuleID> = []

    @ObservationIgnored private let coordinator: IslandActivityCoordinator
    @ObservationIgnored private var eventTasks: [IslandModuleID: Task<Void, Never>] = [:]

    init(
        registrations: [IslandModuleRegistration],
        coordinator: IslandActivityCoordinator
    ) {
        var seen = Set<IslandModuleID>()
        self.registrations = registrations
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.descriptor.order < $1.descriptor.order }
        self.coordinator = coordinator
    }

    deinit {
        for task in eventTasks.values { task.cancel() }
    }

    var registeredModuleIDs: Set<IslandModuleID> {
        Set(registrations.map(\.id))
    }

    func registration(for id: IslandModuleID) -> IslandModuleRegistration? {
        registrations.first { $0.id == id }
    }

    func contentView(
        for id: IslandModuleID,
        context: IslandModuleViewContext
    ) -> AnyView {
        registration(for: id)?.makeContentView(context) ?? AnyView(
            ContentUnavailableView(
                String(localized: "Module unavailable"),
                systemImage: "puzzlepiece.extension",
                description: Text("This module is not available in this version of OpenYoink.")
            )
        )
    }

    func apply(configuration: IslandModuleConfiguration, isActive: Bool) {
        let desired = isActive
            ? Set(configuration.enabledModuleIDs).intersection(registeredModuleIDs)
            : []
        for registration in registrations {
            if desired.contains(registration.id) {
                start(registration)
            } else {
                stop(registration)
            }
        }
    }

    func stopAll() {
        for registration in registrations { stop(registration) }
    }

    private func start(_ registration: IslandModuleRegistration) {
        guard runningModuleIDs.insert(registration.id).inserted else { return }
        let moduleID = registration.id
        let stream = registration.runtime.events
        eventTasks[moduleID] = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.consume(event, from: moduleID)
            }
        }
        registration.runtime.start()
    }

    private func stop(_ registration: IslandModuleRegistration) {
        guard runningModuleIDs.remove(registration.id) != nil else { return }
        registration.runtime.stop()
        eventTasks.removeValue(forKey: registration.id)?.cancel()
        coordinator.removeActivities(for: registration.id)
    }

    private func consume(_ event: IslandModuleRuntimeEvent, from moduleID: IslandModuleID) {
        guard runningModuleIDs.contains(moduleID) else { return }
        switch event {
        case let .replaceActivities(activity):
            coordinator.replaceActivities(for: moduleID, with: activity)
        case let .activity(.publishActivity(activity)):
            guard activity.moduleID == moduleID else { return }
            coordinator.publish(activity)
        case let .activity(.removeActivity(id)):
            coordinator.removeActivity(id: id)
        case .activity(.removeAllActivities):
            coordinator.removeActivities(for: moduleID)
        }
    }
}
