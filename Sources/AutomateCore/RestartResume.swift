import Foundation

/// Restarting Automate (to install an update) stops every thread mid-turn. The install script writes the threads
/// that were working to `<data>/resume-after-restart.json` before it quits Automate; on the next launch each of them
/// gets a note to carry on (a dispatched task's answer still goes to its coordinator).
public enum RestartResume {
    public static let fileName = "resume-after-restart.json"

    public static let note = "[Automate] Automate restarted to install an update and cut your last turn off. "
        + "Pick up where you left off (check what you'd already done before redoing anything)."

    /// Thread ids from the file's JSON: `{"threads": ["<uuid>", …]}` or a bare array. Duplicates dropped, order kept.
    public static func parse(_ data: Data) -> [UUID] {
        let obj = try? JSONSerialization.jsonObject(with: data)
        let list = (obj as? [String: Any])?["threads"] as? [Any] ?? obj as? [Any] ?? []
        var seen = Set<UUID>()
        return list.compactMap { ($0 as? String).flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) } }
            .filter { seen.insert($0).inserted }
    }

    /// Read and delete the file (so a crash on launch can't resend). Ignored if it's over a day old: that restart
    /// is long past.
    public static func take(from dir: URL, now: Date = Date()) -> [UUID] {
        let file = dir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: file) else { return [] }
        let written = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? now
        try? FileManager.default.removeItem(at: file)
        return now.timeIntervalSince(written) > 86_400 ? [] : parse(data)
    }
}
