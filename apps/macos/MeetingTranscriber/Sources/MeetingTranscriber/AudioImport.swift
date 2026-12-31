import AVFoundation
import Foundation
import MeetingCore

enum AudioImport {
    /// First of these files that exists and holds audio.
    static func loadFirst(_ dir: URL, names: [String]) throws -> [Float] {
        for name in names {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path), let pcm = try? loadMono16k(url), !pcm.isEmpty { return pcm }
        }
        throw CaptureError.missingAudio
    }

    static func loadMono16k(_ url: URL) throws -> [Float] {
        if url.pathExtension.lowercased() == "wav" {
            if let pcm = try? WAV.readMono16k(url) { return pcm }
        }
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw CaptureError.format
        }
        try file.read(into: buffer)
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: outFormat) else {
            throw CaptureError.format
        }
        let ratio = 16_000 / format.sampleRate
        let outFrames = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outFrames) else {
            throw CaptureError.format
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    static func writeM4A(samples: [Float], to url: URL) throws {
        guard !samples.isEmpty else { throw CaptureError.format }
        do {
            try encodeM4A(samples: samples, to: url)
        } catch {
            // Never leave a header-only file behind: playback would pick it and stay silent.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func encodeM4A(samples: [Float], to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            // 64 kbps is not a legal AAC-LC rate for 16 kHz mono; the encoder refuses it.
            AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw CaptureError.format
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        try file.write(from: buffer)
    }
}
