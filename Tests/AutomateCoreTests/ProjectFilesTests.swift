import XCTest
@testable import AutomateCore

final class ProjectFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("projfiles-\(UUID().uuidString)")
        let fm = FileManager.default
        for dir in ["reports", "node_modules/x", ".git", "repo", "pkg.egg-info"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        for (i, f) in ["PLAN.md", "reports/a.md", "reports/b.pdf", "main.swift", "node_modules/x/i.js", ".git/HEAD",
                       ".hidden.md", "repo/README.md", "pkg.egg-info/PKG-INFO"].enumerated() {
            let url = root.appendingPathComponent(f)
            try Data("x".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000 + Double(i))], ofItemAtPath: url.path)
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testListsFilesNewestFirstSkippingJunkAndNestedProjects() {
        let entries = ProjectFiles.list(root: root, excluding: [root.appendingPathComponent("repo")])
        XCTAssertEqual(entries.map(\.relativePath), ["main.swift", "reports/b.pdf", "reports/a.md", "PLAN.md"])
        XCTAssertEqual(entries.filter(\.isDocument).map(\.relativePath), ["reports/b.pdf", "reports/a.md", "PLAN.md"])
    }

    func testResolvesPathsInReplies() {
        let plan = root.appendingPathComponent("PLAN.md").standardizedFileURL
        XCTAssertEqual(FileLinks.resolve(plan.path, base: nil), plan)
        XCTAssertEqual(FileLinks.resolve("PLAN.md", base: root), plan)
        XCTAssertEqual(FileLinks.resolve("reports/a.md:12", base: root), root.appendingPathComponent("reports/a.md").standardizedFileURL)
        XCTAssertEqual(FileLinks.resolve("reports/", base: root)?.path, root.appendingPathComponent("reports").standardizedFileURL.path)
        XCTAssertNil(FileLinks.resolve("reports", base: root), "a bare word isn't a link")
        XCTAssertNil(FileLinks.resolve("missing.md", base: root))
        XCTAssertEqual(FileLinks.resolve("PLAN.md", bases: [root.appendingPathComponent("reports"), root]), plan, "falls back")
        XCTAssertNil(FileLinks.resolve("PLAN.md", base: nil))
        XCTAssertNil(FileLinks.resolve("https://example.com/a.md", base: root))
        XCTAssertNil(FileLinks.resolve("--resume", base: root))
        XCTAssertNil(FileLinks.resolve("~", base: root))
        XCTAssertNil(FileLinks.resolve("/", base: root))
    }
}
