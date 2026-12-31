import AVFoundation
import AppKit
import CoreAudio
import Foundation
import MeetingCore

struct AudioInputDevice: Identifiable, Hashable {
    var id: AudioDeviceID
    var uid: String
    var name: String
}

final class MicCapture {
    private var engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var observer: NSObjectProtocol?
    var onSamples: (([Float]) -> Void)?
    /// `nil` means follow the system default input without changing that default.
    var preferredDeviceUID: String?
    private var running = false

    static func inputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannelCount(id) > 0 else { return nil }
            return AudioInputDevice(id: id, uid: deviceUID(id) ?? "\(id)", name: deviceName(id) ?? "Input \(id)")
        }
    }

    func start() throws {
        running = true
        try startEngine()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.restartAfterDeviceChange()
        }
    }

    func stop() {
        running = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func restartAfterDeviceChange() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        try? startEngine()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.restartAfterDeviceChange()
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        // Shared, non-exclusive capture. Never enable voice-processing I/O: it can duck
        // Teams/Zoom and change the call audio. Never change the system default device.
        if #available(macOS 14.0, *) {
            try? input.setVoiceProcessingEnabled(false)
        }
        if let uid = preferredDeviceUID, let device = Self.inputDevices().first(where: { $0.uid == uid }) {
            var deviceID = device.id
            if let unit = input.audioUnit {
                AudioUnitSetProperty(
                    unit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }
        }
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0,
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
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

    private func handle(_ buffer: AVAudioPCMBuffer, outFormat: AVAudioFormat) {
        guard let converter else { return }
        let ratio = outFormat.sampleRate / max(buffer.format.sampleRate, 1)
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
        onSamples?(Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))))
    }

    private static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        var name: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.stride)
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        return status == noErr ? (name as String) : nil
    }

    private static func deviceUID(_ id: AudioDeviceID) -> String? {
        var uid: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.stride)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = withUnsafeMutablePointer(to: &uid) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        return status == noErr ? (uid as String) : nil
    }
}

struct AudioProcessInfo: Identifiable, Hashable {
    var id: AudioObjectID
    var pid: pid_t
    var bundleID: String
    var name: String
}

