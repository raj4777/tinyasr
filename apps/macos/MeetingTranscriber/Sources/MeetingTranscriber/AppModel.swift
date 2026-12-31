import AppKit
import Foundation
import MeetingCore
import SwiftUI

struct EditorSnapshot {
    var lines: [TranscriptLine]
    var speakerNames: [String: String]
    var highlights: [TranscriptHighlight]
    var title: String
}

/// Fast-changing recording values, kept apart so meters do not redraw the whole window.
@MainActor
final class RecordingMeter: ObservableObject {
    @Published var elapsed: TimeInterval = 0
    /// One peak per tick (20 a second), oldest first.
    @Published private(set) var micPeaks: [Float] = []
    @Published private(set) var systemPeaks: [Float] = []
    private var micPeak: Float = 0
    private var systemPeak: Float = 0
    private static let limit = 1200

    func heardMic(_ samples: [Float]) { for s in samples { micPeak = max(micPeak, abs(s)) } }
    func heardSystem(_ samples: [Float]) { for s in samples { systemPeak = max(systemPeak, abs(s)) } }

    func tick() {
        micPeaks.append(micPeak)
        systemPeaks.append(systemPeak)
        if micPeaks.count > Self.limit {
            micPeaks.removeFirst()
            systemPeaks.removeFirst()
        }
        micPeak = 0
        systemPeak = 0
    }

    func reset() {
        elapsed = 0
        micPeaks = []
        systemPeaks = []
        micPeak = 0
        systemPeak = 0
    }
}

