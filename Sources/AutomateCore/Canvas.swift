import Foundation

/// Canvas (the course site) set up in Settings → Connections → Canvas.
///
/// The token lives in `~/.config/canvas-token` (0600), the file a hand-written `canvas.sh` helper reads too, so there
/// is one place to replace it when it expires. The school's site ("https://canvas.example.edu") is kept in
/// connections.json. With a site set, Automate's own Canvas checks call the API directly (read-only GETs); without
/// one they fall back to a canvas.sh helper. Threads and loops may get it as an API (`api(site:)`) when switched on.
public enum CanvasConnection {
    public static var tokenFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/canvas-token")
    }

    /// Fixed id so the thread/loop API entry has a stable identity (never saved in the APIs list).
    public static let apiId = UUID(uuidString: "C4A7A500-0000-4000-8000-00000000CA7A")!

    public static func readToken(_ file: URL = tokenFile) -> String {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// When the token file was last written, nil if there is none.
    public static func tokenSaved(_ file: URL = tokenFile) -> Date? {
        guard !readToken(file).isEmpty else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Write the token, owner-only. Empty removes the file.
    public static func saveToken(_ token: String, file: URL = tokenFile) throws {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if t.isEmpty {
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            return
        }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        // Create it 0600 before any bytes go in, so the token is never readable by others, even briefly.
        if !fm.fileExists(atPath: file.path) {
            fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try h.truncate(atOffset: 0)
        try h.write(contentsOf: Data((t + "\n").utf8))
    }

    /// "canvas.example.edu", "https://canvas.example.edu/courses/1", "…/api/v1/" → "https://canvas.example.edu".
    /// nil when it isn't a web address.
    public static func normalizedSite(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = c.host, host.contains(".") else { return nil }
        return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
    }

    /// The site a canvas.sh helper calls ("…https://canvas.example.edu$p…"), to fill the field the first time.
    public static func siteFromHelper(_ script: String) -> String? {
        guard let r = script.range(of: #"https://[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) else { return nil }
        return normalizedSite(String(script[r]))
    }

    /// Where to make a new token.
    public static func tokenPage(site: String) -> URL? { URL(string: site + "/profile/settings") }

    /// A GET with the token. Exit codes match canvas.sh: 0 ok (body = JSON), 1 bad path, 2 no token,
    /// 3 token refused (401), 4 other HTTP status or no answer.
    public static func get(site: String, path: String, token: String,
                           send: (URLRequest) -> (Int, Data)? = Self.send) -> (Int32, String) {
        guard path.hasPrefix("/api/v1/"), let url = URL(string: site + path) else { return (1, "path must start with /api/v1/") }
        guard !token.isEmpty else { return (2, "") }
        guard let (code, data) = send(request(url, token: token)) else { return (4, "") }
        if code == 401 { return (3, "") }
        guard (200..<300).contains(code) else { return (4, "HTTP \(code)") }
        return (0, String(decoding: data, as: UTF8.self))
    }

    public static func request(_ url: URL, token: String) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = "GET"
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("Automate", forHTTPHeaderField: "User-Agent")
        return r
    }

    @Sendable public static func send(_ req: URLRequest) -> (Int, Data)? {
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Int, Data)?
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse { result = (http.statusCode, data ?? Data()) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 25)
        return result
    }

    /// One line for the Test button from GET /api/v1/users/self.
    public static func testSummary(status: Int32, body: String) -> String {
        switch status {
        case 0:
            let obj = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            let name = (obj?["name"] as? String) ?? (obj?["short_name"] as? String)
            return "Works" + (name.map { ": signed in as \($0)." } ?? ".")
        case 2: return "No token saved yet."
        case 3: return "Canvas refused the token (expired or deleted). Make a new one and paste it here."
        case 1: return "That site address doesn't look right."
        default: return body.isEmpty ? "Couldn't reach Canvas at that address." : "Canvas answered \(body)."
        }
    }

    /// Canvas as an API entry for threads and loops ($AUTOMATE_API_CANVAS_URL / _KEY), read-only by instruction.
    public static func api(site: String) -> APIConnection {
        var a = APIConnection()
        a.id = apiId
        a.name = "Canvas"
        a.baseURL = site + "/api/v1"
        a.auth = .bearer
        a.notes = "The user's school Canvas (courses, assignments, submissions, grades, announcements). READ ONLY: "
            + "send GET requests only. Never POST, PUT or DELETE: no submitting, commenting, or changing anything "
            + "unless the user explicitly asks for that exact action. Lists are paged: add per_page=100. "
            + "Useful: /courses?enrollment_state=active, /courses/<id>/assignments?include[]=submission, "
            + "/users/self/upcoming_events."
        a.enabled = true
        return a
    }
}