/// System audio via Core Audio process taps (macOS 14.2+). Needs System Audio Recording Only,
/// not Screen Recording.
final class SystemAudioCapture {
    var onSamples: (([Float]) -> Void)?
    var includeBundleIDs: [String] = []

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "system-audio-tap")
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var running = false
    private var tapFormat = AudioStreamBasicDescription()

    func start() throws {
        running = true
        try startTap()
        listenForDeviceChanges()
    }

    func stop() {
        running = false
        stopTap()
        removeDeviceListeners()
    }

    static func audioProcesses() -> [AudioProcessInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &pidSize, &pid) == noErr else { return nil }
            var bundle: CFString = "" as CFString
            var bSize = UInt32(MemoryLayout<CFString>.stride)
            var bAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            _ = withUnsafeMutablePointer(to: &bundle) { ptr in
                AudioObjectGetPropertyData(id, &bAddr, 0, nil, &bSize, ptr)
            }
            let bundleID = bundle as String
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? (bundleID.isEmpty ? "pid \(pid)" : bundleID)
            return AudioProcessInfo(id: id, pid: pid, bundleID: bundleID, name: name)
        }
        .filter { $0.pid != ProcessInfo.processInfo.processIdentifier }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func startTap() throws {
        stopTap()
        let selfObject = processObject(for: ProcessInfo.processInfo.processIdentifier)
        let description: CATapDescription
        if includeBundleIDs.isEmpty {
            let exclude = selfObject.map { [$0] } ?? []
            description = CATapDescription(monoGlobalTapButExcludeProcesses: exclude)
        } else {
            let wanted = Set(includeBundleIDs)
            let ids = Self.audioProcesses().filter { wanted.contains($0.bundleID) }.map(\.id)
            description = CATapDescription(monoMixdownOfProcesses: ids)
        }
        description.name = "MeetingTranscriber System Audio"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTap)
        guard tapStatus == noErr, newTap != kAudioObjectUnknown else {
            throw CaptureError.tap("Could not create a system-audio tap (\(tapStatus)).")
        }
        tapID = newTap

        var formatAddr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        _ = AudioObjectGetPropertyData(tapID, &formatAddr, 0, nil, &formatSize, &tapFormat)

        let outputUID = try defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MeetingTranscriber Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var newAgg = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAgg)
        guard aggStatus == noErr else {
            throw CaptureError.tap("Could not create the tap aggregate device (\(aggStatus)).")
        }
        aggregateID = newAgg

        var newProc: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&newProc, aggregateID, ioQueue) { [weak self] _, inputData, _, _, _ in
            self?.handle(inputData)
        }
        guard procStatus == noErr, let newProc else {
            throw CaptureError.tap("Could not start system-audio capture (\(procStatus)).")
        }
        procID = newProc
        let startStatus = AudioDeviceStart(aggregateID, procID)
        guard startStatus == noErr else {
            throw CaptureError.tap("Could not start the aggregate device (\(startStatus)).")
        }
    }

    private func stopTap() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private func listenForDeviceChanges() {
        removeDeviceListeners()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.running else { return }
            // Rebuild the clock/aggregate for the new speakers, headphones, AirPods, or USB device.
            // The process tap itself follows app output, not a single hardware device.
            try? self.startTap()
        }
        deviceListener = block
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, ioQueue, block)
        }
    }

    private func removeDeviceListeners() {
        guard let deviceListener else { return }
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, ioQueue, deviceListener)
        }
        self.deviceListener = nil
    }

    private func handle(_ inputData: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let first = buffers.first, let data = first.mData else { return }
        let channels = max(1, Int(tapFormat.mChannelsPerFrame == 0 ? 1 : tapFormat.mChannelsPerFrame))
        let rate = Int(tapFormat.mSampleRate == 0 ? 48_000 : tapFormat.mSampleRate)
        var mono: [Float] = []
        if tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0 || tapFormat.mFormatFlags == 0 {
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let ptr = data.bindMemory(to: Float.self, capacity: count)
            let frames = max(0, count / channels)
            mono.reserveCapacity(frames)
            for i in 0..<frames {
                var s: Float = 0
                for c in 0..<channels { s += ptr[i * channels + c] }
                mono.append(s / Float(channels))
            }
        }
        if rate != 16_000 {
            mono = WAV.resample(mono, from: rate, to: 16_000)
        }
        if !mono.isEmpty { onSamples?(mono) }
    }

    private func processObject(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = pid
        var object = AudioObjectID()
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private func defaultOutputUID() throws -> String {
        var device = AudioObjectID()
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            throw CaptureError.tap("No default output device")
        }
        var uid: CFString = "" as CFString
        var uidSize = UInt32(MemoryLayout<CFString>.stride)
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &uid) { ptr in
            AudioObjectGetPropertyData(device, &uidAddr, 0, nil, &uidSize, ptr)
        }
        guard status == noErr else { throw CaptureError.tap("Could not read the output device UID") }
        return uid as String
    }
}

enum CaptureError: Error, LocalizedError {
    case format
    case tap(String)
    case systemAudioDenied

    var errorDescription: String? {
        switch self {
        case .format: return "Could not create a 16 kHz audio format"
        case .tap(let s): return s
        case .systemAudioDenied:
            return "System audio recording is not allowed. Open System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only, enable Meeting Transcriber, then try again."
        }
    }
}

enum Permissions {
    static func microphone() async -> Bool {
        await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { cont.resume(returning: $0) }
        }
    }

    static let systemAudioHelp = "If macOS asks, allow System Audio Recording. If it was denied, open System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only and enable Meeting Transcriber."
}
