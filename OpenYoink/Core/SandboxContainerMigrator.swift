import Darwin
import Foundation
import OSLog

/// One-time, non-destructive migration of user preferences and Application
/// Support files from OpenYoink's legacy App Sandbox container
/// (`~/Library/Containers/<bundleID>/Data/...`) into standard unsandboxed
/// locations (`~/Library/Preferences/<bundleID>.plist` via `UserDefaults` and
/// `~/Library/Application Support/OpenYoink`).
///
/// The legacy container is never modified or deleted so rolling back to a
/// sandboxed build remains safe.
enum SandboxContainerMigrator {
    static let completedKey = "OpenYoink.migratedFromSandboxContainer"

    struct Outcome: Equatable, Sendable {
        var migratedPreferencesCount = 0
        var copiedSupportItems = 0
        var remappedShelfItems = 0
        var markedCompleted = false
    }

    private struct MigratedShelfSnapshot: Codable, Sendable {
        var schemaVersion: Int
        var items: [ShelfItem]
    }

    private static let logger = Log.make(category: "SandboxMigration")

    @discardableResult
    static func migrateIfNeeded(
        isSandboxed: Bool = AppPaths.isSandboxed,
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.weijue.OpenYoink",
        defaults: UserDefaults = .standard,
        defaultsDomainName: String? = nil,
        legacyContainerDataURL: URL? = nil,
        targetSupportURL: URL = AppPaths.applicationSupport(),
        bookmarkService: BookmarkService = BookmarkService(),
        fileManager: FileManager = .default
    ) -> Outcome {
        var outcome = Outcome()
        guard !isSandboxed else { return outcome }
        guard !defaults.bool(forKey: completedKey) else { return outcome }

        let legacyDataURL = legacyContainerDataURL
            ?? AppPaths.legacySandboxContainerDataURL(bundleIdentifier: bundleIdentifier)
        guard fileManager.fileExists(atPath: legacyDataURL.path) else {
            defaults.set(true, forKey: completedKey)
            outcome.markedCompleted = true
            return outcome
        }

        var encounteredPermissionError = false

        // 1. Migrate OpenYoink preferences (only if target domain has no app prefs yet).
        let domainName = defaultsDomainName ?? bundleIdentifier
        let existingDomain = defaults.persistentDomain(forName: domainName) ?? [:]
        let hasExistingAppPreferences = existingDomain.keys.contains {
            $0.hasPrefix("OpenYoink.") && $0 != completedKey
        }
        let legacyPlistURL = legacyDataURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).plist")

        if !hasExistingAppPreferences, fileManager.fileExists(atPath: legacyPlistURL.path) {
            do {
                let data = try Data(contentsOf: legacyPlistURL)
                let plist = try PropertyListSerialization.propertyList(
                    from: data,
                    options: [],
                    format: nil
                )
                if let dictionary = plist as? [String: Any] {
                    for (key, value) in dictionary {
                        guard (key.hasPrefix("OpenYoink.") && key != completedKey)
                            || key == "AppleLanguages" else {
                            continue
                        }
                        if existingDomain[key] == nil {
                            defaults.set(value, forKey: key)
                            outcome.migratedPreferencesCount += 1
                        }
                    }
                }
            } catch {
                if isPermissionError(error) {
                    encounteredPermissionError = true
                }
                logger.warning("Could not migrate legacy sandbox preferences: \(error.localizedDescription, privacy: .public)")
            }
        }

        // 2. Migrate Application Support/OpenYoink files non-destructively.
        let legacySupportURL = legacyDataURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("OpenYoink", isDirectory: true)

