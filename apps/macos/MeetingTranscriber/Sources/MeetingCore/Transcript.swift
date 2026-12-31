import Foundation

public struct TranscriptLine: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var start: Float
    public var end: Float
    public var text: String
    public var language: String
    public var languageConfidence: Float
    public var speaker: String
    public var source: String

    public init(
        id: UUID = UUID(),
        start: Float,
        end: Float,
        text: String,
        language: String,
        languageConfidence: Float,
        speaker: String,
        source: String
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.language = language
        self.languageConfidence = languageConfidence
        self.speaker = speaker
        self.source = source
    }

    /// TinyASR does not expose word-level ASR scores. Flag segments whose language ID
    /// was unsure, or whose text was cut off, so the editor can highlight them.
    public var needsReview: Bool {
        (languageConfidence > 0 && languageConfidence < 0.55)
            || text.hasSuffix("...")
            || text.hasSuffix("…")
            || languageConfidence == 0
    }
}

public enum HighlightKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case important
    case action
    case question

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .important: return "Important"
        case .action: return "Action item"
        case .question: return "Question"
        }
    }
}

public struct TranscriptHighlight: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var lineID: UUID
    public var startOffset: Int
    public var endOffset: Int
    public var kind: HighlightKind
    public var note: String
    public var snippet: String

    public init(
        id: UUID = UUID(),
        lineID: UUID,
        startOffset: Int,
        endOffset: Int,
        kind: HighlightKind,
        note: String = "",
        snippet: String
    ) {
        self.id = id
        self.lineID = lineID
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.kind = kind
        self.note = note
        self.snippet = snippet
    }
}

public struct StreamLanguages: Codable, Hashable, Sendable {
    public var autoDetect: Bool
    public var languages: [String]

    public init(autoDetect: Bool = true, languages: [String] = ModelCatalog.defaultExpected) {
        self.autoDetect = autoDetect
        self.languages = languages.isEmpty ? ModelCatalog.defaultExpected : languages
    }
}

public struct MeetingRecord: Codable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var mode: RecordingMode
    public var languages: [String]
    public var micLanguages: StreamLanguages
    public var systemLanguages: StreamLanguages
    public var expectedSpeakers: Int?
    public var duration: Float
    public var lines: [TranscriptLine]
    public var speakerNames: [String: String]
    public var folder: String
    public var savedTranscriptPath: String?
    public var highlights: [TranscriptHighlight]
    public var audioFiles: [String]

    public init(
        id: String,
        title: String,
        createdAt: Date,
        mode: RecordingMode,
        languages: [String],
        expectedSpeakers: Int?,
        duration: Float,
        lines: [TranscriptLine],
        speakerNames: [String: String] = [:],
        folder: String,
        micLanguages: StreamLanguages? = nil,
        systemLanguages: StreamLanguages? = nil,
        savedTranscriptPath: String? = nil,
        highlights: [TranscriptHighlight] = [],
        audioFiles: [String] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.mode = mode
        self.languages = languages
        self.micLanguages = micLanguages ?? StreamLanguages(languages: languages)
        self.systemLanguages = systemLanguages ?? StreamLanguages(languages: languages)
        self.expectedSpeakers = expectedSpeakers
        self.duration = duration
        self.lines = lines
        self.speakerNames = speakerNames
        self.folder = folder
        self.savedTranscriptPath = savedTranscriptPath
        self.highlights = highlights
        self.audioFiles = audioFiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        mode = try c.decode(RecordingMode.self, forKey: .mode)
        languages = try c.decodeIfPresent([String].self, forKey: .languages) ?? ModelCatalog.defaultExpected
        micLanguages = try c.decodeIfPresent(StreamLanguages.self, forKey: .micLanguages) ?? StreamLanguages(languages: languages)
        systemLanguages = try c.decodeIfPresent(StreamLanguages.self, forKey: .systemLanguages) ?? StreamLanguages(languages: languages)
        expectedSpeakers = try c.decodeIfPresent(Int.self, forKey: .expectedSpeakers)
        duration = try c.decodeIfPresent(Float.self, forKey: .duration) ?? 0
        lines = try c.decodeIfPresent([TranscriptLine].self, forKey: .lines) ?? []
        speakerNames = try c.decodeIfPresent([String: String].self, forKey: .speakerNames) ?? [:]
        folder = try c.decode(String.self, forKey: .folder)
        savedTranscriptPath = try c.decodeIfPresent(String.self, forKey: .savedTranscriptPath)
        highlights = try c.decodeIfPresent([TranscriptHighlight].self, forKey: .highlights) ?? []
        audioFiles = try c.decodeIfPresent([String].self, forKey: .audioFiles) ?? []
    }

    public func displaySpeaker(_ raw: String) -> String {
        speakerNames[raw] ?? raw
    }

    public func renamedLines() -> [TranscriptLine] {
        lines.map { line in
            var copy = line
            copy.speaker = displaySpeaker(line.speaker)
            return copy
        }
    }

    public var speakers: [String] {
        Array(Set(lines.map(\.speaker))).sorted()
    }
}

