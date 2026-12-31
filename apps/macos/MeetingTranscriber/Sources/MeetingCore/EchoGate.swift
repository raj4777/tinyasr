import Foundation

/// When the user is on speakers, the mic hears remote participants. Drop mic lines that repeat
/// what the system track says at the same moment.
public enum EchoGate {
    static let hop = 160

    public static func suppressBleed(lines: [TranscriptLine], mic: [Float], system: [Float]) -> [TranscriptLine] {
        guard !system.isEmpty else { return lines }
        let remote = lines.filter { $0.source == "system" }
        return lines.filter { line in
            guard line.source == "mic" else { return true }
            return !isBleed(line, mic: mic, system: system, remote: remote)
        }
    }

    public static func isBleed(_ line: TranscriptLine, mic: [Float], system: [Float], remote: [TranscriptLine]) -> Bool {
        let shape = envelopeCorrelation(line, mic: mic, system: system)
        // Room echo smears the waveform but keeps its loudness contour and most of its words.
        let shared = wordOverlap(line, remote: remote)
        // Too short to compare loudness: only an exact repeat counts.
        if line.end - line.start < 0.6 { return shared >= 1 }
        return shape > 0.8 || (shape > 0.3 && shared >= 0.6)
    }

    /// Share of the line's words that the remote side also said around the same time.
    public static func wordOverlap(_ line: TranscriptLine, remote: [TranscriptLine]) -> Float {
        let mine = words(line.text)
        guard mine.count >= 2 else { return 0 }
        let theirs = Set(remote.filter { $0.end > line.start - 1.5 && $0.start < line.end + 1.5 }.flatMap { words($0.text) })
        return Float(mine.filter(theirs.contains).count) / Float(mine.count)
    }

    /// Best correlation of 10 ms loudness envelopes, letting the mic trail the system by up to 0.5 s.
    public static func envelopeCorrelation(_ line: TranscriptLine, mic: [Float], system: [Float]) -> Float {
        let start = max(0, Int(line.start * 16000))
        let end = min(mic.count, Int(line.end * 16000))
        guard end - start > 16_000 / 2 else { return 0 }
        let a = envelope(mic, from: start, count: (end - start) / hop)
        guard AudioMath.rms(a) > 0.002 else { return 0 }
        var best: Float = 0
        for lag in stride(from: -20, through: 50, by: 1) {
            let b = envelope(system, from: start - lag * hop, count: a.count)
            if AudioMath.rms(b) > 0.002 { best = max(best, pearson(a, b)) }
        }
        return best
    }

    private static func envelope(_ x: [Float], from: Int, count: Int) -> [Float] {
        (0..<count).map { i in
            let s = from + i * hop
            guard s >= 0, s + hop <= x.count else { return 0 }
            return AudioMath.rms(x[s..<(s + hop)])
        }
    }

    private static func pearson(_ a: [Float], _ b: [Float]) -> Float {
        let n = Float(a.count)
        let ma = a.reduce(0, +) / n
        let mb = b.reduce(0, +) / n
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for i in a.indices {
            let x = a[i] - ma, y = b[i] - mb
            ab += x * y; aa += x * x; bb += y * y
        }
        return ab / (sqrt(aa * bb) + 1e-9)
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
