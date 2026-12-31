import Foundation

public struct CorrectionRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var from: String
    public var to: String
    public var wholeWord: Bool
    public var caseSensitive: Bool

    public init(id: UUID = UUID(), from: String, to: String, wholeWord: Bool = true, caseSensitive: Bool = false) {
        self.id = id
        self.from = from
        self.to = to
        self.wholeWord = wholeWord
        self.caseSensitive = caseSensitive
    }
}

public enum VocabularyStore {
    public static var url: URL {
        AppPaths.supportRoot.appendingPathComponent("corrections.json")
    }

    public static func load() -> [CorrectionRule] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([CorrectionRule].self, from: data)) ?? []
    }

    public static func save(_ rules: [CorrectionRule]) throws {
        try AppPaths.ensureDirectories()
        try JSONEncoder().encode(rules).write(to: url, options: .atomic)
    }

    public static func apply(_ text: String, rules: [CorrectionRule]) -> String {
        var out = text
        for rule in rules where !rule.from.isEmpty {
            let (next, _) = TranscriptEdit.findReplace(
                lines: [TranscriptLine(start: 0, end: 0, text: out, language: "en", languageConfidence: 1, speaker: "", source: "")],
                find: rule.from,
                replace: rule.to,
                caseSensitive: rule.caseSensitive,
                wholeWord: rule.wholeWord
            )
            out = next.first?.text ?? out
        }
        return out
    }

    public static func apply(lines: [TranscriptLine], rules: [CorrectionRule]) -> [TranscriptLine] {
        lines.map { line in
            var copy = line
            copy.text = apply(line.text, rules: rules)
            return copy
        }
    }
}
