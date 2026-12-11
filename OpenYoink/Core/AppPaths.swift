import Foundation

/// Shared storage locations for OpenYoink (sandbox container when sandboxed,
/// standard user Library paths when running unsandboxed).
enum AppPaths {
    /// True when the process is running inside macOS App Sandbox.
    static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// True when running under XCTest (`xcodebuild test`).
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// True when the app was launched by the UI-test runner.
    static var isUITesting: Bool {
        ProcessInfo.processInfo.environment["OPENYOINK_UI_TESTING"] == "1"
    }

    /// `Application Support/OpenYoink` (inside the sandbox container when
    /// sandboxed, or `~/Library/Application Support/OpenYoink` when unsandboxed).
    ///
    /// UI automation launches the real app process, so all file mutations are
    /// redirected to a fixed temporary directory that is wiped on each launch.
    static func applicationSupport() -> URL {
        if isUITesting {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenYoinkUITests", isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenYoink", isDirectory: true)
    }

    /// App-owned copies of dropped content (promises, images, managed moves).
    static func materialized(in support: URL = applicationSupport()) -> URL {
        support.appendingPathComponent("Materialized", isDirectory: true)
    }

    /// Root directory owned by OpenYoink: the sandbox `Data/` directory when
    /// sandboxed, or `Application Support/OpenYoink` when unsandboxed.
    static func appOwnedRoot(
        support: URL = applicationSupport(),
        isSandboxed: Bool = isSandboxed
    ) -> URL {
        guard isSandboxed else { return support }
        return support
            .deletingLastPathComponent() // Application Support
            .deletingLastPathComponent() // Library
            .deletingLastPathComponent() // Data
    }

    /// Legacy sandbox container `Data/` directory used to migrate existing user
    /// preferences and shelf/Quick Access data when transitioning to an
    /// unsandboxed build.
    static func legacySandboxContainerDataURL(
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.weijue.OpenYoink",
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Containers", isDirectory: true)
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data", isDirectory: true)
    }
}
