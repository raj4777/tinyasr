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
}

public struct MeetingRecord: Codable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var mode: RecordingMode
    public var languages: [String]
    public var expectedSpeakers: Int?
    public var duration: Float
    public var lines: [TranscriptLine]
    public var speakerNames: [String: String]
    public var folder: String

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
        folder: String
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.mode = mode
        self.languages = languages
        self.expectedSpeakers = expectedSpeakers
        self.duration = duration
        self.lines = lines
        self.speakerNames = speakerNames
        self.folder = folder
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
}

public enum TranscriptExport {
    public static func txt(_ meeting: MeetingRecord) -> String {
        meeting.renamedLines().map { line in
            "[\(stamp(line.start))] \(line.speaker) (\(line.language)): \(line.text)"
        }.joined(separator: "\n") + "\n"
    }

    public static func markdown(_ meeting: MeetingRecord) -> String {
        var out = "# \(meeting.title)\n\n"
        out += "- Mode: \(meeting.mode.title)\n"
        out += "- Languages: \(meeting.languages.joined(separator: ", "))\n\n"
        for line in meeting.renamedLines() {
            out += "**\(stamp(line.start)) · \(line.speaker) · \(line.language)**  \n\(line.text)\n\n"
        }
        return out
    }

    public static func srt(_ meeting: MeetingRecord) -> String {
        meeting.renamedLines().enumerated().map { i, line in
            "\(i + 1)\n\(srtStamp(line.start)) --> \(srtStamp(line.end))\n\(line.speaker): \(line.text)\n"
        }.joined(separator: "\n")
    }

    public static func stamp(_ t: Float) -> String {
        let s = max(0, Int(t.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    private static func srtStamp(_ t: Float) -> String {
        let ms = max(0, Int((t * 1000).rounded()))
        let h = ms / 3_600_000
        let m = (ms % 3_600_000) / 60_000
        let s = (ms % 60_000) / 1000
        let milli = ms % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, milli)
    }
}
