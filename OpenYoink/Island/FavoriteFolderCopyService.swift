import Foundation

enum FolderCopyConflictDecision: Sendable { case keepBoth, skip, cancel }
struct FolderCopyResult: Equatable, Sendable {
    var copied = 0
    var skipped = 0
    var failed = 0
    var cancelled = 0
}

/// Copy to a staging directory on the target volume, then commit without overwriting.
actor FavoriteFolderCopyService {
    struct Source: Sendable {
        let bookmark: Data
        let preferredName: String?
        let forceStreamCopy: Bool

        init(bookmark: Data, preferredName: String? = nil, forceStreamCopy: Bool = false) {
            self.bookmark = bookmark
            self.preferredName = preferredName
            self.forceStreamCopy = forceStreamCopy
        }
    }

    private let bookmarks: BookmarkService
    private let shouldStreamCopyForeignSource: @Sendable (URL) -> Bool

    init(
        bookmarks: BookmarkService,
        shouldStreamCopyForeignSource: @escaping @Sendable (URL) -> Bool = {
            DropImportCoordinator.isInForeignAppContainer($0)
        }
    ) {
        self.bookmarks = bookmarks
        self.shouldStreamCopyForeignSource = shouldStreamCopyForeignSource
    }

    func copy(_ sources: [Data], to destination: Data,
              conflict: @Sendable (String) async -> FolderCopyConflictDecision,
              progress: @Sendable (Int, Int) async -> Void) async -> FolderCopyResult {
        await copy(
            items: sources.map { Source(bookmark: $0) },
            to: destination,
            conflict: conflict,
            progress: progress
        )
    }

    func copy(items sources: [Source], to destination: Data,
              conflict: @Sendable (String) async -> FolderCopyConflictDecision,
              progress: @Sendable (Int, Int) async -> Void) async -> FolderCopyResult {
        var result = FolderCopyResult()
        let manager = FileManager()
        guard let folder = try? bookmarks.resolve(destination).url else {
            result.failed = sources.count
            return result
        }
        bookmarks.startAccessing(folder)
        defer { bookmarks.stopAccessing(folder) }
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            result.failed = sources.count
            return result
        }
        for (index, item) in sources.enumerated() {
            if Task.isCancelled { result.cancelled = sources.count - index; break }
            do {
                let source = try bookmarks.resolve(item.bookmark).url
                bookmarks.startAccessing(source)
                defer { bookmarks.stopAccessing(source) }
                guard Self.isSafeDestination(folder, for: source) else {
                    result.failed += 1
                    await progress(index + 1, sources.count)
                    continue
                }
                let outputName: String = if let preferred = item.preferredName, !preferred.isEmpty {
                    URL(fileURLWithPath: preferred).lastPathComponent
                } else {
                    source.lastPathComponent
                }
                var target = folder.appendingPathComponent(outputName)
                if Self.exists(target, manager: manager) {
                    switch await conflict(outputName) {
                    case .cancel: result.cancelled = sources.count - index; return result
                    case .skip:
                        result.skipped += 1
                        await progress(index + 1, sources.count)
                        continue
                    case .keepBoth: target = Self.uniqueTarget(for: target, manager: manager)
                    }
                }
                if Task.isCancelled { result.cancelled = sources.count - index; break }
                let staging = folder.appendingPathComponent(".openyoink-copy-\(UUID().uuidString)", isDirectory: true)
                try manager.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? manager.removeItem(at: staging) }
                let stagedFile = staging.appendingPathComponent(outputName)
                if item.forceStreamCopy || shouldStreamCopyForeignSource(source) {
                    switch DropImportCoordinator.streamCopyRegularFileFollowingSymlinks(
                        from: source,
                        to: { stagedFile },
                        maxBytes: nil
                    ) {
                    case .copied:
                        break
                    case .notRegularFile:
                        try manager.copyItem(at: source, to: stagedFile)
                    case .permissionDenied:
                        throw CocoaError(.fileReadNoPermission)
                    case .oversized, .failed:
                        throw CocoaError(.fileReadUnknown)
                    }
                } else {
                    try manager.copyItem(at: source, to: stagedFile)
                }
                if Task.isCancelled { result.cancelled = sources.count - index; break }
                do { try manager.moveItem(at: stagedFile, to: target); result.copied += 1 }
                catch CocoaError.fileWriteFileExists {
                    // A file may appear after the preflight. Never silently overwrite it.
                    switch await conflict(target.lastPathComponent) {
                    case .cancel: result.cancelled = sources.count - index; return result
                    case .skip: result.skipped += 1
                    case .keepBoth:
                        try manager.moveItem(at: stagedFile, to: Self.uniqueTarget(for: target, manager: manager))
                        result.copied += 1
                    }
                }
            } catch { result.failed += 1 }
            await progress(index + 1, sources.count)
        }
        return result
    }
    nonisolated static func isSafeDestination(_ folder: URL, for source: URL) -> Bool {
        guard folder.isFileURL, source.isFileURL, !source.lastPathComponent.isEmpty else { return false }
        return !folder.isContained(in: source, includingDirectory: true)
    }
    private static func exists(_ url: URL, manager: FileManager) -> Bool {
        (try? manager.attributesOfItem(atPath: url.path)) != nil
    }
    private static func uniqueTarget(for url: URL, manager: FileManager) -> URL {
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var index = 2
        var candidate: URL
        repeat {
            candidate = url.deletingLastPathComponent().appendingPathComponent(
                ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)")
            index += 1
        } while exists(candidate, manager: manager)
        return candidate
    }
}
