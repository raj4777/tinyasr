import Foundation

/// Kaldi-style 80-bin log-mel features for WeSpeaker ResNet34.
enum Fbank {
    static let sampleRate = 16_000
    static let frameLen = 400
    static let frameShift = 160
    static let nMels = 80
    static let nFFT = 512
    static let nBins = nFFT / 2 + 1

    static func compute(_ audio: [Float]) -> [[Float]] {
        guard audio.count >= frameLen else { return [] }
        let frames = 1 + (audio.count - frameLen) / frameShift
        var feats: [[Float]] = []
        feats.reserveCapacity(frames)
        let window = hamming(frameLen)
        let filters = melFilters()
        var emphasized = [Float](repeating: 0, count: audio.count)
        emphasized[0] = audio[0]
        for i in 1..<audio.count {
            emphasized[i] = audio[i] - 0.97 * audio[i - 1]
        }
        for f in 0..<frames {
            let start = f * frameShift
            var frame = [Float](repeating: 0, count: nFFT)
            var mean: Float = 0
            for i in 0..<frameLen { mean += emphasized[start + i] }
            mean /= Float(frameLen)
            for i in 0..<frameLen {
                frame[i] = (emphasized[start + i] - mean) * window[i]
            }
            let power = powerSpectrum(frame)
            var mel = [Float](repeating: 0, count: nMels)
            for m in 0..<nMels {
                var s: Float = 0
                for k in 0..<nBins { s += power[k] * filters[m][k] }
                mel[m] = log(max(s, 1e-10))
            }
            feats.append(mel)
        }
        // cepstral mean normalization
        var mu = [Float](repeating: 0, count: nMels)
        for row in feats {
            for m in 0..<nMels { mu[m] += row[m] }
        }
        let inv = 1 / Float(max(1, feats.count))
        for m in 0..<nMels { mu[m] *= inv }
        for i in 0..<feats.count {
            for m in 0..<nMels { feats[i][m] -= mu[m] }
        }
        return feats
    }

    static func flatten(_ feats: [[Float]]) -> [Float] {
        var out = [Float]()
        out.reserveCapacity(feats.count * nMels)
        for row in feats { out.append(contentsOf: row) }
        return out
    }

    private static func hamming(_ n: Int) -> [Float] {
        (0..<n).map { i in 0.54 - 0.46 * cos(2 * Float.pi * Float(i) / Float(n - 1)) }
    }

    private static func hzToMel(_ hz: Float) -> Float { 2595 * log10(1 + hz / 700) }
    private static func melToHz(_ mel: Float) -> Float { 700 * (pow(10, mel / 2595) - 1) }

    private static func melFilters() -> [[Float]] {
        let low = hzToMel(20)
        let high = hzToMel(Float(sampleRate) / 2)
        var points = [Float](repeating: 0, count: nMels + 2)
        for i in 0..<(nMels + 2) {
            let mel = low + (high - low) * Float(i) / Float(nMels + 1)
            points[i] = melToHz(mel) * Float(nFFT) / Float(sampleRate)
        }
        var filters = Array(repeating: [Float](repeating: 0, count: nBins), count: nMels)
        for m in 1...nMels {
            let left = points[m - 1], center = points[m], right = points[m + 1]
            for k in 0..<nBins {
                let x = Float(k)
                if x > left && x < center {
                    filters[m - 1][k] = (x - left) / max(center - left, 1e-6)
                } else if x >= center && x < right {
                    filters[m - 1][k] = (right - x) / max(right - center, 1e-6)
                }
            }
        }
        return filters
    }

    private static func powerSpectrum(_ frame: [Float]) -> [Float] {
        var real = frame
        var imag = [Float](repeating: 0, count: nFFT)
        fft(&real, &imag)
        var power = [Float](repeating: 0, count: nBins)
        for k in 0..<nBins {
            power[k] = real[k] * real[k] + imag[k] * imag[k]
        }
        return power
    }

    private static func fft(_ real: inout [Float], _ imag: inout [Float]) {
        let n = real.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 {
                j ^= bit
                bit >>= 1
            }
            j ^= bit
            if i < j {
                real.swapAt(i, j)
                imag.swapAt(i, j)
            }
        }
        var len = 2
        while len <= n {
            let ang = -2 * Float.pi / Float(len)
            let wlenR = cos(ang)
            let wlenI = sin(ang)
            var i = 0
            while i < n {
                var wr: Float = 1
                var wi: Float = 0
                for k in 0..<(len / 2) {
                    let ur = real[i + k]
                    let ui = imag[i + k]
                    let vr = real[i + k + len / 2] * wr - imag[i + k + len / 2] * wi
                    let vi = real[i + k + len / 2] * wi + imag[i + k + len / 2] * wr
                    real[i + k] = ur + vr
                    imag[i + k] = ui + vi
                    real[i + k + len / 2] = ur - vr
                    imag[i + k + len / 2] = ui - vi
                    let nwr = wr * wlenR - wi * wlenI
                    wi = wr * wlenI + wi * wlenR
                    wr = nwr
                }
                i += len
            }
            len <<= 1
        }
    }
}
