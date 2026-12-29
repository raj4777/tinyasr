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

    public func diarize(
        audio: [Float],
        expectedSpeakers: Int?,
        labelPrefix: String,
        matchMe: Bool
    ) throws -> [SpeakerTurn] {
        let ranges = AudioMath.speechRanges(audio)
        var windows: [(Int, Int, [Float])] = []
        let win = 16_000 * 3 / 2
        let hop = 16_000 * 3 / 4
        for (s, e) in ranges {
            if e - s <= win + 1600 {
                if let emb = try? embed(audio: Array(audio[s..<e])) {
                    windows.append((s, e, emb))
                }
            } else {
                var t = s
                while t < e {
                    let u = min(e, t + win)
                    if u - t >= 16_000 / 2, let emb = try? embed(audio: Array(audio[t..<u])) {
                        windows.append((t, u, emb))
                    }
                    if u == e { break }
                    t += hop
                }
            }
        }
        guard !windows.isEmpty else { return [] }
        let labels = cluster(windows.map(\.2), expected: expectedSpeakers)
        var turns: [SpeakerTurn] = []
        for (i, w) in windows.enumerated() {
            var name = "\(labelPrefix) \(labels[i] + 1)"
            if matchMe, let me = matchProfile(w.2, onlyMe: true) {
                name = me
            } else if let enrolled = matchProfile(w.2, onlyMe: false) {
                name = enrolled
            }
            if var last = turns.last, last.speaker == name, Float(w.0) / 16000 - last.end < 0.4 {
                last.end = Float(w.1) / 16000
                turns[turns.count - 1] = last
            } else {
                turns.append(SpeakerTurn(start: Float(w.0) / 16000, end: Float(w.1) / 16000, speaker: name, embeddingIndex: labels[i]))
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

    private func cluster(_ embeddings: [[Float]], expected: Int?) -> [Int] {
        let n = embeddings.count
        if n == 1 { return [0] }
        var clusters = Array(0..<n)
        func members(_ c: Int) -> [Int] { clusters.indices.filter { clusters[$0] == c } }
        func centroid(_ ids: [Int]) -> [Float] {
            var c = [Float](repeating: 0, count: embeddings[0].count)
            for i in ids {
                for k in 0..<c.count { c[k] += embeddings[i][k] }
            }
            return l2(c)
        }
        func dist(_ a: Int, _ b: Int) -> Float {
            1 - cosine(centroid(members(a)), centroid(members(b)))
        }

        let target = expected.map { max(1, $0) }
        let threshold: Float = 0.45
        while true {
            let uniq = Array(Set(clusters)).sorted()
            if let target, uniq.count <= target { break }
            if uniq.count <= 1 { break }
            var best = (Float.greatestFiniteMagnitude, 0, 0)
            for i in 0..<uniq.count {
                for j in (i + 1)..<uniq.count {
                    let d = dist(uniq[i], uniq[j])
                    if d < best.0 { best = (d, uniq[i], uniq[j]) }
                }
            }
            if target == nil && best.0 > threshold { break }
            if target != nil && uniq.count <= target! { break }
            for i in 0..<n where clusters[i] == best.2 { clusters[i] = best.1 }
        }
        let uniq = Array(Set(clusters)).sorted()
        var remap: [Int: Int] = [:]
        for (i, c) in uniq.enumerated() { remap[c] = i }
        return clusters.map { remap[$0]! }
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
