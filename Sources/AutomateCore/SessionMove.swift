import Foundation

/// Claude Code keeps each conversation under `~/.claude/projects/<folder name>/<session>.jsonl`, and
/// `--resume` only looks in the folder for the directory it runs in. Moving a thread to another project
/// therefore copies its session there first (the original stays, so nothing is lost if the move goes wrong).
public enum SessionMove {
    /// Claude Code's folder name for a working directory: every character that isn't a letter or digit
    /// becomes "-" (`/Users/a/Notes etc.` → `-Users-a-Notes-etc-`).
    public static func folderName(for path: String) -> String {
        String(path.unicodeScalars.map { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) ? Character($0) : "-" })
    }

    /// The session's file in any project folder, or nil.
    public static func find(sessionId: String, root: URL = SessionImport.defaultRoot) -> URL? {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let f = dir.appendingPathComponent(sessionId + ".jsonl")
            if fm.fileExists(atPath: f.path) { return f }
        }
        return nil
    }

    public enum Failure: Error, Equatable {
        case notFound
        case copyFailed(String)
    }

    /// Make the session resumable from `cwd`: copies `<id>.jsonl` (and its `<id>/` folder of sub-agent and
    /// tool-result files, if any) into `cwd`'s project folder. Returns the destination file.
    @discardableResult
    public static func copy(sessionId: String, toWorkingDirectory cwd: String,
                            root: URL = SessionImport.defaultRoot) throws -> URL {
        guard let source = find(sessionId: sessionId, root: root) else { throw Failure.notFound }
        let fm = FileManager.default
        let destDir = root.appendingPathComponent(folderName(for: cwd), isDirectory: true)
        let dest = destDir.appendingPathComponent(source.lastPathComponent)
        if dest.standardizedFileURL.path == source.standardizedFileURL.path { return dest }
        do {
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            try replace(dest, with: source)
            let extras = source.deletingPathExtension()
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: extras.path, isDirectory: &isDir), isDir.boolValue {
                try replace(destDir.appendingPathComponent(sessionId, isDirectory: true), with: extras)
            }
        } catch {
            throw Failure.copyFailed(error.localizedDescription)
        }
        return dest
    }

    private static func replace(_ dest: URL, with source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: source, to: dest)
    }
}
