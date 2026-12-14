import XCTest
@testable import GuiderCore

final class RecentFilesTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "GuiderSlicerTests.RecentFiles"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testNewestFirstNoRepeatsAndLimited() {
        let recent = RecentFiles(defaults: defaults, limit: 3)
        XCTAssertEqual(recent.urls, [])
        for n in ["a", "b", "c", "b", "d"] { recent.add(URL(fileURLWithPath: "/m/\(n).stl")) }
        XCTAssertEqual(recent.urls.map(\.lastPathComponent), ["d.stl", "b.stl", "c.stl"])
        // The same file by a longer path still counts once.
        recent.add(URL(fileURLWithPath: "/m/x/../c.stl"))
        XCTAssertEqual(recent.urls.map(\.lastPathComponent), ["c.stl", "d.stl", "b.stl"])
        recent.remove(URL(fileURLWithPath: "/m/d.stl"))
        XCTAssertEqual(recent.urls.map(\.lastPathComponent), ["c.stl", "b.stl"])
        recent.clear()
        XCTAssertEqual(recent.urls, [])
    }

    func testTitlesAddTheFolderOnlyWhenNamesClash() {
        let urls = ["/m/Part.stl", "/old/Part.stl", "/m/Clip.stl"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(RecentFiles.titles(for: urls), ["Part.stl — m", "Part.stl — old", "Clip.stl"])
    }
}
