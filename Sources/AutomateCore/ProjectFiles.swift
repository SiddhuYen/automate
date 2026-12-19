import Foundation

/// The files in a project folder that aren't threads: reports, notes, exports, images… (the "Files" page).
public enum ProjectFiles {
    public struct Entry: Hashable, Sendable, Identifiable {
        public var url: URL
        /// Path inside the project ("reports/2026-11-06-plan.md").
        public var relativePath: String
        public var modified: Date
        public var size: Int
        public var id: String { url.path }
        public var isDocument: Bool { ProjectFiles.documentExtensions.contains(url.pathExtension.lowercased()) }
        /// The top-level folder it's in ("reports"), or nil for files at the top.
        public var topFolder: String? {
            let parts = relativePath.split(separator: "/")
            return parts.count > 1 ? String(parts[0]) : nil
        }
    }

    /// What "Documents" shows: things people read, not code or data dumps.
    public static let documentExtensions: Set<String> = [
        "md", "markdown", "txt", "rtf", "pdf", "html", "htm", "csv", "tsv",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "mp4", "mov",
    ]

    /// Folders never worth listing (dependencies, build output, caches).
    public static let skippedFolders: Set<String> = [
        "node_modules", "build", ".build", "dist", "DerivedData", "Pods", "target", "__pycache__",
        "venv", "site-packages", "vendor", "blobs",
    ]

    /// Files under `root`, newest first. Hidden files and folders, `skippedFolders`, `*.egg-info` and any folder
    /// in `excluding` (other projects inside this one) are left out. Goes breadth-first, so files near the top
    /// (reports, notes) are always found even when a deep data folder runs into `scanLimit`.
    public static func list(root: URL, excluding: [URL] = [], limit: Int = 20_000, scanLimit: Int = 20_000) -> [Entry] {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        let skip = Set(excluding.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey]
        var out: [Entry] = []
        var queue = [base]
        var seen = 0
        var next = 0
        scan: while next < queue.count {
            let dir = queue[next]
            next += 1
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                seen += 1
                if seen > scanLimit { break scan }
                let v = try? url.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true && v?.isPackage != true {
                    let name = url.lastPathComponent
                    if !skippedFolders.contains(name), !name.hasSuffix(".egg-info"), !skip.contains(url.standardizedFileURL.path) {
                        queue.append(url)
                    }
                    continue
                }
                let path = url.standardizedFileURL.path
                let rel = path.hasPrefix(basePath) ? String(path.dropFirst(basePath.count)) : url.lastPathComponent
                out.append(Entry(url: url, relativePath: rel, modified: v?.contentModificationDate ?? .distantPast,
                                 size: v?.fileSize ?? 0))
            }
        }
        out.sort { $0.modified > $1.modified }
        // Up to `limit` of each kind, so a busy data folder can't push the reports out of "Documents".
        let docs = out.filter(\.isDocument).prefix(limit)
        let rest = out.filter { !$0.isDocument }.prefix(limit)
        return (docs + rest).sorted { $0.modified > $1.modified }
    }
}

/// File paths in Claude's replies (`reports/plan.md`, `/Users/a/x.swift:12`), so they can be clicked.
public enum FileLinks {
    /// The existing file or folder `text` names, or nil. Relative paths are looked up in `base`;
    /// a trailing `:line` or `:line:col` is ignored.
    /// The first of `bases` the relative path exists in (absolute and ~ paths ignore them).
    public static func resolve(_ text: String, bases: [URL]) -> URL? {
        if bases.isEmpty { return resolve(text, base: nil) }
        for b in bases { if let u = resolve(text, base: b) { return u } }
        return nil
    }

    public static func resolve(_ text: String, base: URL?) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !s.isEmpty, s.count < 1024, !s.contains("\n"), !s.contains("://"), !s.hasPrefix("-") else { return nil }
        if let r = s.range(of: #":\d+(:\d+)?$"#, options: .regularExpression) { s.removeSubrange(r) }
        if s.hasPrefix("file:") { s = String(s.dropFirst(5)) }
        let fm = FileManager.default
        let url: URL
        if s.hasPrefix("~") {
            url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
        } else if s.hasPrefix("/") {
            url = URL(fileURLWithPath: s)
        } else {
            // A bare word ("main", "PLAN") is too likely to be something else; need a folder or an extension.
            guard let base, s.contains("/") || s.contains(".") , !s.contains(" ") || s.contains("/") else { return nil }
            url = base.appendingPathComponent(s)
        }
        let standard = url.standardizedFileURL
        // "/" alone or the home folder are technically paths but never what a reply means.
        guard standard.path.count > 1, standard.path != fm.homeDirectoryForCurrentUser.path,
              fm.fileExists(atPath: standard.path) else { return nil }
        return standard
    }
}
