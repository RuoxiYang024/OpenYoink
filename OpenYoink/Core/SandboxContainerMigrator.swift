import Foundation
import OSLog

/// Lossless, one-time migration from the legacy App Sandbox container
/// (`~/Library/Containers/<bundleID>/Data/Library/...`) to the unsandboxed
/// user directories (`~/Library/Application Support/OpenYoink` and
/// `UserDefaults.standard`). Never overwrites existing unsandboxed data and
/// never modifies or deletes the original sandbox container, so switching back
/// to the sandboxed release track remains lossless.
enum SandboxContainerMigrator {
    static let sentinelKey = "OpenYoink.didMigrateFromSandboxContainer.v1"
    private static let logger = Log.make(category: "SandboxMigration")

    @discardableResult
    static func migrateIfNeeded(
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.weijue.OpenYoink",
        defaults: UserDefaults = .standard,
        defaultsDomainName: String? = nil,
        destinationSupportURL: URL = AppPaths.applicationSupport(),
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        isSandboxed: Bool = BookmarkService.isAppSandboxed,
        isUITesting: Bool = AppPaths.isUITesting
    ) -> Bool {
        guard !isSandboxed, !isUITesting else { return false }
        guard !defaults.bool(forKey: sentinelKey) else { return false }

        let containerLibraryURL = homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Containers", isDirectory: true)
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)

        let sourceSupportURL = containerLibraryURL
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("OpenYoink", isDirectory: true)
        let sourcePlistURL = containerLibraryURL
            .appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)

        let fileManager = FileManager.default
        let copiedFiles = copyMissingItems(
            from: sourceSupportURL,
            to: destinationSupportURL,
            fileManager: fileManager
        )
        let resolvedDomainName = defaultsDomainName
            ?? (defaults === UserDefaults.standard ? bundleIdentifier : nil)
        let importedKeys = importMissingPreferences(
            from: sourcePlistURL,
            into: defaults,
            domainName: resolvedDomainName
        )

        defaults.set(true, forKey: sentinelKey)
        if copiedFiles > 0 || importedKeys > 0 {
            logger.notice("Migrated legacy sandbox container data: files=\(copiedFiles) prefs=\(importedKeys)")
            return true
        }
        return false
    }

    private static func copyMissingItems(
        from sourceDir: URL,
        to destinationDir: URL,
        fileManager: FileManager
    ) -> Int {
        guard fileManager.fileExists(atPath: sourceDir.path),
              let entries = try? fileManager.contentsOfDirectory(
                  at: sourceDir,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return 0
        }
        try? fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        var copied = 0
        for sourceItem in entries {
            let destinationItem = destinationDir.appendingPathComponent(sourceItem.lastPathComponent)
            if fileManager.fileExists(atPath: destinationItem.path) {
                let isDir = (try? sourceItem.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if isDir {
                    copied += copyMissingItems(
                        from: sourceItem,
                        to: destinationItem,
                        fileManager: fileManager
                    )
                }
                continue
            }
            do {
                try fileManager.copyItem(at: sourceItem, to: destinationItem)
                copied += 1
            } catch {
                logger.error("Could not copy \(sourceItem.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return copied
    }

    private static func importMissingPreferences(
        from plistURL: URL,
        into defaults: UserDefaults,
        domainName: String?
    ) -> Int {
        guard let data = try? Data(contentsOf: plistURL),
              let raw = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any] else {
            return 0
        }
        // Check the persistent domain rather than `defaults.object(forKey:)` so
        // process-wide `NSRegistrationDomain` defaults registered by SettingsStore
        // never shadow missing persisted user preferences.
        let existingPersistent = domainName.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        var imported = 0
        for (key, value) in raw {
            guard key.hasPrefix("OpenYoink.") || key == "AppleLanguages" else { continue }
            guard key != sentinelKey else { continue }
            guard existingPersistent[key] == nil else { continue }
            defaults.set(value, forKey: key)
            imported += 1
        }
        return imported
    }
}
