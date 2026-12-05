import XCTest
@testable import OpenYoink

@MainActor
final class IslandModuleLibraryLayoutTests: XCTestCase {
    func testPinnedDisplayUsesSavedOrderAndDoesNotRepeatInGroups() {
        let descriptors = IslandModuleRegistry().descriptors
        let layout = IslandModuleLibraryLayout(
            descriptors: Array(descriptors.reversed()),
            pinnedIDs: [.system, "future-module", .shelf]
        )

        XCTAssertEqual(layout.pinned.map(\.id), [.system, .shelf])
        XCTAssertEqual(layout.modules(in: .files).map(\.id), [.folders])
        XCTAssertEqual(layout.modules(in: .productivity).map(\.id), [.timer])
        XCTAssertEqual(layout.modules(in: .system).map(\.id), [])
    }
}
