import Foundation
import zlib

public enum Gzip {
    public static func decompress(_ data: Data) throws -> Data {
        if data.count >= 2, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b {
            return try inflate(data)
        }
        return data
    }

    public static func decompressFile(at url: URL) throws -> Data {
        try decompress(Data(contentsOf: url))
    }

    private static func inflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        var status = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw GzipError.inflateInit }

        defer { inflateEnd(&stream) }

        var output = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)

        try data.withUnsafeBytes { src in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)
            repeat {
                let written: Int = buffer.withUnsafeMutableBytes { dst in
                    stream.next_out = dst.bindMemory(to: UInt8.self).baseAddress
                    stream.avail_out = uInt(chunk)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    return chunk - Int(stream.avail_out)
                }
                if written > 0 {
                    output.append(buffer, count: written)
                }
                if status == Z_STREAM_END { break }
                if status != Z_OK { throw GzipError.inflateFailed(status) }
            } while stream.avail_out == 0 || stream.avail_in > 0
        }
        return output
    }
}

public enum GzipError: Error {
    case inflateInit
    case inflateFailed(Int32)
}
