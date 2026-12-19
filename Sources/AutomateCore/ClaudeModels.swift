import Foundation

/// Models offered in the pickers. A family name ("fable") is passed to `claude --model` as an alias, which the CLI
/// maps to that family's newest version; a full id ("claude-fable-5-1") pins one version.
/// The ids come from the CLI's own model catalog (claude 2.1.322). Add new versions here when the CLI ships them.
public enum ClaudeModels {
    public struct Choice: Hashable, Sendable {
        public let id: String
        public let label: String
    }

    /// Always the newest version of each family.
    public static let newest: [Choice] = [
        Choice(id: "opus", label: "Opus"),
        Choice(id: "sonnet", label: "Sonnet"),
        Choice(id: "haiku", label: "Haiku"),
        Choice(id: "fable", label: "Fable"),
    ]

    /// Pinned versions, newest first within each family.
    public static let versions: [Choice] = [
        Choice(id: "claude-opus-5-5", label: "Opus 5.5"),
        Choice(id: "claude-opus-5", label: "Opus 5"),
        Choice(id: "claude-opus-4-8", label: "Opus 4.8"),
        Choice(id: "claude-sonnet-5-5", label: "Sonnet 5.5"),
        Choice(id: "claude-sonnet-5", label: "Sonnet 5"),
        Choice(id: "claude-haiku-5-5", label: "Haiku 5.5"),
        Choice(id: "claude-haiku-4-5", label: "Haiku 4.5"),
        Choice(id: "claude-fable-5-2", label: "Fable 5.2"),
        Choice(id: "claude-fable-5-1", label: "Fable 5.1"),
        Choice(id: "claude-fable-5", label: "Fable 5"),
    ]

    /// Models that run on this Mac through Ollama (`LocalModel`), not on Anthropic. "local:" + the Ollama model name.
    public static let local: [Choice] = [
        Choice(id: "local:qwen3.5-9b-abliterated-32k", label: "Local · Qwen3.5 9B (abliterated)"),
    ]

    /// Gemini models through Google's Antigravity CLI (`AgyCLI`): "agy:" + the agy model family. Effort comes from
    /// Automate's effort setting.
    public static let agy: [Choice] = [
        Choice(id: "agy:gemini-4-neon", label: "Gemini 4 Neon (agy)"),
        Choice(id: "agy:gemini-4-carbon", label: "Gemini 4 Carbon (agy)"),
        Choice(id: "agy:gemini-4-hydrogen", label: "Gemini 4 Hydrogen (agy)"),
    ]

    public static var all: [Choice] { newest + versions + local + agy }
    public static var ids: [String] { all.map(\.id) }

    public static let localPrefix = "local:"
    public static let agyPrefix = "agy:"

    /// True for an "agy:<model>" id (runs on the Antigravity CLI, not Claude Code).
    public static func isAgy(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.hasPrefix(agyPrefix) && id.count > agyPrefix.count
    }

    /// True for a "local:<ollama model>" id.
    public static func isLocal(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.hasPrefix(localPrefix) && id.count > localPrefix.count
    }

    /// What goes to `--model`: the Ollama name for a local model, the agy name for an agy one, anything else unchanged.
    public static func cliName(_ id: String) -> String {
        if isLocal(id) { return String(id.dropFirst(localPrefix.count)) }
        if isAgy(id) { return String(id.dropFirst(agyPrefix.count)) }
        return id
    }

    /// Display name for any model string: known ids get their label; other full ids ("claude-fable-5-2") are
    /// turned into "Fable 5.2"; other local ids read "Local · <ollama name>"; anything else is shown as typed.
    public static func label(for id: String) -> String {
        if let c = all.first(where: { $0.id == id }) { return c.label }
        if isLocal(id) { return "Local · " + cliName(id) }
        if isAgy(id) { return cliName(id) + " (agy)" }
        let parts = id.split(separator: "-").map(String.init)
        if parts.count >= 3, parts[0] == "claude", parts[1].allSatisfy(\.isLetter),
           parts.dropFirst(2).allSatisfy({ $0.allSatisfy(\.isNumber) && $0.count <= 2 }) {
            return parts[1].capitalized + " " + parts.dropFirst(2).joined(separator: ".")
        }
        return id.contains("-") ? id : id.capitalized
    }
}
