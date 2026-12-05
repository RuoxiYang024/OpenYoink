import Foundation
import OpenYoinkModuleCore

@MainActor
enum IslandModuleCatalog {
    static let descriptors: [IslandModuleDescriptor] = [
        .init(id: .shelf, title: String(localized: "Shelf"),
              systemImage: "tray.full", order: 0),
        .init(id: .folders, title: String(localized: "Quick Access"),
              systemImage: "folder", order: 1),
        .init(id: .timer, title: String(localized: "Timer"),
              systemImage: "timer", order: 2),
        .init(id: .system, title: String(localized: "System Status"),
              systemImage: "gauge.with.dots.needle.67percent", order: 3),
    ]

    static func descriptor(for id: IslandModuleID) -> IslandModuleDescriptor {
        descriptors.first { $0.id == id }!
    }
}
