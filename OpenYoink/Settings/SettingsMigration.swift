import Foundation
import OpenYoinkModuleCore

@MainActor
struct SettingsMigration {
    private let defaults: UserDefaults
    private let legacyEdgeTriggerEnabled: Bool
    private let persistedDragMode: String?
    private let standardPersistentDomain: [String: Any]?
    private let persistedClassicShelfEnabled: Bool?
    private let persistedIslandEnabled: Bool?
    private let persistedIslandShelfEnabled: Bool?
    private let persistedPreferredSurface: String?
    private let legacyPresentationMode: SettingsStore.ShelfPresentationMode
    private let persistedSurfaceSettingsVersion: Int

    init(defaults: UserDefaults) {
        self.defaults = defaults

        legacyEdgeTriggerEnabled = defaults.bool(forKey: SettingsKeys.edgeTriggerEnabled)
        persistedDragMode = defaults.string(forKey: SettingsKeys.dragAutoAppearMode)
        let standardPersistentDomain: [String: Any]? = if defaults === UserDefaults.standard,
                                                          let domain = Bundle.main.bundleIdentifier {
            defaults.persistentDomain(forName: domain)
        } else {
            nil
        }
        persistedClassicShelfEnabled = standardPersistentDomain?[SettingsKeys.classicShelfEnabled]
            as? Bool ?? defaults.object(forKey: SettingsKeys.classicShelfEnabled) as? Bool
        persistedIslandEnabled = standardPersistentDomain?[SettingsKeys.islandEnabled]
            as? Bool ?? defaults.object(forKey: SettingsKeys.islandEnabled) as? Bool
        persistedIslandShelfEnabled = standardPersistentDomain?[SettingsKeys.islandShelfEnabled]
            as? Bool ?? defaults.object(forKey: SettingsKeys.islandShelfEnabled) as? Bool
        persistedPreferredSurface = standardPersistentDomain?[SettingsKeys.preferredShelfSurface]
            as? String ?? defaults.string(forKey: SettingsKeys.preferredShelfSurface)
        let persistedLegacyPresentationMode = defaults.string(
            forKey: SettingsKeys.shelfPresentationMode
        ).flatMap(SettingsStore.ShelfPresentationMode.init(rawValue:))
        legacyPresentationMode = persistedLegacyPresentationMode ?? .classic
        persistedSurfaceSettingsVersion = defaults.integer(
            forKey: SettingsKeys.shelfSurfaceSettingsVersion
        )
        self.standardPersistentDomain = standardPersistentDomain
    }

    func resolveSurfaces(hadOnboarding: Bool)
        -> (classic: Bool, island: Bool, shelf: Bool, preferred: SettingsStore.PreferredShelfSurface) {
        let hasPreversionedSurfaceSettings = standardPersistentDomain?[SettingsKeys.classicShelfEnabled] != nil
            || standardPersistentDomain?[SettingsKeys.islandEnabled] != nil
            || standardPersistentDomain?[SettingsKeys.islandShelfEnabled] != nil
            || standardPersistentDomain?[SettingsKeys.preferredShelfSurface] != nil
        let needsSurfaceMigration = persistedSurfaceSettingsVersion < 1
            && !hasPreversionedSurfaceSettings
        let resolvedClassicShelfEnabled: Bool
        let resolvedIslandEnabled: Bool
        let resolvedIslandShelfEnabled: Bool
        let resolvedPreferredSurface: SettingsStore.PreferredShelfSurface
        if needsSurfaceMigration {
            let isFreshInstall = !hadOnboarding
                && legacyPresentationMode != .island
            if isFreshInstall {
                resolvedClassicShelfEnabled = true
                resolvedIslandEnabled = true
                resolvedIslandShelfEnabled = true
                resolvedPreferredSurface = .island
            } else {
                resolvedClassicShelfEnabled = legacyPresentationMode == .classic
                resolvedIslandEnabled = legacyPresentationMode == .island
                resolvedIslandShelfEnabled = true
                resolvedPreferredSurface = legacyPresentationMode == .island
                    ? .island : .classic
            }
        } else {
            resolvedClassicShelfEnabled = persistedClassicShelfEnabled
                ?? defaults.bool(forKey: SettingsKeys.classicShelfEnabled)
            resolvedIslandEnabled = persistedIslandEnabled
                ?? defaults.bool(forKey: SettingsKeys.islandEnabled)
            resolvedIslandShelfEnabled = persistedIslandShelfEnabled
                ?? defaults.bool(forKey: SettingsKeys.islandShelfEnabled)
            resolvedPreferredSurface = SettingsStore.PreferredShelfSurface(
                rawValue: persistedPreferredSurface
                    ?? defaults.string(forKey: SettingsKeys.preferredShelfSurface)
                    ?? ""
            ) ?? .classic
        }
        if needsSurfaceMigration {
            defaults.set(resolvedClassicShelfEnabled, forKey: SettingsKeys.classicShelfEnabled)
            defaults.set(resolvedIslandEnabled, forKey: SettingsKeys.islandEnabled)
            defaults.set(resolvedIslandShelfEnabled, forKey: SettingsKeys.islandShelfEnabled)
            defaults.set(resolvedPreferredSurface.rawValue,
                         forKey: SettingsKeys.preferredShelfSurface)
        }
        if persistedSurfaceSettingsVersion < 1 {
            defaults.set(1, forKey: SettingsKeys.shelfSurfaceSettingsVersion)
        }
        return (resolvedClassicShelfEnabled, resolvedIslandEnabled, resolvedIslandShelfEnabled, resolvedPreferredSurface)
    }