        if fileManager.fileExists(atPath: legacySupportURL.path) {
            do {
                let entries = try fileManager.contentsOfDirectory(atPath: legacySupportURL.path)
                try fileManager.createDirectory(at: targetSupportURL, withIntermediateDirectories: true)

                var copiedShelfJSON = false
                for name in entries where name != ".DS_Store" {
                    let source = legacySupportURL.appendingPathComponent(name)
                    let destination = targetSupportURL.appendingPathComponent(name)
                    if !fileManager.fileExists(atPath: destination.path) {
                        do {
                            try fileManager.copyItem(at: source, to: destination)
                            outcome.copiedSupportItems += 1
                            if name == "shelf.json" {
                                copiedShelfJSON = true
                            }
                        } catch {
                            if isPermissionError(error) {
                                encounteredPermissionError = true
                            }
                            logger.warning("Could not copy legacy support item \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                    } else if name == "Materialized" {
                        outcome.copiedSupportItems += mergeDirectoryMissingEntries(
                            from: source,
                            to: destination,
                            fileManager: fileManager,
                            encounteredPermissionError: &encounteredPermissionError
                        )
                    }
                }

                if copiedShelfJSON {
                    outcome.remappedShelfItems = remapMaterializedShelfPaths(
                        shelfURL: targetSupportURL.appendingPathComponent("shelf.json"),
                        legacyMaterializedURL: AppPaths.materialized(in: legacySupportURL),
                        targetMaterializedURL: AppPaths.materialized(in: targetSupportURL),
                        bookmarkService: bookmarkService,
                        fileManager: fileManager
                    )
                }
            } catch {
                if isPermissionError(error) {
                    encounteredPermissionError = true
                }
                logger.warning("Could not inspect legacy sandbox Application Support directory: \(error.localizedDescription, privacy: .public)")
            }
        }

        if !encounteredPermissionError {
            defaults.set(true, forKey: completedKey)
            outcome.markedCompleted = true
        }
        return outcome
    }

    private static func mergeDirectoryMissingEntries(
        from sourceDir: URL,
        to targetDir: URL,
        fileManager: FileManager,
        encounteredPermissionError: inout Bool
    ) -> Int {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: sourceDir.path) else {
            return 0
        }
        var copied = 0
        for name in entries where name != ".DS_Store" {
            let src = sourceDir.appendingPathComponent(name)
            let dst = targetDir.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: dst.path) else { continue }
            do {
                try fileManager.copyItem(at: src, to: dst)
                copied += 1
            } catch {
                if isPermissionError(error) {
                    encounteredPermissionError = true
                }
                logger.warning("Could not copy legacy materialized entry \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return copied
    }

    private static func remapMaterializedShelfPaths(
        shelfURL: URL,
        legacyMaterializedURL: URL,
        targetMaterializedURL: URL,
        bookmarkService: BookmarkService,
        fileManager: FileManager
    ) -> Int {
        let store = JSONFileStore<MigratedShelfSnapshot>(shelfURL, dateStyle: .iso8601)
        guard case .loaded(var snapshot) = store.load(logger: logger) else {
            return 0
        }
        let legacyRoots = Array(Set([
            normalizedDirectoryPrefix(legacyMaterializedURL, resolvingSymlinks: false),
            normalizedDirectoryPrefix(legacyMaterializedURL, resolvingSymlinks: true),
        ]))
        let targetRoot = normalizedDirectoryPrefix(targetMaterializedURL, resolvingSymlinks: false)
        var remappedCount = 0

        func remap(_ item: ShelfItem) -> ShelfItem {
            var updated = item
            if let children = item.children {
                updated.children = children.map(remap)
            }
            if let path = item.path {
                let itemURL = URL(fileURLWithPath: path)
                let candidates = [
                    itemURL.standardizedFileURL.path,
                    itemURL.standardizedFileURL.resolvingSymlinksInPath().path,
                ]
                var matchedRelative: String?
                outer: for candidate in candidates {
                    for root in legacyRoots where candidate.hasPrefix(root) {
                        matchedRelative = String(candidate.dropFirst(root.count))
                        break outer
                    }
                }
                if let relative = matchedRelative, !relative.isEmpty {
                    let candidatePath = targetRoot + relative
                    if fileManager.fileExists(atPath: candidatePath) {
                        let candidateURL = URL(fileURLWithPath: candidatePath)
                        updated.path = candidateURL.path
                        if let refreshedBookmark = try? bookmarkService.createBookmark(for: candidateURL) {
                            updated.bookmark = refreshedBookmark
                        }
                        remappedCount += 1
                    }
                }
            }
            return updated
        }

        snapshot.items = snapshot.items.map(remap)
        if remappedCount > 0 {
            do {
                try store.writeAtomically(snapshot)
            } catch {
                logger.warning("Could not persist remapped shelf.json paths: \(error.localizedDescription, privacy: .public)")
                return 0
            }
        }
        return remappedCount
    }

    private static func normalizedDirectoryPrefix(_ url: URL, resolvingSymlinks: Bool) -> String {
        let standardized = url.standardizedFileURL
        let path = (resolvingSymlinks ? standardized.resolvingSymlinksInPath() : standardized).path
        return path.hasSuffix("/") ? path : path + "/"
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoPermissionError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
           nsError.code == Int(EPERM) || nsError.code == Int(EACCES) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }
}
