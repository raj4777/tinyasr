import AppKit
import Foundation
import MeetingCore
import SwiftUI
import UniformTypeIdentifiers

struct EditorSnapshot {
    var lines: [TranscriptLine]
    var speakerNames: [String: String]
    var highlights: [TranscriptHighlight]
    var title: String
}

@MainActor
final class AppModel: ObservableObject {
    @Published var mode: RecordingMode = .online
    @Published var suggestedMode: RecordingMode?
    @Published var micLang = StreamLanguages()
    @Published var systemLang = StreamLanguages()
    @Published var expectedSpeakers: Int = 0
    @Published var isRecording = false
    @Published var status = "Idle"
    @Published var modelMessage = "Checking models…"
    @Published var modelProgress = 0.0
    @Published var modelsReady = false
    @Published var liveLines: [TranscriptLine] = []
    @Published var meetings: [MeetingRecord] = []
    @Published var selectedMeeting: MeetingRecord?
    @Published var errorMessage: String?
    @Published var profiles: [VoiceProfile] = VoiceStore.load()
    @Published var isDirty = false
    @Published var selectedLineID: UUID?
    @Published var selectedTextRange: (UUID, Int, Int)?
    @Published var findText = ""
    @Published var replaceText = ""
    @Published var findCase = false
    @Published var findWholeWord = true
    @Published var showFind = false
    @Published var showSettings = false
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
    @Published var recoveredNotice: String?
    @Published var micEnabled = UserDefaults.standard.object(forKey: "micEnabled") as? Bool ?? true
    @Published var preferredMicUID = UserDefaults.standard.string(forKey: "preferredMicUID") ?? ""
    @Published var inputDevices: [AudioInputDevice] = []
    @Published var micOffGaps: [(Float, Float)] = []
    private var micOffStarted: Float?

    let playback = PlaybackController()

    private var store: ModelStore
    private var transcriber: MeetingTranscriber?
    private let mic = MicCapture()
    private let system = SystemAudioCapture()
    private var micPCM: [Float] = []
    private var systemPCM: [Float] = []
    private var liveMic: LiveTrackTranscriber?
    private var liveSystem: LiveTrackTranscriber?
    private var startedAt = Date()
    private var folder: URL?
    private var micWriter: IncrementalWAVWriter?
    private var systemWriter: IncrementalWAVWriter?
    private var micSpeech = 0
    private var systemEnergy: Float = 0
    private var systemFrames = 0
    private var systemSilentSeconds: Float = 0
    private var undoStack: [EditorSnapshot] = []
    private var redoStack: [EditorSnapshot] = []
    private let repoModels: URL?

    init() {
        let repo = Self.findRepoModels()
        repoModels = repo
        store = ModelStore(repoModels: repo)
        meetings = MeetingStore.list()
        recoverInterrupted()
        MeetingStore.purgeOldAudio(olderThanDays: autoDeleteDays)
        playback.onTick = { [weak self] t in self?.follow(time: t) }
        Task { await refreshModels() }
    }

    var languageUnion: [String] {
        Array(Set(micLang.languages + systemLang.languages)).sorted()
    }

    func refreshModels() async {
        do {
            try AppPaths.ensureDirectories()
            modelMessage = "Downloading models…"
            try await store.ensure(languages: languageUnion.isEmpty ? ModelCatalog.defaultExpected : languageUnion) { [weak self] msg, p in
                Task { @MainActor in
                    self?.modelMessage = msg
                    self?.modelProgress = p
                }
            }
            let tx = MeetingTranscriber(store: store)
            try tx.prepare(languages: languageUnion.isEmpty ? ModelCatalog.defaultExpected : languageUnion)
            transcriber = tx
            modelsReady = true
            modelMessage = "Models ready"
            modelProgress = 1
        } catch {
            modelsReady = false
            modelMessage = "Model setup failed: \(error.localizedDescription)"
        }
    }

