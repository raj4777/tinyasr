import Foundation

/// Crash-safe 16-bit WAV writer. Samples are appended as they arrive and the header
/// is rewritten periodically so a quit or crash still leaves a readable file.
public final class IncrementalWAVWriter {
    public let url: URL
    private var handle: FileHandle?
    private var sampleCount = 0
    private let lock = NSLock()

    public init(url: URL) throws {
        self.url = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        try writeHeader()
    }

    public func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            var v = Int16((max(-1, min(1, s)) * 32767).rounded()).littleEndian
            data.append(Data(bytes: &v, count: 2))
        }
        handle?.seekToEndOfFile()
        handle?.write(data)
        sampleCount += samples.count
        if sampleCount % 16_000 < samples.count {
            try? writeHeader()
            try? handle?.synchronize()
        }
    }

    public func finish() {
        lock.lock(); defer { lock.unlock() }
        try? writeHeader()
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
    }

    public var frames: Int { sampleCount }

    private func writeHeader() throws {
        let dataSize = sampleCount * 2
        var header = Data()
        func append(_ s: String) { header.append(contentsOf: s.utf8) }
        func append32(_ v: UInt32) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 4)) }
        func append16(_ v: UInt16) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 2)) }
        append("RIFF"); append32(UInt32(36 + dataSize)); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(1)
        append32(16_000); append32(32_000); append16(2); append16(16)
        append("data"); append32(UInt32(dataSize))
        let pos = handle?.offsetInFile ?? 0
        handle?.seek(toFileOffset: 0)
        handle?.write(header)
        if pos > 44 { handle?.seek(toFileOffset: pos) }
    }
}

public enum AudioMix {
    public static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        let n = max(a.count, b.count)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            out[i] = max(-1, min(1, x + y))
        }
        return out
    }
}
