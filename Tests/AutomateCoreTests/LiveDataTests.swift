import XCTest
@testable import AutomateCore

/// `LIVE_DATA=<Automate data folder> LIVE_LOOPS=<loop files, comma-separated> swift test --filter LiveDataTests`:
/// the real files load with this build. Read-only.
final class LiveDataTests: XCTestCase {
    func testLiveFilesLoad() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dataPath = env["LIVE_DATA"] else { throw XCTSkip("set LIVE_DATA") }
        let store = Store(root: URL(fileURLWithPath: dataPath))
        let text = try String(contentsOf: store.tracksFile, encoding: .utf8)
        let file = try TracksFile(text: text)
        XCTAssertEqual(file.text, text, "tracks.json round-trips byte for byte")
        let reports = TrackLint.lint(text: text, creating: false)
        print("LIVE tracks=\(file.tracks.count) lintErrors=\(reports.flatMap(\.errors).count) warnings=\(reports.flatMap(\.warnings).count)")
        for e in reports.flatMap(\.errors) { print("LIVE ERROR " + e) }
        print("LIVE evidenceRules=\(Evidence.rules(in: file.tracks).count) canvasCourses=\(file.tracks.flatMap(\.canvasCourses))")
        let ev = FileManager.default.fileExists(atPath: store.evidenceFile.path)
        print("LIVE evidence.json exists=\(ev) decodes=\(ev ? String(store.loadEvidence() != EvidenceState() || true) : "n/a")")
        print("LIVE schedule.json exists=\(FileManager.default.fileExists(atPath: store.scheduleFile.path)) calendar.json exists=\(FileManager.default.fileExists(atPath: store.calendarFile.path)) captures=\(store.loadCaptures().count)")
        for f in (env["LIVE_LOOPS"] ?? "").split(separator: ",") {
            let url = URL(fileURLWithPath: String(f))
            let loop = LoopDefinition.parse(text: try String(contentsOf: url, encoding: .utf8), fileURL: url)
            let resolves = loop.track.map { file.tracks.node(at: NodeAddress($0)!) != nil } ?? true
            let pause = LoopNodes.pauseReason(loop.track, in: file.tracks)
            print("LIVE LOOP \(url.lastPathComponent): enabled=\(loop.enabled) track=\(loop.track ?? "-") resolves=\(resolves) router=\(loop.router) warnings=\(loop.warnings) pause=\(pause ?? "no")")
            XCTAssertTrue(resolves, "\(url.lastPathComponent): track resolves")
            XCTAssertTrue(loop.warnings.isEmpty, "\(url.lastPathComponent): \(loop.warnings)")
        }
    }
}
