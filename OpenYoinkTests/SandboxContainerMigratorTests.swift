import Foundation
import XCTest
@testable import OpenYoink

final class SandboxContainerMigratorTests: XCTestCase {
    private var temporaryURLs: [URL] = []
    private var suiteNames: [String] = []

    override func tearDown() {
        for suite in suiteNames {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        suiteNames = []
        for url in temporaryURLs {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryURLs = []
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenYoinkMigratorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryURLs.append(dir)
        return dir
    }

    private func makeIsolatedDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.weijue.OpenYoink.MigratorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        suiteNames.append(suiteName)
        return (defaults, suiteName)
    }

    func testMigrate_copiesPreferencesSupportFilesAndRemapsMaterializedShelfPaths() throws {
        let root = try makeTempDirectory()
        let legacyData = root.appendingPathComponent("LegacyContainer/Data", isDirectory: true)
        let legacyPrefsDir = legacyData.appendingPathComponent("Library/Preferences", isDirectory: true)
        let legacySupport = legacyData.appendingPathComponent("Library/Application Support/OpenYoink", isDirectory: true)
        let legacyMaterialized = AppPaths.materialized(in: legacySupport)
        let targetSupport = root.appendingPathComponent("TargetSupport/OpenYoink", isDirectory: true)

        try FileManager.default.createDirectory(at: legacyPrefsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyMaterialized, withIntermediateDirectories: true)

        // Write legacy preferences plist including OpenYoink keys + unrelated Sparkle/AppKit keys.
        let bundleID = "com.weijue.OpenYoink"
        let legacyPlist: [String: Any] = [
            "OpenYoink.islandEnabled": true,
            "OpenYoink.shelfEdgeOffset": 0.75,
            "AppleLanguages": ["zh-Hans"],
            "SUHasLaunchedBefore": true,
            "NSNavLastRootDirectory": "~/Desktop",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: legacyPlist, format: .binary, options: 0)
        try plistData.write(to: legacyPrefsDir.appendingPathComponent("\(bundleID).plist"))

        // Write Quick Access favorites and a materialized shelf item.
        let favoritesPayload = Data("{\"schemaVersion\":1,\"items\":[]}".utf8)
        try favoritesPayload.write(to: legacySupport.appendingPathComponent("folder-favorites.json"))

        let materializedFile = legacyMaterialized.appendingPathComponent("note.txt")
        try Data("persisted content".utf8).write(to: materializedFile)

        let bookmarkService = BookmarkService(isSandboxed: false)
        let shelfItem = ShelfItem(
            kind: .file,
            path: materializedFile.path,
            bookmark: try bookmarkService.createBookmark(for: materializedFile),
            displayName: "note.txt"
        )
        struct Snapshot: Codable, Sendable {
            var schemaVersion: Int
            var items: [ShelfItem]
        }
        let shelfURL = legacySupport.appendingPathComponent("shelf.json")
        try JSONFileStore<Snapshot>(shelfURL, dateStyle: .iso8601)
            .writeAtomically(Snapshot(schemaVersion: 1, items: [shelfItem]))

        let (defaults, suiteName) = try makeIsolatedDefaults()
        let outcome = SandboxContainerMigrator.migrateIfNeeded(
            isSandboxed: false,
            bundleIdentifier: bundleID,
            defaults: defaults,
            defaultsDomainName: suiteName,
            legacyContainerDataURL: legacyData,
            targetSupportURL: targetSupport,
            bookmarkService: bookmarkService
        )

        XCTAssertTrue(outcome.markedCompleted)
        XCTAssertEqual(outcome.migratedPreferencesCount, 3)
        XCTAssertEqual(outcome.remappedShelfItems, 1)

        // Migrated preferences contain OpenYoink.* and AppleLanguages, not Sparkle/AppKit keys.
        XCTAssertEqual(defaults.object(forKey: "OpenYoink.islandEnabled") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "OpenYoink.shelfEdgeOffset") as? Double, 0.75)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["zh-Hans"])
        XCTAssertNil(defaults.object(forKey: "SUHasLaunchedBefore"))
        XCTAssertNil(defaults.object(forKey: "NSNavLastRootDirectory"))

        // Support files copied without deleting legacy container files.
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacySupport.appendingPathComponent("folder-favorites.json").path))
        XCTAssertEqual(
            try Data(contentsOf: targetSupport.appendingPathComponent("folder-favorites.json")),
            favoritesPayload
        )
        let migratedMaterialized = AppPaths.materialized(in: targetSupport).appendingPathComponent("note.txt")
        XCTAssertEqual(try Data(contentsOf: migratedMaterialized), Data("persisted content".utf8))

        // shelf.json item path & bookmark point to the new unsandboxed Materialized directory.
        let migratedSnapshot = try JSONFileStore<Snapshot>(
            targetSupport.appendingPathComponent("shelf.json"),
            dateStyle: .iso8601
        ).decode(contentsOf: targetSupport.appendingPathComponent("shelf.json"))
        let migratedItem = try XCTUnwrap(migratedSnapshot.items.first)
        XCTAssertEqual(
            URL(fileURLWithPath: try XCTUnwrap(migratedItem.path)).resolvingSymlinksInPath().standardizedFileURL.path,
            migratedMaterialized.resolvingSymlinksInPath().standardizedFileURL.path
        )
        let resolvedBookmark = try bookmarkService.resolve(try XCTUnwrap(migratedItem.bookmark))
        XCTAssertEqual(
            resolvedBookmark.url.resolvingSymlinksInPath().standardizedFileURL.path,
            migratedMaterialized.resolvingSymlinksInPath().standardizedFileURL.path
        )

        // Second run is a no-op and does not overwrite user changes.
        defaults.set(false, forKey: "OpenYoink.islandEnabled")
        let secondOutcome = SandboxContainerMigrator.migrateIfNeeded(
            isSandboxed: false,
            bundleIdentifier: bundleID,
            defaults: defaults,
            defaultsDomainName: suiteName,
            legacyContainerDataURL: legacyData,
            targetSupportURL: targetSupport,
            bookmarkService: bookmarkService
        )
        XCTAssertEqual(secondOutcome, SandboxContainerMigrator.Outcome())
        XCTAssertEqual(defaults.object(forKey: "OpenYoink.islandEnabled") as? Bool, false)
    }

    func testMigrate_skipsCompletelyWhenRunningInsideSandbox() throws {
        let root = try makeTempDirectory()
        let legacyData = root.appendingPathComponent("LegacyContainer/Data", isDirectory: true)
        let targetSupport = root.appendingPathComponent("TargetSupport/OpenYoink", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyData, withIntermediateDirectories: true)
        let (defaults, suiteName) = try makeIsolatedDefaults()

        let outcome = SandboxContainerMigrator.migrateIfNeeded(
            isSandboxed: true,
            defaults: defaults,
            defaultsDomainName: suiteName,
            legacyContainerDataURL: legacyData,
            targetSupportURL: targetSupport
        )

        XCTAssertEqual(outcome, SandboxContainerMigrator.Outcome())
        XCTAssertFalse(defaults.bool(forKey: SandboxContainerMigrator.completedKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetSupport.path))
    }
}