public enum TranscriptExport {
    public static func txt(_ meeting: MeetingRecord) -> String {
        var out = highlightsSection(meeting, markdown: false)
        out += meeting.renamedLines().map { line in
            "[\(stamp(line.start))] \(line.speaker) (\(line.language)): \(markedText(line, meeting: meeting, style: .plain))"
        }.joined(separator: "\n") + "\n"
        return out
    }

    public static func markdown(_ meeting: MeetingRecord) -> String {
        var out = "# \(meeting.title)\n\n"
        out += "- Mode: \(meeting.mode.title)\n"
        out += "- Languages: \(meeting.languages.joined(separator: ", "))\n\n"
        out += highlightsSection(meeting, markdown: true)
        for line in meeting.renamedLines() {
            out += "**\(stamp(line.start)) · \(line.speaker) · \(line.language)**  \n\(markedText(line, meeting: meeting, style: .markdown))\n\n"
        }
        return out
    }

    public static func srt(_ meeting: MeetingRecord) -> String {
        meeting.renamedLines().enumerated().map { i, line in
            "\(i + 1)\n\(srtStamp(line.start)) --> \(srtStamp(line.end))\n\(line.speaker): \(line.text)\n"
        }.joined(separator: "\n")
    }

    public static func rtf(_ meeting: MeetingRecord) -> String {
        var body = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}{\\colortbl;\\red255\\green230\\blue120;\\red160\\green220\\blue160;\\red160\\green200\\blue255;}\\f0\\fs24\n"
        body += "{\\b \(escapeRTF(meeting.title))}\\par\\par\n"
        if !meeting.highlights.isEmpty {
            body += "{\\b Highlights}\\par\n"
            for h in meeting.highlights {
                body += "\(escapeRTF(h.kind.title)): \(escapeRTF(h.snippet))"
                if !h.note.isEmpty { body += " — \(escapeRTF(h.note))" }
                body += "\\par\n"
            }
            body += "\\par\n"
        }
        for line in meeting.renamedLines() {
            body += "{\\b \(escapeRTF(stamp(line.start)))  \(escapeRTF(line.speaker))  \(escapeRTF(line.language))}\\par\n"
            body += "\(markedText(line, meeting: meeting, style: .rtf))\\par\\par\n"
        }
        body += "}"
        return body
    }

    private enum MarkStyle { case plain, markdown, rtf }

    private static func highlightsSection(_ meeting: MeetingRecord, markdown: Bool) -> String {
        guard !meeting.highlights.isEmpty else { return "" }
        var out = markdown ? "## Highlights\n\n" : "Highlights\n"
        for h in meeting.highlights {
            let line = meeting.lines.first { $0.id == h.lineID }
            let stampText = line.map { stamp($0.start) } ?? ""
            if markdown {
                out += "- **\(h.kind.title)** [\(stampText)] \(h.snippet)"
            } else {
                out += "- \(h.kind.title) [\(stampText)] \(h.snippet)"
            }
            if !h.note.isEmpty { out += " — \(h.note)" }
            out += "\n"
        }
        return out + "\n"
    }

    private static func markedText(_ line: TranscriptLine, meeting: MeetingRecord, style: MarkStyle) -> String {
        let marks = meeting.highlights.filter { $0.lineID == line.id }.sorted { $0.startOffset < $1.startOffset }
        guard !marks.isEmpty else {
            return style == .rtf ? escapeRTF(line.text) : line.text
        }
        let chars = Array(line.text)
        var out = ""
        var i = 0
        for mark in marks {
            let s = max(0, min(chars.count, mark.startOffset))
            let e = max(s, min(chars.count, mark.endOffset))
            if i < s {
                let chunk = String(chars[i..<s])
                out += style == .rtf ? escapeRTF(chunk) : chunk
            }
            let chunk = String(chars[s..<e])
            switch style {
            case .plain: out += "[\(chunk)]"
            case .markdown: out += "**\(chunk)**"
            case .rtf:
                let color = mark.kind == .important ? 1 : (mark.kind == .action ? 2 : 3)
                out += "{\\highlight\(color)\\b \(escapeRTF(chunk))}"
            }
            i = e
        }
        if i < chars.count {
            let chunk = String(chars[i...])
            out += style == .rtf ? escapeRTF(chunk) : chunk
        }
        return out
    }

    public static func stamp(_ t: Float) -> String {
        let s = max(0, Int(t.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    public static func stampPrecise(_ t: Float) -> String {
        let ms = max(0, Int((t * 1000).rounded()))
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, (ms % 3_600_000) / 60_000, (ms % 60_000) / 1000, ms % 1000)
    }

    private static func srtStamp(_ t: Float) -> String {
        let ms = max(0, Int((t * 1000).rounded()))
        let h = ms / 3_600_000
        let m = (ms % 3_600_000) / 60_000
        let s = (ms % 60_000) / 1000
        let milli = ms % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, milli)
    }

    private static func escapeRTF(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
            .replacingOccurrences(of: "\n", with: "\\par ")
            .utf16.map { unit in
                // RTF is 7-bit: Hindi, Russian, dashes and so on need \\uN escapes.
                unit < 128 ? String(UnicodeScalar(UInt8(unit))) : "\\u\(Int16(bitPattern: unit))?"
            }.joined()
    }
}

