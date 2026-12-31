import COrt
import Foundation

public struct SpeakerTurn: Codable, Hashable, Sendable {
    public var start: Float
    public var end: Float
    public var speaker: String
    public var embeddingIndex: Int
}

public struct VoiceProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var embedding: [Float]
    public var isMe: Bool

    public init(id: String, name: String, embedding: [Float], isMe: Bool) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.isMe = isMe
    }
}

public final class Diarizer: @unchecked Sendable {
    private var engine: OpaquePointer?
    public var profiles: [VoiceProfile] = []

    public init() {}

    deinit { if let engine { ort_engine_free(engine) } }

    public func load(modelPath: String) throws {
        if engine != nil { return }
        var err = [CChar](repeating: 0, count: 512)
        engine = modelPath.withCString { ort_engine_new($0, &err, 512) }
        guard engine != nil else { throw DiarizerError.load(String(cString: err)) }
    }

    public func embed(audio: [Float]) throws -> [Float] {
        guard let engine else { throw DiarizerError.load("speaker model not loaded") }
        let feats = Fbank.compute(audio)
        guard feats.count >= 10 else { throw DiarizerError.tooShort }
        let flat = Fbank.flatten(feats)
        var emb = [Float](repeating: 0, count: 256)
        var err = [CChar](repeating: 0, count: 512)
        let rc = flat.withUnsafeBufferPointer { buf in
            ort_embed(engine, buf.baseAddress, Int32(feats.count), &emb, &err, 512)
        }
        guard rc == 0 else { throw DiarizerError.infer(String(cString: err)) }
        return l2(emb)
    }

    /// `ranges` are the stretches (in samples) that hold recognized words.
    public func diarize(
        audio: [Float],
        ranges: [(Int, Int)],
        expectedSpeakers: Int?,
        labelPrefix: String,
        matchMe: Bool
    ) throws -> [SpeakerTurn] {
        var windows: [(start: Int, end: Int, embedding: [Float])] = []
        let win = 16_000 * 2
        let minimum = 16_000 / 2
        for (rawStart, rawEnd) in ranges {
            // Word times are tight; a little margin helps short lines.
            let s = max(0, rawStart - 1600)
            let e = min(audio.count, rawEnd + 1600)
            guard e - s >= minimum else { continue }
            let parts = max(1, Int((Double(e - s) / Double(win)).rounded()))
            for i in 0..<parts {
                let a = s + (e - s) * i / parts
                let b = s + (e - s) * (i + 1) / parts
                if let emb = try? embed(audio: Array(audio[a..<b])) { windows.append((a, b, emb)) }
            }
        }
        guard !windows.isEmpty else { return [] }
        let seconds = windows.map { Float($0.end - $0.start) / 16000 }
        let labels = SpeakerClustering.cluster(windows.map(\.embedding), seconds: seconds, expected: expectedSpeakers)

        // Match enrolled voices per cluster, not per window: one noisy window must not rename a turn.
        var names: [Int: String] = [:]
        for label in Set(labels) {
            var center = [Float](repeating: 0, count: 256)
            for (i, w) in windows.enumerated() where labels[i] == label {
                for k in 0..<256 { center[k] += w.embedding[k] * seconds[i] }
            }
            names[label] = matchProfile(l2(center), onlyMe: matchMe) ?? (matchMe ? matchProfile(l2(center), onlyMe: false) : nil)
        }
        var turns: [SpeakerTurn] = []
        for (i, w) in windows.enumerated() {
            let name = names[labels[i]] ?? "\(labelPrefix) \(labels[i] + 1)"
            let start = Float(w.start) / 16000
            let end = Float(w.end) / 16000
            if var last = turns.last, last.speaker == name, start - last.end < 0.4 {
                last.end = end
                turns[turns.count - 1] = last
            } else {
                turns.append(SpeakerTurn(start: start, end: end, speaker: name, embeddingIndex: labels[i]))
            }
        }
        return turns
    }

    public func matchProfile(_ embedding: [Float], onlyMe: Bool) -> String? {
        var best: (String, Float)?
        for p in profiles where !onlyMe || p.isMe {
            let s = cosine(embedding, p.embedding)
            if s > 0.40, best == nil || s > best!.1 {
                best = (p.isMe ? "Me" : p.name, s)
            }
        }
        return best?.0
    }

}

public enum DiarizerError: Error, LocalizedError {
    case load(String)
    case tooShort
    case infer(String)
    public var errorDescription: String? {
        switch self {
        case .load(let s): return "Speaker model: \(s)"
        case .tooShort: return "Audio too short for a speaker embedding"
        case .infer(let s): return "Speaker embedding failed: \(s)"
        }
    }
}

func l2(_ x: [Float]) -> [Float] {
    var s: Float = 0
    for v in x { s += v * v }
    let n = sqrt(max(s, 1e-12))
    return x.map { $0 / n }
}

func cosine(_ a: [Float], _ b: [Float]) -> Float {
    let n = min(a.count, b.count)
    var s: Float = 0
    for i in 0..<n { s += a[i] * b[i] }
    return s
}

public enum VoiceStore {
    public static func load() -> [VoiceProfile] {
        guard let data = try? Data(contentsOf: AppPaths.voicesURL) else { return [] }
        return (try? JSONDecoder().decode([VoiceProfile].self, from: data)) ?? []
    }

    public static func save(_ profiles: [VoiceProfile]) throws {
        try AppPaths.ensureDirectories()
        let data = try JSONEncoder().encode(profiles)
        try data.write(to: AppPaths.voicesURL, options: .atomic)
    }
}
