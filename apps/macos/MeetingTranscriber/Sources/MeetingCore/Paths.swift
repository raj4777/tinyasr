import Foundation

public enum AppPaths {
    public static let appName = "MeetingTranscriber"

    public static var documentsRoot: URL {
        if let custom = UserDefaults.standard.string(forKey: "storageFolder"), !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
    }

    public static var supportRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(appName, isDirectory: true)
    }

    public static var modelsDir: URL {
        supportRoot.appendingPathComponent("models", isDirectory: true)
    }

    public static var voicesURL: URL {
        supportRoot.appendingPathComponent("voices.json")
    }

    public static func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: documentsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
    }
}

public enum RecordingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case online
    case inPerson

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .online: return "Online meeting"
        case .inPerson: return "In-person / single mic"
        }
    }

    public var detail: String {
        switch self {
        case .online:
            return "Microphone plus system audio. Your speech is labeled Me; remote speech is split into Speakers."
        case .inPerson:
            return "Built-in microphone only. Everyone in the room is diarized, including you."
        }
    }
}
