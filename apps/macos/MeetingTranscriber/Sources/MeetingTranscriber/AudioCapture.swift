import AVFoundation
import CoreMedia
import Foundation
import MeetingCore
import ScreenCaptureKit

final class MicCapture {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    var onSamples: (([Float]) -> Void)?

    func start() throws {
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw CaptureError.format
        }
        converter = AVAudioConverter(from: inFormat, to: outFormat)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            self?.handle(buffer, outFormat: outFormat)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func handle(_ buffer: AVAudioPCMBuffer, outFormat: AVAudioFormat) {
        guard let converter else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let outFrames = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outFrames) else { return }
        var error: NSError?
        var consumed = false
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let ch = out.floatChannelData else { return }
        let n = Int(out.frameLength)
        onSamples?(Array(UnsafeBufferPointer(start: ch[0], count: n)))
    }
}

final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "system-audio")
    var onSamples: (([Float]) -> Void)?

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        config.showsCursor = false
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard let pcm = Self.floats(from: sampleBuffer), !pcm.isEmpty else { return }
        onSamples?(pcm)
    }

    private static func floats(from sampleBuffer: CMSampleBuffer) -> [Float]? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return nil }
        var block: CMBlockBuffer?
        var abl = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &block
        )
        guard status == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(&abl)
        guard let first = buffers.first, let data = first.mData else { return nil }
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let rate = Int(asbd.mSampleRate)
        var mono: [Float] = []
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let ptr = data.bindMemory(to: Float.self, capacity: count)
            let frames = count / channels
            mono.reserveCapacity(frames)
            for i in 0..<frames {
                var s: Float = 0
                for c in 0..<channels { s += ptr[i * channels + c] }
                mono.append(s / Float(channels))
            }
        } else if asbd.mBitsPerChannel == 16 {
            let count = Int(first.mDataByteSize) / MemoryLayout<Int16>.size
            let ptr = data.bindMemory(to: Int16.self, capacity: count)
            let frames = count / channels
            mono.reserveCapacity(frames)
            for i in 0..<frames {
                var s: Float = 0
                for c in 0..<channels { s += Float(ptr[i * channels + c]) / 32768 }
                mono.append(s / Float(channels))
            }
        }
        if rate != 16_000 {
            mono = WAVResample.resample(mono, from: rate, to: 16_000)
        }
        return mono
    }
}

enum WAVResample {
    static func resample(_ input: [Float], from: Int, to: Int) -> [Float] {
        MeetingCoreResample.resample(input, from: from, to: to)
    }
}

enum MeetingCoreResample {
    static func resample(_ input: [Float], from: Int, to: Int) -> [Float] {
        if from == to || input.isEmpty { return input }
        let ratio = Double(from) / Double(to)
        let n = Int((Double(input.count) / ratio).rounded(.down))
        var out = [Float](repeating: 0, count: max(0, n))
        for i in 0..<n {
            let src = Double(i) * ratio
            let i0 = min(input.count - 1, Int(src))
            let i1 = min(input.count - 1, i0 + 1)
            let t = Float(src - Double(i0))
            out[i] = input[i0] * (1 - t) + input[i1] * t
        }
        return out
    }
}

enum CaptureError: Error, LocalizedError {
    case format
    case noDisplay
    var errorDescription: String? {
        switch self {
        case .format: return "Could not create a 16 kHz audio format"
        case .noDisplay: return "No display available for system-audio capture"
        }
    }
}

enum Permissions {
    static func microphone() async -> Bool {
        await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { cont.resume(returning: $0) }
        }
    }

    static func screen() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return CGRequestScreenCaptureAccess()
    }
}
