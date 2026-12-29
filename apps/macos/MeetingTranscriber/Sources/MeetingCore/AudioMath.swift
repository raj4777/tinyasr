import Foundation

public enum AudioMath {
    public static func rms(_ x: ArraySlice<Float>) -> Float {
        guard !x.isEmpty else { return 0 }
        var s: Float = 0
        for v in x { s += v * v }
        return sqrt(s / Float(x.count))
    }

    public static func rms(_ x: [Float]) -> Float {
        rms(x[...])
    }

    /// Energy VAD: speech ranges in samples, padded and merged.
    public static func speechRanges(_ audio: [Float], sampleRate: Int = 16_000) -> [(Int, Int)] {
        let hop = sampleRate * 30 / 1000
        guard hop > 0, audio.count >= hop else { return audio.isEmpty ? [] : [(0, audio.count)] }
        let frames = audio.count / hop
        var db = [Float](repeating: -120, count: frames)
        for f in 0..<frames {
            let start = f * hop
            db[f] = 20 * log10(rms(audio[start..<(start + hop)]) + 1e-12)
        }
        let sorted = db.sorted()
        let floor = sorted[max(0, frames / 10)]
        let thr = max(floor + 12, -55)
        let pad = 7
        var keep = [Bool](repeating: false, count: frames)
        for f in 0..<frames where db[f] > thr {
            let a = max(0, f - pad)
            let b = min(frames - 1, f + pad)
            for g in a...b { keep[g] = true }
        }
        var ranges: [(Int, Int)] = []
        var i = 0
        while i < frames {
            if !keep[i] { i += 1; continue }
            var j = i
            while j < frames && keep[j] { j += 1 }
            let s = i * hop
            let e = min(audio.count, j * hop)
            if e - s >= sampleRate / 4 {
                ranges.append((s, e))
            }
            i = j
        }
        return ranges
    }

    public static func concatSpeech(_ audio: [Float], ranges: [(Int, Int)]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(ranges.reduce(0) { $0 + ($1.1 - $1.0) })
        for (s, e) in ranges {
            out.append(contentsOf: audio[s..<e])
        }
        return out
    }
}
