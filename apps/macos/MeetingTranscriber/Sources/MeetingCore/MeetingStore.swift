import Foundation

public enum MeetingStore {
    public static func list() -> [MeetingRecord] {
        let root = AppPaths.documentsRoot
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return items.compactMap { url -> MeetingRecord? in
            let json = url.appendingPathComponent("meeting.json")
            guard let data = try? Data(contentsOf: json) else { return nil }
            return try? decoder.decode(MeetingRecord.self, from: data)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    public static func save(_ meeting: MeetingRecord) throws {
        let dir = URL(fileURLWithPath: meeting.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(meeting)
        try data.write(to: dir.appendingPathComponent("meeting.json"), options: .atomic)
        try TranscriptExport.txt(meeting).write(to: dir.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try TranscriptExport.markdown(meeting).write(to: dir.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        try TranscriptExport.srt(meeting).write(to: dir.appendingPathComponent("transcript.srt"), atomically: true, encoding: .utf8)
    }

    public static func makeFolder(date: Date = Date()) throws -> URL {
        try AppPaths.ensureDirectories()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let dir = AppPaths.documentsRoot.appendingPathComponent(fmt.string(from: date), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