public enum TranscriptEdit {
    public static func split(_ line: TranscriptLine, at offset: Int) -> (TranscriptLine, TranscriptLine)? {
        let text = line.text
        guard offset > 0, offset < text.count else { return nil }
        let idx = text.index(text.startIndex, offsetBy: offset)
        let left = String(text[..<idx]).trimmingCharacters(in: .whitespaces)
        let right = String(text[idx...]).trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        let frac = Float(offset) / Float(max(text.count, 1))
        let mid = line.start + (line.end - line.start) * frac
        var a = line
        var b = line
        a.id = UUID()
        b.id = UUID()
        a.text = left
        b.text = right
        a.end = mid
        b.start = mid
        return (a, b)
    }

    public static func merge(_ a: TranscriptLine, _ b: TranscriptLine) -> TranscriptLine {
        var out = a
        out.end = max(a.end, b.end)
        out.text = (a.text + " " + b.text).trimmingCharacters(in: .whitespaces)
        if a.language != b.language { out.languageConfidence = min(a.languageConfidence, b.languageConfidence) }
        return out
    }

    public static func findReplace(
        lines: [TranscriptLine],
        find: String,
        replace: String,
        caseSensitive: Bool,
        wholeWord: Bool
    ) -> ([TranscriptLine], Int) {
        guard !find.isEmpty else { return (lines, 0) }
        var count = 0
        let out = lines.map { line -> TranscriptLine in
            var copy = line
            let (text, n) = replaceAll(in: line.text, find: find, replace: replace, caseSensitive: caseSensitive, wholeWord: wholeWord)
            copy.text = text
            count += n
            return copy
        }
        return (out, count)
    }

    private static func replaceAll(in text: String, find: String, replace: String, caseSensitive: Bool, wholeWord: Bool) -> (String, Int) {
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        if !wholeWord {
            // Walk forward through the original so a replacement containing `find` is not matched again.
            var count = 0
            var result = ""
            var from = text.startIndex
            while let range = text.range(of: find, options: options, range: from..<text.endIndex) {
                result += text[from..<range.lowerBound] + replace
                from = range.upperBound
                count += 1
            }
            return (result + text[from...], count)
        }
        // Not \\b: it treats Hindi vowel signs as word breaks and fails next to punctuation.
        let pattern = "(?<![\\p{L}\\p{M}\\p{N}_])\(NSRegularExpression.escapedPattern(for: find))(?![\\p{L}\\p{M}\\p{N}_])"
        let regexOptions: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: regexOptions) else { return (text, 0) }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        let replaced = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: NSRegularExpression.escapedTemplate(for: replace))
        return (replaced, matches.count)
    }
}
