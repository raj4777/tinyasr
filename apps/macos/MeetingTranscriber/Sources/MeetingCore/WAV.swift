import Accelerate
import Foundation

public enum WAV {
    public static let sampleRate = 16_000

    public static func write(samples: [Float], to url: URL, sampleRate: Int = sampleRate) throws {
        var data = Data()
        let n = samples.count
        let dataSize = n * 2
        func append(_ s: String) { data.append(contentsOf: s.utf8) }
        func append32(_ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func append16(_ v: UInt16) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }
        append("RIFF")
        append32(UInt32(36 + dataSize))
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(1)
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * 2))
        append16(2)
        append16(16)
        append("data")
        append32(UInt32(dataSize))
        data.reserveCapacity(data.count + dataSize)
        for s in samples {
            let clipped = max(-1, min(1, s))
            var v = Int16((clipped * 32767).rounded()).littleEndian
            data.append(Data(bytes: &v, count: 2))
        }
        try data.write(to: url)
    }

    public static func readMono16k(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard data.count > 44 else { throw WAVError.invalid }
        return try data.withUnsafeBytes { raw -> [Float] in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
                  String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else {
                throw WAVError.invalid
            }
            var offset = 12
            var channels = 1
            var sampleRate = 16_000
            var bits = 16
            var format = 1
            var pcm: [Float] = []
            while offset + 8 <= data.count {
                let id = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? ""
                let size = Int(u32(bytes, offset + 4))
                offset += 8
                if id == "fmt " {
                    format = Int(u16(bytes, offset))
                    channels = Int(u16(bytes, offset + 2))
                    sampleRate = Int(u32(bytes, offset + 4))
                    bits = Int(u16(bytes, offset + 14))
                } else if id == "data" {
                    let end = min(data.count, offset + size)
                    pcm = decode(bytes: bytes, start: offset, end: end, format: format, bits: bits, channels: channels)
                    break
                }
                offset += size + (size & 1)
            }
            if pcm.isEmpty { throw WAVError.invalid }
            if sampleRate != sampleRate16k {
                pcm = resample(pcm, from: sampleRate, to: sampleRate16k)
            }
            return pcm
        }
    }

    private static let sampleRate16k = 16_000

    private static func decode(bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int, format: Int, bits: Int, channels: Int) -> [Float] {
        let ch = max(1, channels)
        var out: [Float] = []
        if format == 3 && bits == 32 {
            let frames = (end - start) / (4 * ch)
            out.reserveCapacity(frames)
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<ch {
                    let o = start + (i * ch + c) * 4
                    var bits32: UInt32 = 0
                    bits32 |= UInt32(bytes[o])
                    bits32 |= UInt32(bytes[o + 1]) << 8
                    bits32 |= UInt32(bytes[o + 2]) << 16
                    bits32 |= UInt32(bytes[o + 3]) << 24
                    sum += Float(bitPattern: bits32)
                }
                out.append(sum / Float(ch))
            }
        } else if bits == 16 {
            let frames = (end - start) / (2 * ch)
            out.reserveCapacity(frames)
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<ch {
                    let o = start + (i * ch + c) * 2
                    let v = Int16(bitPattern: UInt16(bytes[o]) | (UInt16(bytes[o + 1]) << 8))
                    sum += Float(v) / 32768
                }
                out.append(sum / Float(ch))
            }
        }
        return out
    }

    public static func resample(_ input: [Float], from: Int, to: Int) -> [Float] {
        if from == to || input.isEmpty { return input }
        let ratio = Double(from) / Double(to)
        let input = from > to ? lowPass(input, cutoff: 0.45 * Double(to) / Double(from)) : input
        let n = Int((Double(input.count) / ratio).rounded(.down))
        var out = [Float](repeating: 0, count: max(0, n))
        for i in 0..<n {
            let src = Double(i) * ratio
            let i0 = Int(src)
            let i1 = min(input.count - 1, i0 + 1)
            let t = Float(src - Double(i0))
            out[i] = input[i0] * (1 - t) + input[i1] * t
        }
        return out
    }

    /// Windowed-sinc low-pass before downsampling; `cutoff` is a fraction of the sample rate.
    private static func lowPass(_ x: [Float], cutoff: Double) -> [Float] {
        let half = Int((4 / cutoff).rounded(.up))
        var taps = (-half...half).map { i -> Double in
            let sinc = i == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * Double(i)) / (.pi * Double(i))
            return sinc * (0.54 + 0.46 * cos(.pi * Double(i) / Double(half)))
        }
        let sum = taps.reduce(0, +)
        taps = taps.map { $0 / sum }
        let padded = [Float](repeating: 0, count: half) + x + [Float](repeating: 0, count: half)
        var out = [Float](repeating: 0, count: x.count)
        vDSP_conv(padded, 1, taps.map(Float.init), 1, &out, 1, vDSP_Length(x.count), vDSP_Length(taps.count))
        return out
    }

    private static func u16(_ b: UnsafeBufferPointer<UInt8>, _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func u32(_ b: UnsafeBufferPointer<UInt8>, _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
}

public enum WAVError: Error {
    case invalid
}
