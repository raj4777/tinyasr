import Foundation

public struct ASRWord: Codable, Hashable {
    public var text: String
    public var start: Float
    public var end: Float
    public var join: Bool?

    public var attaches: Bool { join == true }

    public init(text: String, start: Float, end: Float, join: Bool? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }
}

enum JSONBits {
    static func words(from json: String) -> [ASRWord] {
        guard let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([ASRWord].self, from: data)) ?? []
    }

    static func events(from json: String) -> [[String: Any]] {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr
    }

    static func words(from any: Any?) -> [ASRWord] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { item in
            guard let text = item["text"] as? String else { return nil }
            let start = (item["start"] as? NSNumber)?.floatValue ?? 0
            let end = (item["end"] as? NSNumber)?.floatValue ?? 0
            let join = item["join"] as? Bool
            return ASRWord(text: text, start: start, end: end, join: join)
        }
    }

    static func join(_ words: [ASRWord]) -> String {
        var out = ""
        for (i, w) in words.enumerated() {
            if i > 0 && !w.attaches && !out.hasSuffix("\n") { out += " " }
            out += w.text
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
