import Foundation

/// Pictures in a reply that should reach your phone: Claude shows a local image file with markdown image syntax,
/// `![Home page](/path/to/home.png)`, and Automate sends each one after the text.
public enum PhoneImages {
    public static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp"]
    public static let maxBytes = 10_000_000
    public static let maxCount = 6

    /// The text with the sendable images taken out, and those images (existing local image files only, in order,
    /// no repeats). Relative paths are resolved against `base` (the thread's folder). Web images and anything
    /// that isn't a readable image file under `maxBytes` stay in the text as they were.
    public static func extract(from markdown: String, base: URL?) -> (text: String, images: [URL]) {
        guard markdown.contains("![") else { return (markdown, []) }
        let pattern = #"!\[([^\]\n]*)\]\(\s*(<[^>\n]+>|[^)\n]+?)(?:\s+"[^"\n]*")?\s*\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (markdown, []) }
        let ns = markdown as NSString
        var images: [URL] = []
        var text = ""
        var last = 0
        for m in regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length)) {
            var raw = ns.substring(with: m.range(at: 2))
            if raw.hasPrefix("<") { raw = String(raw.dropFirst().dropLast()) }
            guard let url = localImage(raw, base: base) else { continue }
            text += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = m.range.location + m.range.length
            if !images.contains(url), images.count < maxCount { images.append(url) }
        }
        guard !images.isEmpty else { return (markdown, []) }
        text += ns.substring(from: last)
        return (tidy(text), images)
    }

    static func localImage(_ raw: String, base: URL?) -> URL? {
        var path = raw.trimmingCharacters(in: .whitespaces)
        if path.lowercased().hasPrefix("file://") {
            guard let u = URL(string: path), u.isFileURL else { return nil }
            path = u.path
        } else if path.contains("://") || path.hasPrefix("data:") {
            return nil
        }
        path = path.removingPercentEncoding ?? path
        path = (path as NSString).expandingTildeInPath
        let url: URL
        if path.hasPrefix("/") { url = URL(fileURLWithPath: path) }
        else if let base { url = base.appendingPathComponent(path) }
        else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard extensions.contains(resolved.pathExtension.lowercased()),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxBytes,
              FileManager.default.isReadableFile(atPath: resolved.path) else { return nil }
        return resolved
    }

    /// Lines an image stood on alone are dropped; blank-line runs collapse.
    private static func tidy(_ s: String) -> String {
        var out: [String] = []
        for line in s.components(separatedBy: "\n") {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, out.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true { continue }
            out.append(blank ? "" : line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }

    /// What a thread is told when its reply goes to your phone.
    public static func threadPrompt(screenshotsDir: URL) -> String {
        """
        The user may read your reply on their phone: Automate texts it to them. To show them an image (for example a \
        screenshot of a page or UI you're designing, so they can review it from the phone), save it as a PNG or JPEG \
        and put it in your reply as a markdown image with its absolute path, e.g. ![Home page, phone width](\(screenshotsDir.path)/home.png). \
        Automate sends each such image after your text (up to \(maxCount), \(maxBytes / 1_000_000) MB each); \
        other images stay as text. Save screenshots in \(screenshotsDir.path) unless the project has its own place for them. \
        For a web page (including a local dev server), headless Chrome works without opening a window: \
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --hide-scrollbars \
        --force-device-scale-factor=2 --window-size=390,844 --screenshot=<file.png> <url> \
        (390,844 is a phone; use 1440,900 for desktop). Look at a screenshot yourself before sending it.
        """
    }
}
