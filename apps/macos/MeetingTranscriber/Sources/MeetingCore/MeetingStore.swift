import Foundation

public enum MeetingStore {
    public static func list() -> [MeetingRecord] {
        let root = AppPaths.documentsRoot
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return items.compactMap { url -> MeetingRecord? in
            load(fromFolder: url)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    public static func load(fromFolder url: URL) -> MeetingRecord? {
        let json = url.appendingPathComponent("meeting.json")
        guard let data = try? Data(contentsOf: json) else { return nil }
        return try? decoder.decode(MeetingRecord.self, from: data)
    }

    public static func load(fromJSON url: URL) throws -> MeetingRecord {
        let data = try Data(contentsOf: url)
        var meeting = try decoder.decode(MeetingRecord.self, from: data)
        if meeting.folder.isEmpty {
            meeting.folder = url.deletingLastPathComponent().path
        }
        return meeting
    }

    public static func save(_ meeting: MeetingRecord) throws {
        let dir = URL(fileURLWithPath: meeting.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(meeting)
        try data.write(to: dir.appendingPathComponent("meeting.json"), options: .atomic)
        try TranscriptExport.txt(meeting).write(to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try TranscriptExport.markdown(meeting).write(to: dir.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        try TranscriptExport.srt(meeting).write(to: dir.appendingPathComponent("transcript.srt"), atomically: true, encoding: .utf8)
        try TranscriptExport.rtf(meeting).write(to: dir.appendingPathComponent("transcript.rtf"), atomically: true, encoding: .utf8)
        try? DocxExport.write(meeting, to: dir.appendingPathComponent("transcript.docx"))
    }

    public static func interruptedFolders() -> [URL] {
        let root = AppPaths.documentsRoot
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return items.filter { url in
            FileManager.default.fileExists(atPath: url.appendingPathComponent("recording.inprogress").path)
        }
    }

    public static func purgeOldAudio(olderThanDays days: Int) {
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        for meeting in list() where meeting.createdAt < cutoff {
            let dir = URL(fileURLWithPath: meeting.folder)
            for name in meeting.audioFiles + ["mic.wav", "system.wav", "mixed.wav", "mic.m4a", "system.m4a", "mixed.m4a", "mic.partial.wav", "system.partial.wav"] {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    public static func makeFolder(date: Date = Date()) throws -> URL {
        try AppPaths.ensureDirectories()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = fmt.string(from: date)
        var dir = AppPaths.documentsRoot.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: dir.path) {
            dir = AppPaths.documentsRoot.appendingPathComponent("\(name)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Start time encoded in a meeting folder name.
    public static func date(fromFolder url: URL) -> Date? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return fmt.date(from: String(url.lastPathComponent.prefix(19)))
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