/// Runs live recognition on its own queue so the window stays responsive.
final class LiveRecognizer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "live-recognizer", qos: .userInitiated)
    private var tracks: [String: LiveTrackTranscriber] = [:]
    private let onLines: @Sendable ([TranscriptLine]) -> Void

    init(tracks: [String: LiveTrackTranscriber], onLines: @escaping @Sendable ([TranscriptLine]) -> Void) {
        self.tracks = tracks
        self.onLines = onLines
    }

    func push(_ source: String, _ samples: [Float]) {
        queue.async { [self] in
            guard let track = tracks[source] else { return }
            try? track.push(samples)
            onLines(tracks.values.flatMap { $0.lines() }.sorted { $0.start < $1.start })
        }
    }

    /// Drops the sessions once queued audio is done; the full pass replaces their text.
    func stop() {
        queue.async { [self] in tracks = [:] }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var mode: RecordingMode = .online { didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") } }
    @Published var suggestedMode: RecordingMode?
    @Published var micLang = StreamLanguages() { didSet { Self.store(micLang, "micLang") } }
    @Published var systemLang = StreamLanguages() { didSet { Self.store(systemLang, "systemLang") } }
    @Published var expectedSpeakers: Int = 0
    @Published var isRecording = false
    @Published var isStarting = false
    /// Non-nil while a transcription pass runs; shown instead of the editor controls.
    @Published var processing: String?
    @Published var processingProgress = 0.0
    @Published var status = ""
    @Published var modelMessage = "Checking models…"
    @Published var modelProgress = 0.0
    @Published var modelsReady = false
    @Published var liveLines: [TranscriptLine] = []
    @Published var meetings: [MeetingRecord] = []
    @Published var selectedMeeting: MeetingRecord?
    @Published var errorMessage: String?
    /// Problem with the running recording that may resolve by itself.
    @Published var captureWarning: String?
    @Published var profiles: [VoiceProfile] = VoiceStore.load()
    @Published var isDirty = false
    @Published var selectedLineID: UUID?
    @Published var selectedTextRange: (UUID, Int, Int)?
    @Published var findText = ""
    @Published var replaceText = ""
    @Published var findCase = false
    @Published var findWholeWord = true
    @Published var showFind = false
    @Published var showRetranscribe = false
    @Published var corrections: [CorrectionRule] = VocabularyStore.load()
    @Published var pendingCorrection: (String, String)?
    @Published var highlightNote = ""
    @Published var tapBundleIDs: Set<String> = []
    @Published var availableProcesses: [AudioProcessInfo] = []
    @Published var audioFormatM4A = UserDefaults.standard.object(forKey: "audioFormatM4A") as? Bool ?? true
    @Published var autoDeleteDays = UserDefaults.standard.integer(forKey: "autoDeleteDays")
    @Published var autoSaveFolder = UserDefaults.standard.string(forKey: "autoSaveFolder") ?? ""
    @Published var storageFolder = UserDefaults.standard.string(forKey: "storageFolder") ?? ""
    @Published var micEnabled = UserDefaults.standard.object(forKey: "micEnabled") as? Bool ?? true
    @Published var preferredMicUID = UserDefaults.standard.string(forKey: "preferredMicUID") ?? ""
    @Published var inputDevices: [AudioInputDevice] = []

    let playback = PlaybackController()
    let meter = RecordingMeter()

    var transcriber: MeetingTranscriber?
    var undoStack: [EditorSnapshot] = []
    var redoStack: [EditorSnapshot] = []
    /// Set before changing `selectedLineID` when the transcript should scroll there.
    var scrollToSelection = false
    var typing: (id: UUID, original: String, last: Date)?

    private var store: ModelStore
    private let mic = MicCapture()
    private let system = SystemAudioCapture()
    private var micPCM: [Float] = []
    private var systemPCM: [Float] = []
    private var live: LiveRecognizer?
    private var folder: URL?
    private var startedAt = Date()
    private var startUptime: TimeInterval = 0
    private var micWriter: IncrementalWAVWriter?
    private var systemWriter: IncrementalWAVWriter?
    private var micSpeech = 0
    private var systemHeard = false
    private var lastSystemChunk: TimeInterval = 0
    private var lastTapRestart: TimeInterval = 0
    private var watchdog: Timer?
    private var waveTimer: Timer?
    private var micOffStarted: Float?
    private var micOffGaps: [(Float, Float)] = []
    private var modelTask: Task<Void, Error>?
    private var recovered: [String] = []

    init() {
        store = ModelStore(repoModels: Self.findRepoModels())
        if let raw = UserDefaults.standard.string(forKey: "mode"), let saved = RecordingMode(rawValue: raw) { mode = saved }
        micLang = Self.restore("micLang") ?? micLang
        systemLang = Self.restore("systemLang") ?? systemLang
        meetings = MeetingStore.list()
        recoverInterrupted()
        MeetingStore.purgeOldAudio(olderThanDays: autoDeleteDays)
        playback.onTick = { [weak self] t in self?.follow(time: t) }
        Task {
            await refreshModels()
            await transcribeRecovered()
        }
    }

    var busy: Bool { isRecording || isStarting || processing != nil }

    private static func store(_ value: StreamLanguages, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func restore(_ key: String) -> StreamLanguages? {
        guard let data = UserDefaults.standard.data(forKey: key), let value = try? JSONDecoder().decode(StreamLanguages.self, from: data), !value.languages.isEmpty else { return nil }
        return value
    }

    /// Languages the current mode will use.
    var languageUnion: [String] {
        Array(Set(micLang.languages + (mode == .online ? systemLang.languages : []))).sorted()
    }

    // MARK: - Models

    func refreshModels() async {
        modelsReady = false
        do {
            try await ensureModels(languageUnion)
            modelsReady = true
            modelMessage = "Ready"
        } catch is CancellationError {
        } catch {
            modelMessage = "Model setup failed: \(error.localizedDescription)"
        }
    }

    /// Downloads and loads what these languages need. Calls run one after another, because two
    /// at once would fetch the same files.
    func ensureModels(_ languages: [String]) async throws {
        let previous = modelTask
        let store = self.store
        let task = Task { [weak self] in
            _ = await previous?.result
            try AppPaths.ensureDirectories()
            try await store.ensure(languages: languages) { msg, p in
                Task { @MainActor in
                    self?.modelMessage = msg
                    self?.modelProgress = p
                }
            }
            let tx = self?.transcriber ?? MeetingTranscriber(store: store)
            try await Task.detached(priority: .userInitiated) { try tx.prepare(languages: languages) }.value
            self?.transcriber = tx
        }
        modelTask = task
        try await task.value
    }

    // MARK: - Recording

    func start() async {
        guard !busy else { return }
        errorMessage = nil
        captureWarning = nil
        suggestedMode = nil
        guard modelsReady, let transcriber else {
            errorMessage = "Models are not ready yet."
            return
        }
        if mode == .inPerson && !micEnabled {
            errorMessage = "In-person meetings need the microphone. Turn it on, or switch to Online meeting to record system audio only."
            return
        }
        isStarting = true
        defer { isStarting = false }
        if micEnabled {
            guard await Permissions.microphone() else {
                errorMessage = "Microphone access is off. Enable Meeting Transcriber in System Settings → Privacy & Security → Microphone."
                return
            }
        }
        if isDirty { saveMeeting() }
        display(nil)
        do {
            let dir = try MeetingStore.makeFolder()
            folder = dir
            startedAt = Date()
            micPCM = []
            systemPCM = []
            liveLines = []
            micSpeech = 0
            systemHeard = false
            micOffGaps = []
            micOffStarted = micEnabled ? nil : 0
            micWriter = try IncrementalWAVWriter(url: dir.appendingPathComponent("mic.partial.wav"))
            systemWriter = mode == .online ? try IncrementalWAVWriter(url: dir.appendingPathComponent("system.partial.wav")) : nil
            try "1".write(to: dir.appendingPathComponent("recording.inprogress"), atomically: true, encoding: .utf8)

            var tracks = ["mic": try liveTrack(transcriber, micLang, speaker: mode == .online ? "Me" : "Speaker", source: "mic")]
            if mode == .online { tracks["system"] = try liveTrack(transcriber, systemLang, speaker: "Others", source: "system") }
            live = LiveRecognizer(tracks: tracks) { [weak self] lines in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, self.isRecording, self.liveLines != lines else { return }
                    self.liveLines = lines
                } }
            }

            startUptime = ProcessInfo.processInfo.systemUptime
            lastSystemChunk = startUptime
            lastTapRestart = startUptime
            meter.reset()
            isRecording = true
            hookCapture()
            if micEnabled {
                mic.preferredDeviceUID = preferredMicUID.isEmpty ? nil : preferredMicUID
                try mic.start()
            }
            if mode == .online {
                system.includeBundleIDs = Array(tapBundleIDs)
                // Creating the first tap can take seconds; keep the window alive meanwhile.
                let system = self.system
                try await Task.detached(priority: .userInitiated) { try system.start() }.value
                lastSystemChunk = ProcessInfo.processInfo.systemUptime
                guard isRecording else { system.stop(); return }
            }
            startWatchdog()
        } catch {
            isRecording = false
            errorMessage = error.localizedDescription
            stopCapture()
            closeWriters()
            // Nothing was recorded yet, so do not leave an empty folder to "recover" later.
            if let folder, micPCM.isEmpty, systemPCM.isEmpty { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private func liveTrack(_ tx: MeetingTranscriber, _ stream: StreamLanguages, speaker: String, source: String) throws -> LiveTrackTranscriber {
        try LiveTrackTranscriber(engine: tx.engine, language: stream.languages.first ?? "en", candidates: stream.languages, autoDetect: stream.autoDetect, speaker: speaker, source: source)
    }

    private func hookCapture() {
        // DispatchQueue.main keeps chunks in order; separate Tasks would not promise that.
        mic.onSamples = { [weak self] samples, at in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingestMic(samples, at: at) } }
        }
        system.onSamples = { [weak self] samples, at in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingestSystem(samples, at: at) } }
        }
        let report: (String) -> Void = { [weak self] message in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureWarning = message } }
        }
        mic.onError = report
        system.onError = report
    }

    func stop() async {
        guard isRecording else { return }
        let end = ProcessInfo.processInfo.systemUptime
        processing = "Saving audio…"
        processingProgress = 0
        stopCapture()
        // Let chunks already queued on the main thread arrive before closing the files.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        if let start = micOffStarted { micOffGaps.append((start, Float(end - startUptime))) }
        micOffStarted = nil
        // Both tracks end together even if one side stopped delivering.
        pad(.mic, until: end, slack: 0)
        if mode == .online { pad(.system, until: end, slack: 0) }
        let length = Int((end - startUptime) * 16_000)
        micPCM.removeLast(max(0, micPCM.count - length))
        systemPCM.removeLast(max(0, systemPCM.count - length))
        isRecording = false
        closeWriters()
        let micAudio = micPCM
        let systemAudio = mode == .online ? systemPCM : nil
        micPCM = []
        systemPCM = []
        if let folder {
            await finalize(folder: folder, mic: micAudio, system: systemAudio, mode: mode, startedAt: startedAt, gaps: micOffGaps)
        }
        processing = nil
    }

    private func stopCapture() {
        watchdog?.invalidate()
        watchdog = nil
        waveTimer?.invalidate()
        waveTimer = nil
        mic.stop()
        system.stop()
        live?.stop()
        live = nil
        captureWarning = nil
    }

    private func closeWriters() {
        micWriter?.finish()
        systemWriter?.finish()
        micWriter = nil
        systemWriter = nil
    }

    func setMicEnabled(_ on: Bool) {
        if isRecording && mode == .inPerson && !on {
            errorMessage = "An in-person recording only has the microphone. Stop the recording instead."
            return
        }
        guard on != micEnabled else { return }
        if isRecording {
            let now = Float(ProcessInfo.processInfo.systemUptime - startUptime)
            if on {
                Task {
                    guard await Permissions.microphone(), isRecording else {
                        errorMessage = "Microphone access is off. Enable Meeting Transcriber in System Settings → Privacy & Security → Microphone."
                        return
                    }
                    do {
                        mic.preferredDeviceUID = preferredMicUID.isEmpty ? nil : preferredMicUID
                        try mic.start()
                        if let start = micOffStarted { micOffGaps.append((start, now)) }
                        micOffStarted = nil
                        rememberMic(true)
                    } catch {
                        errorMessage = "Could not turn the microphone on: \(error.localizedDescription)"
                    }
                }
                return
            }
            mic.stop()
            micOffStarted = now
        }
        rememberMic(on)
    }

    private func rememberMic(_ on: Bool) {
        micEnabled = on
        UserDefaults.standard.set(on, forKey: "micEnabled")
    }

    func refreshInputs() {
        inputDevices = MicCapture.inputDevices()
    }

    func refreshProcesses() {
        availableProcesses = SystemAudioCapture.audioProcesses()
    }

    private enum Track { case mic, system }

    /// Fills a track with silence up to a moment in time, so a late start, a muted mic or a tap
    /// restart cannot shift one side of the conversation against the other.
    private func pad(_ track: Track, until uptime: TimeInterval, incoming: Int = 0, slack: Double) {
        let have = (track == .mic ? micPCM.count : systemPCM.count) + incoming
        let missing = Int((uptime - startUptime) * 16_000) - have
        guard missing > 0, Double(missing) > slack * 16_000 else { return }
        append([Float](repeating: 0, count: missing), to: track)
    }

    private func append(_ samples: [Float], to track: Track) {
        switch track {
        case .mic:
            micPCM.append(contentsOf: samples)
            micWriter?.append(samples)
        case .system:
            systemPCM.append(contentsOf: samples)
            systemWriter?.append(samples)
        }
    }

    private func ingestMic(_ samples: [Float], at uptime: TimeInterval) {
        guard isRecording, micOffStarted == nil else { return }
        pad(.mic, until: uptime, incoming: samples.count, slack: micPCM.isEmpty ? 0 : 0.4)
        append(samples, to: .mic)
        let rms = AudioMath.rms(samples)
        if rms > 0.01 { micSpeech += samples.count }
        meter.heardMic(samples)
        live?.push("mic", samples)
    }

    private func ingestSystem(_ samples: [Float], at uptime: TimeInterval) {
        guard isRecording else { return }
        lastSystemChunk = uptime
        pad(.system, until: uptime, incoming: samples.count, slack: systemPCM.isEmpty ? 0 : 0.4)
        append(samples, to: .system)
        let rms = AudioMath.rms(samples)
        if rms > 0.0005 { systemHeard = true }
        meter.heardSystem(samples)
        live?.push("system", samples)
    }

    private func startWatchdog() {
        waveTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.meter.tick() }
        }
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCapture() }
        }
    }

    private func checkCapture() {
        guard isRecording else { return }
        let now = ProcessInfo.processInfo.systemUptime
        meter.elapsed = now - startUptime
        guard mode == .online else { return }
        if now - lastSystemChunk > 3 {
            captureWarning = "System audio stopped arriving \(Int(now - lastSystemChunk)) seconds ago. Reconnecting…"
            if now - lastTapRestart > 5 {
                lastTapRestart = now
                system.restart()
            }
        } else if !systemHeard && now - startUptime > 15 {
            // Silence is normal when nobody talks, and is also what a denied permission looks like.
            captureWarning = "No system audio heard so far. If people are talking, check System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only."
            if micSpeech > 16_000 * 5 { suggestedMode = .inPerson }
        } else {
            captureWarning = nil
            if systemHeard { suggestedMode = nil }
        }
    }

    // MARK: - Transcription

    func importFile(_ url: URL) async {
        guard !busy else { return }
        errorMessage = nil
        guard modelsReady else {
            errorMessage = "Models are not ready yet."
            return
        }
        if isDirty { saveMeeting() }
        display(nil)
        processing = "Importing \(url.lastPathComponent)…"
        processingProgress = 0
        defer { processing = nil }
        do {
            let pcm = try await Task.detached(priority: .userInitiated) { try AudioImport.loadMono16k(url) }.value
            guard !pcm.isEmpty else { throw CaptureError.format }
            let dest = try MeetingStore.makeFolder()
            await finalize(folder: dest, mic: pcm, system: nil, mode: .inPerson, startedAt: Date(), title: url.deletingPathExtension().lastPathComponent)
        } catch {
            errorMessage = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Saves audio and a meeting entry first, then transcribes, so a failed pass never costs the recording.
    private func finalize(folder: URL, mic: [Float], system: [Float]?, mode: RecordingMode, startedAt: Date, title: String? = nil, gaps: [(Float, Float)] = []) async {
        let wantM4A = audioFormatM4A
        do {
            let (files, m4aError) = try await Task.detached(priority: .userInitiated) {
                try Self.writeAudio(folder: folder, mic: mic, system: system, m4a: wantM4A)
            }.value
            if let m4aError { errorMessage = "The WAV files are saved, but the AAC copy failed: \(m4aError)" }
            let meeting = MeetingRecord(
                id: folder.lastPathComponent,
                title: title ?? "Meeting \(startedAt.formatted(date: .abbreviated, time: .shortened))",
                createdAt: startedAt,
                mode: mode,
                languages: languageUnion,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                duration: Float(max(mic.count, system?.count ?? 0)) / 16000,
                lines: gaps.map { TranscriptLine(start: $0.0, end: $0.1, text: "[Microphone off]", language: "", languageConfidence: 1, speaker: "Me", source: "mic") },
                folder: folder.path,
                micLanguages: micLang,
                systemLanguages: systemLang,
                audioFiles: files
            )
            try MeetingStore.save(meeting)
            for name in ["recording.inprogress", "mic.partial.wav", "system.partial.wav"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            meetings = MeetingStore.list()
            try await transcribe(meeting, mic: mic, system: system)
            show(folder.lastPathComponent)
        } catch {
            meetings = MeetingStore.list()
            show(folder.lastPathComponent)
            errorMessage = "The recording is in \(folder.path), but it could not be finished: \(error.localizedDescription)"
        }
    }

    nonisolated private static func writeAudio(folder: URL, mic: [Float], system: [Float]?, m4a: Bool) throws -> ([String], String?) {
        var tracks: [(String, [Float])] = [("mic", mic)]
        if let system { tracks.append(("system", system)) }
        tracks.append(("mixed", system.map { AudioMix.mix(mic, $0) } ?? mic))
        for (name, pcm) in tracks { try WAV.write(samples: pcm, to: folder.appendingPathComponent("\(name).wav")) }
        var files = tracks.map { "\($0.0).wav" }
        var problem: String?
        if m4a {
            for (name, pcm) in tracks {
                do {
                    try AudioImport.writeM4A(samples: pcm, to: folder.appendingPathComponent("\(name).m4a"))
                    files.append("\(name).m4a")
                } catch { problem = error.localizedDescription }
            }
        }
        return (files, problem)
    }

    /// Full-context pass off the main thread; stores the result with the meeting.
    private func transcribe(_ meeting: MeetingRecord, mic: [Float], system: [Float]?) async throws {
        let options = TranscribeOptions(
            languages: meeting.languages,
            autoDetect: meeting.micLanguages.autoDetect,
            mode: meeting.mode,
            expectedSpeakers: meeting.expectedSpeakers,
            micLanguages: meeting.micLanguages,
            systemLanguages: meeting.mode == .online ? meeting.systemLanguages : meeting.micLanguages
        )
        processing = "Transcribing…"
        try await ensureModels(options.allLanguages)
        guard let transcriber else { return }
        let rules = corrections
        let lines = try await Task.detached(priority: .userInitiated) {
            let raw = try transcriber.transcribeTracks(mic: mic, system: system, options: options) { msg, p in
                Task { @MainActor in
                    guard self.processing != nil else { return }
                    self.processing = "\(msg)…"
                    self.processingProgress = p
                }
            }
            return VocabularyStore.apply(lines: raw, rules: rules)
        }.value
        var done = meeting
        let gaps = meeting.lines.filter { $0.text == "[Microphone off]" }
        done.lines = (lines + gaps).sorted { $0.start < $1.start }
        done.highlights = []
        try MeetingStore.save(done)
        meetings = MeetingStore.list()
    }

    func retranscribeSelected(mic micChoice: StreamLanguages, system systemChoice: StreamLanguages, speakers: Int) async {
        guard !busy, var meeting = selectedMeeting else { return }
        processing = "Loading audio…"
        processingProgress = 0
        defer { processing = nil }
        errorMessage = nil
        do {
            if isDirty { try MeetingStore.save(meeting) }
            let before = currentSnapshot(meeting)
            meeting.micLanguages = micChoice
            meeting.systemLanguages = systemChoice
            meeting.expectedSpeakers = speakers > 0 ? speakers : nil
            meeting.languages = Array(Set(micChoice.languages + (meeting.mode == .online ? systemChoice.languages : []))).sorted()
            let (mic, system) = try await Self.loadTracks(meeting)
            try await transcribe(meeting, mic: mic, system: system)
            show(meeting.id)
            undoStack = [before]
        } catch {
            errorMessage = "Could not re-transcribe: \(error.localizedDescription)"
        }
    }

    nonisolated private static func loadTracks(_ meeting: MeetingRecord) async throws -> ([Float], [Float]?) {
        try await Task.detached(priority: .userInitiated) {
            let dir = URL(fileURLWithPath: meeting.folder)
            let mic = try AudioImport.loadFirst(dir, names: ["mic.wav", "mic.m4a", "imported.wav"])
            let system = meeting.mode == .online ? try? AudioImport.loadFirst(dir, names: ["system.wav", "system.m4a"]) : nil
            return (mic, system)
        }.value
    }

    private func recoverInterrupted() {
        for dir in MeetingStore.interruptedFolders() {
            let mic = try? WAV.readMono16k(dir.appendingPathComponent("mic.partial.wav"))
            let system = try? WAV.readMono16k(dir.appendingPathComponent("system.partial.wav"))
            guard mic != nil || system != nil else { continue }
            do {
                let (files, _) = try Self.writeAudio(folder: dir, mic: mic ?? [], system: system, m4a: audioFormatM4A)
                let started = MeetingStore.date(fromFolder: dir) ?? Date()
                try MeetingStore.save(MeetingRecord(
                    id: dir.lastPathComponent,
                    title: "Recovered \(started.formatted(date: .abbreviated, time: .shortened))",
                    createdAt: started,
                    mode: system == nil ? .inPerson : .online,
                    languages: languageUnion,
                    expectedSpeakers: nil,
                    duration: Float(max(mic?.count ?? 0, system?.count ?? 0)) / 16000,
                    lines: [],
                    folder: dir.path,
                    micLanguages: micLang,
                    systemLanguages: systemLang,
                    audioFiles: files
                ))
                // Only now is the audio safe under its final name.
                for name in ["recording.inprogress", "mic.partial.wav", "system.partial.wav"] {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
                }
                recovered.append(dir.lastPathComponent)
            } catch {
                errorMessage = "Could not recover \(dir.lastPathComponent): \(error.localizedDescription)"
            }
        }
        meetings = MeetingStore.list()
    }

    private func transcribeRecovered() async {
        for id in recovered {
            guard !busy, modelsReady, let meeting = meetings.first(where: { $0.id == id }) else { continue }
            processing = "Transcribing a recording that was interrupted…"
            processingProgress = 0
            do {
                let (mic, system) = try await Self.loadTracks(meeting)
                try await transcribe(meeting, mic: mic, system: system)
                show(id)
            } catch { errorMessage = "Recovered \(id), but could not transcribe it: \(error.localizedDescription)" }
            processing = nil
        }
        recovered = []
    }

    // MARK: - Selection and saving

    func selectMeeting(_ meeting: MeetingRecord?) {
        guard !busy, meeting?.id != selectedMeeting?.id else { return }
        if isDirty { saveMeeting() }
        display(meeting)
    }

    private func show(_ id: String) {
        display(meetings.first { $0.id == id })
    }

    func display(_ meeting: MeetingRecord?) {
        selectedMeeting = meeting
        selectedLineID = nil
        selectedTextRange = nil
        pendingCorrection = nil
        typing = nil
        isDirty = false
        undoStack.removeAll()
        redoStack.removeAll()
        playback.stop()
        guard let meeting else { return }
        let dir = URL(fileURLWithPath: meeting.folder)
        playback.load(["mixed.m4a", "mixed.wav", "mic.m4a", "mic.wav"].map { dir.appendingPathComponent($0) })
    }

    func markDirty() { isDirty = true }

    func saveMeeting() {
        guard let meeting = selectedMeeting else { return }
        do {
            try MeetingStore.save(meeting)
            if let i = meetings.firstIndex(where: { $0.id == meeting.id }) { meetings[i] = meeting }
            isDirty = false
            status = "Saved"
            if !autoSaveFolder.isEmpty {
                let name = meeting.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                let dest = URL(fileURLWithPath: autoSaveFolder).appendingPathComponent("\(name).md")
                try TranscriptExport.markdown(meeting).write(to: dest, atomically: true, encoding: .utf8)
            }
        } catch {
            errorMessage = "Could not save: \(error.localizedDescription)"
        }
    }

    func moveToTrash(_ meeting: MeetingRecord) {
        guard !busy else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: meeting.folder), resultingItemURL: nil)
            if selectedMeeting?.id == meeting.id { display(nil) }
            meetings = MeetingStore.list()
        } catch {
            errorMessage = "Could not move the meeting to the Trash: \(error.localizedDescription)"
        }
    }

    func enrollMe() async {
        guard !busy, let transcriber else { return }
        errorMessage = nil
        guard await Permissions.microphone() else {
            errorMessage = "Microphone permission is required to enroll your voice."
            return
        }
        processing = "Speak naturally for 6 seconds…"
        processingProgress = 0
        defer { processing = nil }
        var collected: [Float] = []
        mic.preferredDeviceUID = preferredMicUID.isEmpty ? nil : preferredMicUID
        mic.onSamples = { samples, _ in DispatchQueue.main.async { collected.append(contentsOf: samples) } }
        do {
            try mic.start()
            for step in 1...12 {
                try await Task.sleep(nanoseconds: 500_000_000)
                processingProgress = Double(step) / 12
            }
            mic.stop()
            let speech = AudioMath.concatSpeech(collected, ranges: AudioMath.speechRanges(collected))
            guard speech.count > 16_000 * 2, AudioMath.rms(speech) > 0.003 else {
                errorMessage = "Not enough speech was heard. Check the selected microphone and try again."
                return
            }
            let emb = try transcriber.diarizer.embed(audio: speech)
            var next = VoiceStore.load().filter { !$0.isMe }
            next.append(VoiceProfile(id: "me", name: "Me", embedding: emb, isMe: true))
            try VoiceStore.save(next)
            profiles = next
            transcriber.diarizer.profiles = next
        } catch {
            mic.stop()
            errorMessage = error.localizedDescription
        }
    }

    func persistSettings() {
        UserDefaults.standard.set(audioFormatM4A, forKey: "audioFormatM4A")
        UserDefaults.standard.set(autoDeleteDays, forKey: "autoDeleteDays")
        UserDefaults.standard.set(autoSaveFolder, forKey: "autoSaveFolder")
        if storageFolder != UserDefaults.standard.string(forKey: "storageFolder") ?? "" {
            UserDefaults.standard.set(storageFolder, forKey: "storageFolder")
            meetings = MeetingStore.list()
        }
    }

    func confirmClose() -> Bool {
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to this transcript?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            saveMeeting()
            return !isDirty
        case .alertSecondButtonReturn:
            isDirty = false
            return true
        default:
            return false
        }
    }

    private static func findRepoModels() -> URL? {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("models"),
            cwd.appendingPathComponent("../../../models"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("models"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("en-ru-uk.tzf.gz").path) }
    }
}
