import Foundation

/// When the user is on speakers, the mic hears remote participants. Compare each mic
/// segment with the system-audio track and drop mic lines that are mostly bleed.
public enum EchoGate {
    public static func suppressBleed(lines: [TranscriptLine], mic: [Float], system: [Float]) -> [TranscriptLine] {
        guard !system.isEmpty else { return lines }
        return lines.filter { line in
            guard line.source == "mic" else { return true }
            return !isBleed(line, mic: mic, system: system)
        }
    }

    public static func isBleed(_ line: TranscriptLine, mic: [Float], system: [Float]) -> Bool {
        let start = max(0, Int(line.start * 16000))
        let end = min(mic.count, Int(line.end * 16000))
        guard end - start > 1600 else { return false }
        let micSlice = Array(mic[start..<end])
        let sysEnd = min(system.count, end + 3200)
        let sysStart = max(0, start - 3200)
        guard sysEnd > sysStart else { return false }
        let sysSlice = Array(system[sysStart..<sysEnd])
        let micRMS = AudioMath.rms(micSlice)
        let sysRMS = AudioMath.rms(sysSlice)
        guard sysRMS > 0.01, micRMS > 0.005 else { return false }
        let corr = maxCorrelation(micSlice, sysSlice, maxLag: 3200)
        return corr > 0.45 && sysRMS > micRMS * 0.35
    }

    private static func maxCorrelation(_ a: [Float], _ b: [Float], maxLag: Int) -> Float {
        let n = min(a.count, 16_000 * 4)
        guard n > 800 else { return 0 }
        var best: Float = 0
        let step = 160
        var lag = 0
        while lag <= maxLag && lag + n <= b.count {
            var dot: Float = 0
            var na: Float = 0
            var nb: Float = 0
            for i in 0..<n {
                let x = a[i]
                let y = b[lag + i]
                dot += x * y
                na += x * x
                nb += y * y
            }
            let denom = sqrt(na * nb) + 1e-9
            best = max(best, abs(dot / denom))
            lag += step
        }
        return best
    }
}