    func start() async {
        errorMessage = nil
        suggestedMode = nil
        guard modelsReady, let transcriber else {
            errorMessage = "Models are not ready yet."
            return
        }
        if mode == .inPerson && !micEnabled {
            errorMessage = "In-person meetings need the microphone. Turn the mic toggle on, or switch to Online meeting to record system audio only."
            return
        }
        if micEnabled {
            guard await Permissions.microphone() else {
                errorMessage = "Microphone permission is required."
                return
            }
        }
        do {
            try transcriber.prepare(languages: languageUnion)
            folder = try MeetingStore.makeFolder()
            startedAt = Date()
            micPCM.removeAll()
            systemPCM.removeAll()
            liveLines.removeAll()
            micSpeech = 0
            systemEnergy = 0
            systemFrames = 0
            systemSilentSeconds = 0
            micOffGaps = []
            micOffStarted = micEnabled ? nil : 0
            micWriter = try IncrementalWAVWriter(url: folder!.appendingPathComponent("mic.partial.wav"))
            if mode == .online {
                systemWriter = try IncrementalWAVWriter(url: folder!.appendingPathComponent("system.partial.wav"))
            }
            try "1".write(to: folder!.appendingPathComponent("recording.inprogress"), atomically: true, encoding: .utf8)

            let micStart = micLang.languages.first ?? "en"
            liveMic = try LiveTrackTranscriber(engine: transcriber.engine, language: micStart, candidates: micLang.languages, autoDetect: micLang.autoDetect)
            liveSystem = mode == .online ? try LiveTrackTranscriber(engine: transcriber.engine, language: systemLang.languages.first ?? "en", candidates: systemLang.languages, autoDetect: systemLang.autoDetect) : nil

            mic.preferredDeviceUID = preferredMicUID.isEmpty ? nil : preferredMicUID
            mic.onSamples = { [weak self] samples in
                Task { @MainActor in self?.ingestMic(samples) }
            }
            if micEnabled {
                try mic.start()
            }
            if mode == .online {
                system.includeBundleIDs = Array(tapBundleIDs)
                system.onSamples = { [weak self] samples in
                    Task { @MainActor in self?.ingestSystem(samples) }
                }
                try system.start()
            }
            isRecording = true
            status = mode == .online ? "Recording online meeting…" : "Recording in-person meeting…"
        } catch {
            errorMessage = error.localizedDescription
            await stopCaptureOnly()
        }
    }

    func stop() async {
        guard isRecording else { return }
        isRecording = false
        status = "Finishing live transcript…"
        await stopCaptureOnly()
        micWriter?.finish()
        systemWriter?.finish()
        liveMic?.finish()
        liveSystem?.finish()
        if let start = micOffStarted {
            micOffGaps.append((start, currentRecordTime()))
            micOffStarted = nil
        }
        await finalizeRecording(folder: folder, mic: micPCM, system: mode == .online ? systemPCM : nil, mode: mode, startedAt: startedAt)
    }

    func setMicEnabled(_ on: Bool) {
        if !on && mode == .inPerson && !isRecording {
            errorMessage = "In-person meetings need the microphone. The toggle can stay off only for online system-audio recording."
        }
        micEnabled = on
        UserDefaults.standard.set(on, forKey: "micEnabled")
        guard isRecording else { return }
        if on {
            micOffStarted.map { micOffGaps.append(($0, currentRecordTime())) }
            micOffStarted = nil
            mic.preferredDeviceUID = preferredMicUID.isEmpty ? nil : preferredMicUID
            try? mic.start()
            status = "Microphone on"
        } else {
            mic.stop()
            micOffStarted = currentRecordTime()
            status = "Microphone off — system audio still recording. Teams/Zoom mic is unchanged."
        }
    }

    func refreshInputs() {
        inputDevices = MicCapture.inputDevices()
    }

    private func currentRecordTime() -> Float {
        Float(max(micPCM.count, systemPCM.count)) / 16000
    }

