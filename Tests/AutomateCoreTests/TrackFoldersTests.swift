import XCTest
@testable import AutomateCore

final class TrackFoldersTests: XCTestCase {
    let json = """
    {"version": 2, "tracks": [{"id": "biolab", "kind": "goal", "title": "Bio", "rule": "all", "group": "active",
      "project": "biolab", "vision": "v", "standing": "s", "children": [
        {"id": "preprint", "kind": "goal", "title": "Preprint posted", "rule": "all", "children": [
          {"id": "draft", "kind": "goal", "title": "Draft", "rule": "all", "children": [
            {"id": "write", "kind": "task", "title": "Write it", "owner": "me"}]}]},
        {"id": "verify-layer", "kind": "goal", "title": "checker", "rule": "all", "folder": "checker", "children": [
          {"id": "site", "kind": "task", "title": "Site", "owner": "me"}]},
        {"id": "old", "kind": "goal", "title": "Old", "rule": "all", "status": "dropped", "children": [
          {"id": "x", "kind": "task", "title": "X", "owner": "me"}]},
        {"id": "bad", "kind": "goal", "title": "Bad", "rule": "all", "folder": "../escape", "children": [
          {"id": "y", "kind": "task", "title": "Y", "owner": "me"}]},
        {"id": "call", "kind": "task", "title": "Call the lab", "owner": "me"}]}]}
    """

    func track() throws -> Track { Tracks.decode(try OrderedJSON.parse(json))[0] }

    func testTrackRootAndTasksUnderItUseTheProjectFolder() throws {
        let t = try track()
        XCTAssertEqual(TrackFolders.subpath(track: t, path: []), "")
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["call"]), "")
        let root = URL(fileURLWithPath: "/work/research/biolab")
        XCTAssertEqual(TrackFolders.folder(projectFolder: root, track: t, path: []).path, root.path)
    }

    func testEachTopLevelGoalGetsItsOwnSubfolderAndDeeperNodesShareIt() throws {
        let t = try track()
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["preprint"]), "preprint")
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["preprint", "draft", "write"]), "preprint")
        XCTAssertEqual(TrackFolders.folder(projectFolder: URL(fileURLWithPath: "/p"), track: t, path: ["preprint", "draft"]).path,
                       "/p/preprint")
    }

    func testFolderOverridesTheIdButCantEscape() throws {
        let t = try track()
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["verify-layer", "site"]), "checker")
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["bad"]), "bad") // unsafe folder → falls back to the id
        XCTAssertEqual(TrackFolders.subfolders(of: t).map(\.folder), ["preprint", "checker", "bad"]) // dropped left out
    }

    func testATrackFolderLetsTracksShareAProject() throws {
        let shared = json.replacingOccurrences(of: #""project": "biolab","#, with: #""project": "research", "folder": "biolab","#)
        let t = Tracks.decode(try OrderedJSON.parse(shared))[0]
        XCTAssertEqual(t.folder, "biolab")
        XCTAssertEqual(TrackFolders.subpath(track: t, path: []), "biolab")
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["call"]), "biolab")
        XCTAssertEqual(TrackFolders.subpath(track: t, path: ["verify-layer", "site"]), "biolab/checker")
        XCTAssertEqual(TrackFolders.subfolders(of: t).first?.folder, "preprint") // relative to the track's folder
    }

    func testClean() {
        XCTAssertEqual(TrackFolders.clean("checker/audit/preprint/"), "checker/audit/preprint")
        XCTAssertNil(TrackFolders.clean("/abs"))
        XCTAssertNil(TrackFolders.clean("~/x"))
        XCTAssertNil(TrackFolders.clean("a/../b"))
        XCTAssertNil(TrackFolders.clean(""))
    }

    func testLintRejectsAnUnsafeFolder() throws {
        let r = TrackLint.lint(track: try OrderedJSON.parse(json)["tracks"]!.array![0])
        XCTAssertTrue(r.errors.contains { $0.contains("bad") && $0.contains("\"folder\"") }, "\(r.errors)")
        XCTAssertFalse(r.errors.contains { $0.contains("verify-layer:") && $0.contains("\"folder\"") })
    }

    func testChatPromptNamesItsFolderAndTheSubfolders() throws {
        let t = try track()
        var c = TrackChat.Context(track: t, path: ["preprint"], threadId: UUID(), app: "/A/Automate",
                                  notesDir: URL(fileURLWithPath: "/n"), project: "biolab")
        c.folder = "/work/research/biolab/preprint"
        c.trackFolder = "/work/research/biolab"
        let p = TrackChat.systemPrompt(c)
        XCTAssertTrue(p.contains("Your folder (the current directory): /work/research/biolab/preprint"))
        XCTAssertTrue(p.contains("verify-layer → checker/"))
        XCTAssertFalse(p.contains("old → "))
    }
}
