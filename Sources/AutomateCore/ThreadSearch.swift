import Foundation

/// The Threads page filter: every word of the query must appear in one of the fields (case- and accent-insensitive).
public enum ThreadSearch {
    public static func matches(_ query: String, _ fields: [String]) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return true }
        let hay = fields.joined(separator: " ")
        return words.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