    func importFile(_ url: URL) async {
        errorMessage = nil
        guard modelsReady else {
            errorMessage = "Models are not ready yet."
            return
        }
        do {
            status = "Importing \(url.lastPathComponent)…"
            let pcm = try AudioImport.loadMono16k(url)
            let dest = try MeetingStore.makeFolder()
            try WAV.write(samples: pcm, to: dest.appendingPathComponent("mic.wav"))
            await finalizeRecording(folder: dest, mic: pcm, system: nil, mode: .inPerson, startedAt: Date(), title: url.deletingPathExtension().lastPathComponent)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func retranscribeSelected() async {
        guard var meeting = selectedMeeting, let transcriber else { return }
        do {
            status = "Re-transcribing…"
            let dir = URL(fileURLWithPath: meeting.folder)
            let mic = try loadMeetingAudio(dir, names: ["mic.wav", "mic.m4a", "imported.wav"])
            let system = meeting.mode == .online ? try? loadMeetingAudio(dir, names: ["system.wav", "system.m4a"]) : nil
            let options = TranscribeOptions(
                languages: languageUnion,
                autoDetect: micLang.autoDetect,
                mode: meeting.mode,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : meeting.expectedSpeakers,
                micLanguages: micLang,
                systemLanguages: systemLang
            )
            try transcriber.prepare(languages: options.allLanguages)
            var lines = try transcriber.transcribeTracks(mic: mic, system: system, options: options) { _, _ in }
            lines = VocabularyStore.apply(lines: lines, rules: corrections)
            pushUndo()
            meeting.lines = lines
            meeting.micLanguages = micLang
            meeting.systemLanguages = systemLang
            meeting.languages = languageUnion
            meeting.highlights = []
            selectedMeeting = meeting
            markDirty()
            status = "Re-transcribed. Save to keep the new transcript."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectMeeting(_ meeting: MeetingRecord?) {
        if isDirty { saveMeeting() }
        selectedMeeting = meeting
        selectedLineID = meeting?.lines.first?.id
        isDirty = false
        undoStack.removeAll()
        redoStack.removeAll()
        if let meeting {
            loadPlayback(for: meeting)
            micLang = meeting.micLanguages
            systemLang = meeting.systemLanguages
        }
    }

    func markDirty() {
        isDirty = true
        NSApp.keyWindow?.isDocumentEdited = true
    }

    func saveMeeting() {
        guard var meeting = selectedMeeting else { return }
        do {
            try MeetingStore.save(meeting)
            meetings = MeetingStore.list()
            selectedMeeting = meetings.first { $0.id == meeting.id } ?? meeting
            isDirty = false
            NSApp.keyWindow?.isDocumentEdited = false
            status = "Saved"
            if !autoSaveFolder.isEmpty {
                let dest = URL(fileURLWithPath: autoSaveFolder).appendingPathComponent("\(meeting.title).md")
                try? TranscriptExport.markdown(meeting).write(to: dest, atomically: true, encoding: .utf8)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveAs() {
        guard let meeting = selectedMeeting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md")!, UTType(filenameExtension: "srt")!, .rtf, UTType(filenameExtension: "docx")!, .json]
        panel.nameFieldStringValue = "\(meeting.title).md"
        if let last = UserDefaults.standard.string(forKey: "lastSaveFolder") {
            panel.directoryURL = URL(fileURLWithPath: last)
        }
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "lastSaveFolder")
            Task { @MainActor in self?.writeExport(meeting, to: url) }
        }
    }

    func exportTranscript() { saveAs() }

    func openTranscript() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText, UTType(filenameExtension: "md")!]
        panel.canChooseDirectories = true
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.openURL(url) }
        }
    }

    func importPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .wav, .mp3]
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            Task { await self?.importFile(url) }
        }
    }

    func exportAudio() {
        guard let meeting = selectedMeeting else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Export Here"
        panel.begin { resp in
            guard resp == .OK, let dir = panel.url else { return }
            let src = URL(fileURLWithPath: meeting.folder)
            for name in meeting.audioFiles {
                let from = src.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: from.path) {
                    try? FileManager.default.copyItem(at: from, to: dir.appendingPathComponent(name))
                }
            }
        }
    }

    func revealAudio() {
        guard let meeting = selectedMeeting else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: meeting.folder))
    }

    func copyTranscript() {
        guard let meeting = selectedMeeting else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TranscriptExport.txt(meeting), forType: .string)
    }

    // MARK: - Editor

    func updateLineText(_ id: UUID, _ text: String) {
        guard var meeting = selectedMeeting, let i = meeting.lines.firstIndex(where: { $0.id == id }) else { return }
        let old = meeting.lines[i].text
        pushUndo()
        meeting.lines[i].text = text
        meeting.highlights.removeAll { $0.lineID == id && $0.endOffset > text.count }
        selectedMeeting = meeting
        markDirty()
        offerCorrection(from: old, to: text)
    }

    func assignSpeaker(_ id: UUID, _ speaker: String) {
        guard var meeting = selectedMeeting, let i = meeting.lines.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        meeting.lines[i].speaker = speaker
        selectedMeeting = meeting
        markDirty()
    }

    func renameSpeaker(from: String, to: String) {
        guard var meeting = selectedMeeting else { return }
        pushUndo()
        meeting.speakerNames[from] = to
        selectedMeeting = meeting
        markDirty()
    }

    func setLanguage(_ id: UUID, _ language: String) {
        guard var meeting = selectedMeeting, let i = meeting.lines.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        meeting.lines[i].language = language
        selectedMeeting = meeting
        markDirty()
    }

    func retranscribeSegment(_ id: UUID, language: String) async {
        guard var meeting = selectedMeeting, let transcriber, let i = meeting.lines.firstIndex(where: { $0.id == id }) else { return }
        do {
            let line = meeting.lines[i]
            let dir = URL(fileURLWithPath: meeting.folder)
            let names = line.source == "system" ? ["system.wav", "system.m4a"] : ["mic.wav", "mic.m4a"]
            let pcm = try loadMeetingAudio(dir, names: names)
            try transcriber.prepare(languages: [language])
            let text = try transcriber.retranscribeSegment(pcm: pcm, start: line.start, end: line.end, language: language)
            pushUndo()
            meeting.lines[i].text = VocabularyStore.apply(text, rules: corrections)
            meeting.lines[i].language = language
            meeting.lines[i].languageConfidence = 1
            selectedMeeting = meeting
            markDirty()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func splitSelected(at offset: Int) {
        guard var meeting = selectedMeeting, let id = selectedLineID, let i = meeting.lines.firstIndex(where: { $0.id == id }),
              let parts = TranscriptEdit.split(meeting.lines[i], at: offset) else { return }
        pushUndo()
        meeting.lines.replaceSubrange(i...i, with: [parts.0, parts.1])
        meeting.highlights.removeAll { $0.lineID == id }
        selectedMeeting = meeting
        selectedLineID = parts.0.id
        markDirty()
    }

    func mergeWithNext() {
        guard var meeting = selectedMeeting, let id = selectedLineID, let i = meeting.lines.firstIndex(where: { $0.id == id }), i + 1 < meeting.lines.count else { return }
        pushUndo()
        let merged = TranscriptEdit.merge(meeting.lines[i], meeting.lines[i + 1])
        meeting.highlights.removeAll { $0.lineID == meeting.lines[i + 1].id }
        meeting.lines.replaceSubrange(i...(i + 1), with: [merged])
        selectedMeeting = meeting
        markDirty()
    }

    func nudgeTimestamps(startDelta: Float, endDelta: Float) {
        guard var meeting = selectedMeeting, let id = selectedLineID, let i = meeting.lines.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        meeting.lines[i].start = max(0, meeting.lines[i].start + startDelta)
        meeting.lines[i].end = max(meeting.lines[i].start + 0.05, meeting.lines[i].end + endDelta)
        selectedMeeting = meeting
        markDirty()
    }

    func applyFindReplace() {
        guard var meeting = selectedMeeting else { return }
        pushUndo()
        let (lines, n) = TranscriptEdit.findReplace(lines: meeting.lines, find: findText, replace: replaceText, caseSensitive: findCase, wholeWord: findWholeWord)
        meeting.lines = lines
        selectedMeeting = meeting
        markDirty()
        status = "Replaced \(n) occurrence(s)"
    }

    func addHighlight(kind: HighlightKind) {
        guard var meeting = selectedMeeting, let sel = selectedTextRange else { return }
        let (lineID, start, end) = sel
        guard let line = meeting.lines.first(where: { $0.id == lineID }), start < end, end <= line.text.count else { return }
        pushUndo()
        let chars = Array(line.text)
        let snippet = String(chars[start..<end])
        meeting.highlights.append(TranscriptHighlight(lineID: lineID, startOffset: start, endOffset: end, kind: kind, note: highlightNote, snippet: snippet))
        selectedMeeting = meeting
        highlightNote = ""
        markDirty()
    }

    func jumpToHighlight(_ h: TranscriptHighlight) {
        selectedLineID = h.lineID
        if let line = selectedMeeting?.lines.first(where: { $0.id == h.lineID }) {
            playback.seek(line.start)
            playback.play()
        }
    }

    func undo() {
        guard let snap = undoStack.popLast(), var meeting = selectedMeeting else { return }
        redoStack.append(currentSnapshot(meeting))
        meeting.lines = snap.lines
        meeting.speakerNames = snap.speakerNames
        meeting.highlights = snap.highlights
        meeting.title = snap.title
        selectedMeeting = meeting
        markDirty()
    }

    func redo() {
        guard let snap = redoStack.popLast(), var meeting = selectedMeeting else { return }
        undoStack.append(currentSnapshot(meeting))
        meeting.lines = snap.lines
        meeting.speakerNames = snap.speakerNames
        meeting.highlights = snap.highlights
        meeting.title = snap.title
        selectedMeeting = meeting
        markDirty()
    }

    func rememberCorrection() {
        guard let pending = pendingCorrection else { return }
        corrections.append(CorrectionRule(from: pending.0, to: pending.1))
        try? VocabularyStore.save(corrections)
        pendingCorrection = nil
    }

    func playSelected() {
        guard let meeting = selectedMeeting, let id = selectedLineID, let line = meeting.lines.first(where: { $0.id == id }) else {
            playback.toggle()
            return
        }
        playback.seek(line.start)
        playback.play()
    }

    func nextSegment() { moveSegment(1) }
    func prevSegment() { moveSegment(-1) }

    func enrollMe() async {
        errorMessage = nil
        guard await Permissions.microphone() else {
            errorMessage = "Microphone permission is required to enroll your voice."
            return
        }
        guard let transcriber else { return }
        status = "Speak naturally for about 6 seconds…"
        var collected: [Float] = []
        mic.onSamples = { samples in collected.append(contentsOf: samples) }
        do {
            try mic.start()
            try await Task.sleep(nanoseconds: 6_000_000_000)
            mic.stop()
            let emb = try transcriber.diarizer.embed(audio: collected)
            var next = VoiceStore.load().filter { !$0.isMe }
            next.append(VoiceProfile(id: "me", name: "Me", embedding: emb, isMe: true))
            try VoiceStore.save(next)
            profiles = next
            transcriber.diarizer.profiles = next
            status = "Your voice is enrolled as Me"
        } catch {
            mic.stop()
            errorMessage = error.localizedDescription
        }
    }

    func refreshProcesses() {
        availableProcesses = SystemAudioCapture.audioProcesses()
    }

    func persistSettings() {
        UserDefaults.standard.set(audioFormatM4A, forKey: "audioFormatM4A")
        UserDefaults.standard.set(autoDeleteDays, forKey: "autoDeleteDays")
        UserDefaults.standard.set(autoSaveFolder, forKey: "autoSaveFolder")
        UserDefaults.standard.set(storageFolder, forKey: "storageFolder")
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
            return true
        case .alertSecondButtonReturn:
            isDirty = false
            return true
        default:
            return false
        }
    }

    // MARK: - Private

    private func finalizeRecording(folder: URL?, mic: [Float], system: [Float]?, mode: RecordingMode, startedAt: Date, title: String? = nil) async {
        guard let transcriber, let folder else { return }
        do {
            try WAV.write(samples: mic, to: folder.appendingPathComponent("mic.wav"))
            var audioFiles = ["mic.wav"]
            if let system {
                try WAV.write(samples: system, to: folder.appendingPathComponent("system.wav"))
                audioFiles.append("system.wav")
            }
            let mixed = system.map { AudioMix.mix(mic, $0) } ?? mic
            try WAV.write(samples: mixed, to: folder.appendingPathComponent("mixed.wav"))
            audioFiles.append("mixed.wav")
            if audioFormatM4A {
                try? AudioImport.writeM4A(samples: mic, to: folder.appendingPathComponent("mic.m4a"))
                if let system { try? AudioImport.writeM4A(samples: system, to: folder.appendingPathComponent("system.m4a")) }
                try? AudioImport.writeM4A(samples: mixed, to: folder.appendingPathComponent("mixed.m4a"))
                audioFiles.append(contentsOf: ["mic.m4a", "mixed.m4a"] + (system == nil ? [] : ["system.m4a"]))
            }
            status = "Cleanup pass…"
            let options = TranscribeOptions(
                languages: languageUnion,
                autoDetect: micLang.autoDetect,
                mode: mode,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                micLanguages: micLang,
                systemLanguages: systemLang
            )
            var lines = try await Task.detached {
                try transcriber.transcribeTracks(mic: mic, system: system, options: options) { msg, p in
                    Task { @MainActor in self.status = "\(msg) \(Int(p * 100))%" }
                }
            }.value
            lines = VocabularyStore.apply(lines: lines, rules: corrections)
            for gap in micOffGaps {
                lines.append(TranscriptLine(start: gap.0, end: gap.1, text: "[Microphone off]", language: "", languageConfidence: 1, speaker: "Me", source: "mic"))
            }
            lines.sort { $0.start < $1.start }
            liveLines = lines
            let meeting = MeetingRecord(
                id: folder.lastPathComponent,
                title: title ?? "Meeting \(folder.lastPathComponent)",
                createdAt: startedAt,
                mode: mode,
                languages: languageUnion,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                duration: Float(mic.count) / 16000,
                lines: lines,
                folder: folder.path,
                micLanguages: micLang,
                systemLanguages: systemLang,
                audioFiles: audioFiles
            )
            try MeetingStore.save(meeting)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("recording.inprogress"))
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("mic.partial.wav"))
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("system.partial.wav"))
            meetings = MeetingStore.list()
            selectMeeting(meetings.first)
            status = "Saved to \(folder.path)"
        } catch {
            errorMessage = error.localizedDescription
            status = "Stopped with errors"
        }
    }

    private func recoverInterrupted() {
        for dir in MeetingStore.interruptedFolders() {
            let micURL = dir.appendingPathComponent("mic.partial.wav")
            guard let mic = try? WAV.readMono16k(micURL) else { continue }
            let systemURL = dir.appendingPathComponent("system.partial.wav")
            let system = try? WAV.readMono16k(systemURL)
            try? WAV.write(samples: mic, to: dir.appendingPathComponent("mic.wav"))
            if let system { try? WAV.write(samples: system, to: dir.appendingPathComponent("system.wav")) }
            let mixed = system.map { AudioMix.mix(mic, $0) } ?? mic
            try? WAV.write(samples: mixed, to: dir.appendingPathComponent("mixed.wav"))
            let meeting = MeetingRecord(
                id: dir.lastPathComponent,
                title: "Recovered \(dir.lastPathComponent)",
                createdAt: Date(),
                mode: system == nil ? .inPerson : .online,
                languages: ModelCatalog.defaultExpected,
                expectedSpeakers: nil,
                duration: Float(mic.count) / 16000,
                lines: [],
                folder: dir.path,
                audioFiles: system == nil ? ["mic.wav", "mixed.wav"] : ["mic.wav", "system.wav", "mixed.wav"]
            )
            try? MeetingStore.save(meeting)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("recording.inprogress"))
            recoveredNotice = "Recovered an interrupted recording in \(dir.lastPathComponent). Open it and use Re-transcribe."
        }
        meetings = MeetingStore.list()
    }

    private func ingestMic(_ samples: [Float]) {
        guard micEnabled else { return }
        micPCM.append(contentsOf: samples)
        micWriter?.append(samples)
        if AudioMath.rms(samples) > 0.01 { micSpeech += samples.count }
        try? liveMic?.push(samples)
        refreshLive()
        maybeSuggestMode()
    }

    private func ingestSystem(_ samples: [Float]) {
        systemPCM.append(contentsOf: samples)
        if !micEnabled {
            // Keep the mic timeline aligned while this app's mic capture is released.
            let silence = [Float](repeating: 0, count: samples.count)
            micPCM.append(contentsOf: silence)
            micWriter?.append(silence)
        }
        systemWriter?.append(samples)
        let rms = AudioMath.rms(samples)
        systemEnergy += rms
        systemFrames += 1
        if rms < 0.00001 { systemSilentSeconds += Float(samples.count) / 16000 } else { systemSilentSeconds = 0 }
        if systemSilentSeconds > 6 && micSpeech > 16_000 * 2 {
            errorMessage = CaptureError.systemAudioDenied.errorDescription
        }
        try? liveSystem?.push(samples)
        refreshLive()
        maybeSuggestMode()
    }

    private func refreshLive() {
        var lines: [TranscriptLine] = []
        if let liveMic {
            lines.append(contentsOf: liveMic.snapshotLines(speaker: mode == .online ? "Me" : "Speaker", source: "mic"))
        }
        if let liveSystem {
            lines.append(contentsOf: liveSystem.snapshotLines(speaker: "Others", source: "system"))
        }
        liveLines = lines
    }

    private func maybeSuggestMode() {
        let seconds = Float(micPCM.count) / 16000
        guard seconds > 8 else { return }
        let sysAvg = systemFrames > 0 ? systemEnergy / Float(systemFrames) : 0
        if mode == .online && sysAvg < 0.002 && micSpeech > 16_000 * 3 {
            suggestedMode = .inPerson
        }
    }

    private func stopCaptureOnly() async {
        mic.stop()
        system.stop()
    }

    private func loadPlayback(for meeting: MeetingRecord) {
        let dir = URL(fileURLWithPath: meeting.folder)
        let candidates = ["mixed.m4a", "mixed.wav", "mic.m4a", "mic.wav"]
        if let url = candidates.map({ dir.appendingPathComponent($0) }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            playback.load(url: url)
        }
    }

    private func loadMeetingAudio(_ dir: URL, names: [String]) throws -> [Float] {
        for name in names {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                return try AudioImport.loadMono16k(url)
            }
        }
        throw CaptureError.format
    }

    private func follow(time: Float) {
        guard let meeting = selectedMeeting else { return }
        playback.followSegmentID = meeting.lines.first { time >= $0.start && time <= $0.end }?.id
    }

    private func moveSegment(_ delta: Int) {
        guard let meeting = selectedMeeting, !meeting.lines.isEmpty else { return }
        let idx = meeting.lines.firstIndex { $0.id == selectedLineID } ?? 0
        let next = min(max(0, idx + delta), meeting.lines.count - 1)
        selectedLineID = meeting.lines[next].id
        playback.seek(meeting.lines[next].start)
    }

    private func pushUndo() {
        guard let meeting = selectedMeeting else { return }
        undoStack.append(currentSnapshot(meeting))
        redoStack.removeAll()
        if undoStack.count > 100 { undoStack.removeFirst() }
    }

    private func currentSnapshot(_ meeting: MeetingRecord) -> EditorSnapshot {
        EditorSnapshot(lines: meeting.lines, speakerNames: meeting.speakerNames, highlights: meeting.highlights, title: meeting.title)
    }

    private func offerCorrection(from old: String, to new: String) {
        let oldWords = Set(old.split(separator: " ").map(String.init))
        let newWords = Set(new.split(separator: " ").map(String.init))
        if let added = newWords.subtracting(oldWords).first, let removed = oldWords.subtracting(newWords).first, added != removed {
            pendingCorrection = (removed, added)
        }
    }

    private func writeExport(_ meeting: MeetingRecord, to url: URL) {
        do {
            switch url.pathExtension.lowercased() {
            case "md": try TranscriptExport.markdown(meeting).write(to: url, atomically: true, encoding: .utf8)
            case "srt": try TranscriptExport.srt(meeting).write(to: url, atomically: true, encoding: .utf8)
            case "rtf": try TranscriptExport.rtf(meeting).write(to: url, atomically: true, encoding: .utf8)
            case "docx": try DocxExport.write(meeting, to: url)
            case "json": try MeetingStore.encoder.encode(meeting).write(to: url)
            default: try TranscriptExport.txt(meeting).write(to: url, atomically: true, encoding: .utf8)
            }
            var m = meeting
            m.savedTranscriptPath = url.path
            selectedMeeting = m
            try? MeetingStore.save(m)
            isDirty = false
            status = "Saved \(url.lastPathComponent)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openURL(_ url: URL) {
        if url.hasDirectoryPath, let meeting = MeetingStore.load(fromFolder: url) {
            selectMeeting(meeting)
            return
        }
        if url.pathExtension.lowercased() == "json", let meeting = try? MeetingStore.load(fromJSON: url) {
            selectMeeting(meeting)
            return
        }
        errorMessage = "Open a meeting.json file or a meeting folder."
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
