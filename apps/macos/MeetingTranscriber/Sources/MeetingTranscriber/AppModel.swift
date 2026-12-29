import AppKit
import Foundation
import MeetingCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var mode: RecordingMode = .online
    @Published var suggestedMode: RecordingMode?
    @Published var autoDetect = true
    @Published var expectedLanguages: Set<String> = Set(ModelCatalog.defaultExpected)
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
    @Published var enrollSeconds = 0.0
    @Published var profiles: [VoiceProfile] = VoiceStore.load()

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
    private var micSpeech = 0
    private var systemEnergy: Float = 0
    private var systemFrames = 0
    private let repoModels: URL?

    init() {
        let repo = Self.findRepoModels()
        repoModels = repo
        store = ModelStore(repoModels: repo)
        meetings = MeetingStore.list()
        Task { await refreshModels() }
    }

    var languageList: [String] {
        let ordered = ModelCatalog.languages.map(\.code).filter { expectedLanguages.contains($0) }
        return ordered.isEmpty ? ModelCatalog.defaultExpected : ordered
    }

    func refreshModels() async {
        do {
            try AppPaths.ensureDirectories()
            modelMessage = "Downloading models for \(languageList.joined(separator: ", "))…"
            try await store.ensure(languages: languageList) { [weak self] msg, p in
                Task { @MainActor in
                    self?.modelMessage = msg
                    self?.modelProgress = p
                }
            }
            let tx = MeetingTranscriber(store: store)
            try tx.prepare(languages: languageList)
            transcriber = tx
            modelsReady = true
            modelMessage = "Models ready (English, Hindi, Russian and any extra languages you selected)"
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
        guard await Permissions.microphone() else {
            errorMessage = "Microphone permission is required."
            return
        }
        if mode == .online && !Permissions.screen() {
            errorMessage = "Screen Recording permission is required to capture system audio. You can switch to In-person / single mic."
            return
        }
        do {
            try transcriber.prepare(languages: languageList)
            folder = try MeetingStore.makeFolder()
            startedAt = Date()
            micPCM.removeAll()
            systemPCM.removeAll()
            liveLines.removeAll()
            micSpeech = 0
            systemEnergy = 0
            systemFrames = 0
            let lang = languageList.first ?? "en"
            liveMic = try LiveTrackTranscriber(engine: transcriber.engine, language: lang, candidates: languageList, autoDetect: autoDetect)
            liveSystem = mode == .online ? try LiveTrackTranscriber(engine: transcriber.engine, language: lang, candidates: languageList, autoDetect: autoDetect) : nil

            mic.onSamples = { [weak self] samples in
                Task { @MainActor in self?.ingestMic(samples) }
            }
            try mic.start()
            if mode == .online {
                system.onSamples = { [weak self] samples in
                    Task { @MainActor in self?.ingestSystem(samples) }
                }
                try await system.start()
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
        liveMic?.finish()
        liveSystem?.finish()
        guard let transcriber, let folder else { return }
        do {
            try WAV.write(samples: micPCM, to: folder.appendingPathComponent("mic.wav"))
            if mode == .online {
                try WAV.write(samples: systemPCM, to: folder.appendingPathComponent("system.wav"))
            }
            status = "Cleanup pass…"
            let options = TranscribeOptions(
                languages: languageList,
                autoDetect: autoDetect,
                mode: mode,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil
            )
            let micCopy = micPCM
            let sysCopy = mode == .online ? systemPCM : nil
            let lines = try await Task.detached {
                try transcriber.transcribeTracks(mic: micCopy, system: sysCopy, options: options) { msg, p in
                    Task { @MainActor in
                        self.status = "\(msg) \(Int(p * 100))%"
                    }
                }
            }.value
            liveLines = lines
            var meeting = MeetingRecord(
                id: folder.lastPathComponent,
                title: "Meeting \(folder.lastPathComponent)",
                createdAt: startedAt,
                mode: mode,
                languages: languageList,
                expectedSpeakers: expectedSpeakers > 0 ? expectedSpeakers : nil,
                duration: Float(micPCM.count) / 16000,
                lines: lines,
                folder: folder.path
            )
            try MeetingStore.save(meeting)
            meetings = MeetingStore.list()
            selectedMeeting = meetings.first
            status = "Saved to \(folder.path)"
            meeting.lines = lines
        } catch {
            errorMessage = error.localizedDescription
            status = "Stopped with errors"
        }
    }

    func renameSpeaker(meeting: MeetingRecord, from: String, to: String) {
        var m = meeting
        m.speakerNames[from] = to
        try? MeetingStore.save(m)
        meetings = MeetingStore.list()
        selectedMeeting = meetings.first { $0.id == m.id }
        if selectedMeeting == nil { selectedMeeting = m }
    }

    func enrollMe() async {
        errorMessage = nil
        guard await Permissions.microphone() else {
            errorMessage = "Microphone permission is required to enroll your voice."
            return
        }
        guard let transcriber else { return }
        status = "Speak naturally for about 6 seconds…"
        var collected: [Float] = []
        mic.onSamples = { samples in
            collected.append(contentsOf: samples)
        }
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

    func copyTranscript(_ meeting: MeetingRecord) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TranscriptExport.txt(meeting), forType: .string)
    }

    func export(_ meeting: MeetingRecord, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(meeting.id).\(ext)"
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            let text: String
            switch ext {
            case "md": text = TranscriptExport.markdown(meeting)
            case "srt": text = TranscriptExport.srt(meeting)
            default: text = TranscriptExport.txt(meeting)
            }
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func ingestMic(_ samples: [Float]) {
        micPCM.append(contentsOf: samples)
        if AudioMath.rms(samples) > 0.01 { micSpeech += samples.count }
        try? liveMic?.push(samples)
        refreshLive()
        maybeSuggestMode()
    }

    private func ingestSystem(_ samples: [Float]) {
        systemPCM.append(contentsOf: samples)
        systemEnergy += AudioMath.rms(samples)
        systemFrames += 1
        try? liveSystem?.push(samples)
        refreshLive()
        maybeSuggestMode()
    }

    private func refreshLive() {
        var lines: [TranscriptLine] = []
        if let liveMic {
            let speaker = mode == .online ? "Me" : "Speaker"
            lines.append(contentsOf: liveMic.snapshotLines(speaker: speaker, source: "mic"))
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
        } else if mode == .inPerson && sysAvg > 0.01 {
            suggestedMode = .online
        }
    }

    private func stopCaptureOnly() async {
        mic.stop()
        await system.stop()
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