    func resolveDragMode() -> SettingsStore.DragAutoAppearMode {
        if let persistedDragMode {
            return SettingsStore.DragAutoAppearMode(rawValue: persistedDragMode) ?? .edgeOnly
        }
        if legacyEdgeTriggerEnabled {
            defaults.set(SettingsStore.DragAutoAppearMode.edgeOnly.rawValue, forKey: SettingsKeys.dragAutoAppearMode)
        }
        return .edgeOnly
    }

    func resolveModules(configurationData: Data?, existingInstallation: Bool,
                        shelfEnabled: Bool, timerEnabled: Bool) -> IslandModuleConfiguration {
        let migratedModuleConfiguration = Self.migratedModuleConfiguration(
            existingInstallation: existingInstallation,
            shelfEnabled: shelfEnabled,
            timerEnabled: timerEnabled
        )
        if let persistedModuleConfigurationData = configurationData {
            do {
                var decoded = try JSONDecoder().decode(
                    IslandModuleConfiguration.self,
                    from: persistedModuleConfigurationData
                )
                let retired = IslandModuleID.retiredBuiltInIDs
                let hadRetired = decoded.enabledModuleIDs.contains { retired.contains($0) }
                    || decoded.pinnedModuleIDs.contains { retired.contains($0) }
                decoded.enabledModuleIDs.removeAll { retired.contains($0) }
                decoded.pinnedModuleIDs.removeAll { retired.contains($0) }
                decoded.normalize()
                if hadRetired, let encoded = try? JSONEncoder().encode(decoded) {
                    defaults.set(encoded, forKey: SettingsKeys.islandModuleConfiguration)
                }
                return decoded
            } catch {
                if defaults.data(forKey: SettingsKeys.islandModuleConfigurationCorruptBackup) == nil {
                    defaults.set(persistedModuleConfigurationData,
                                 forKey: SettingsKeys.islandModuleConfigurationCorruptBackup)
                }
                return migratedModuleConfiguration
            }
        } else {
            if let encoded = try? JSONEncoder().encode(migratedModuleConfiguration) {
                defaults.set(encoded, forKey: SettingsKeys.islandModuleConfiguration)
            }
            return migratedModuleConfiguration
        }
    }

    private static func migratedModuleConfiguration(
        existingInstallation: Bool,
        shelfEnabled: Bool,
        timerEnabled: Bool
    ) -> IslandModuleConfiguration {
        if !existingInstallation {
            return IslandModuleConfiguration(
                enabledModuleIDs: [.shelf, .folders, .timer, .system],
                pinnedModuleIDs: [.shelf, .folders, .timer, .system]
            )
        }

        var enabled: [IslandModuleID] = []
        if shelfEnabled { enabled.append(.shelf) }
        enabled.append(.folders)
        if timerEnabled { enabled.append(.timer) }
        enabled.append(.system)
        return IslandModuleConfiguration(
            enabledModuleIDs: enabled,
            pinnedModuleIDs: Array(enabled.prefix(
                IslandModuleConfiguration.maximumPinnedModules
            ))
        )
    }
}
