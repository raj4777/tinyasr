import MeetingCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { model.selectedMeeting?.id },
                set: { id in model.selectedMeeting = model.meetings.first { $0.id == id } }
            )) {
                Section("Meetings") {
                    ForEach(model.meetings) { meeting in
                        VStack(alignment: .leading) {
                            Text(meeting.title)
                            Text(meeting.mode.title).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(meeting.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let meeting = model.selectedMeeting, !model.isRecording {
                    meetingDetail(meeting)
                } else {
                    livePane
                }
            }
            .padding(16)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Meeting Transcriber").font(.title2.bold())
                Spacer()
                Text(model.status).foregroundStyle(.secondary)
            }
            Text(model.modelMessage).font(.caption)
            ProgressView(value: model.modelProgress)
            Picker("Mode", selection: $model.mode) {
                ForEach(RecordingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.isRecording)
            Text(model.mode.detail).font(.caption).foregroundStyle(.secondary)
            if let suggestion = model.suggestedMode, suggestion != model.mode {
                HStack {
                    Text(suggestion == .inPerson
                         ? "No system audio detected. Switch to In-person / single mic?"
                         : "System audio is active. Switch to Online meeting?")
                    Button("Use \(suggestion.title)") { model.mode = suggestion; model.suggestedMode = nil }
                }
                .padding(8)
                .background(.yellow.opacity(0.15))
            }
            HStack {
                Toggle("Auto-detect language", isOn: $model.autoDetect)
                Spacer()
                Stepper(model.expectedSpeakers == 0 ? "Speakers: auto" : "Speakers: \(model.expectedSpeakers)",
                        value: $model.expectedSpeakers, in: 0...12)
            }
            languagePicker
            HStack {
                Button(model.isRecording ? "Stop" : "Start recording") {
                    Task {
                        if model.isRecording { await model.stop() } else { await model.start() }
                    }
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.modelsReady)
                Button("Enroll my voice") { Task { await model.enrollMe() } }
                    .disabled(model.isRecording || !model.modelsReady)
                if model.profiles.contains(where: \.isMe) {
                    Text("Me voice enrolled").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let err = model.errorMessage {
                Text(err).foregroundStyle(.red)
            }
        }
    }

    private var languagePicker: some View {
        VStack(alignment: .leading) {
            Text("Expected languages (restricts detection; default English, Hindi, Russian)")
                .font(.caption)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(ModelCatalog.languages.prefix(12)) { lang in
                        Toggle(lang.name, isOn: Binding(
                            get: { model.expectedLanguages.contains(lang.code) },
                            set: { on in
                                if on { model.expectedLanguages.insert(lang.code) }
                                else { model.expectedLanguages.remove(lang.code) }
                                Task { await model.refreshModels() }
                            }
                        ))
                        .toggleStyle(.button)
                    }
                }
            }
        }
    }

    private var livePane: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if model.liveLines.isEmpty {
                    Text(model.isRecording ? "Listening…" : "Start a recording, or pick a past meeting.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.liveLines) { line in
                    lineView(line, displaySpeaker: line.speaker)
                }
            }
        }
    }

    private func meetingDetail(_ meeting: MeetingRecord) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Button("Copy") { model.copyTranscript(meeting) }
                Button("Export TXT") { model.export(meeting, ext: "txt") }
                Button("Export MD") { model.export(meeting, ext: "md") }
                Button("Export SRT") { model.export(meeting, ext: "srt") }
            }
            speakerRename(meeting)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(meeting.lines) { line in
                        lineView(line, displaySpeaker: meeting.displaySpeaker(line.speaker))
                    }
                }
            }
        }
    }

    private func speakerRename(_ meeting: MeetingRecord) -> some View {
        let speakers = Array(Set(meeting.lines.map(\.speaker))).sorted()
        return VStack(alignment: .leading) {
            Text("Rename speakers").font(.headline)
            ForEach(speakers, id: \.self) { speaker in
                HStack {
                    Text(speaker).frame(width: 120, alignment: .leading)
                    TextField("Display name", text: Binding(
                        get: { meeting.displaySpeaker(speaker) },
                        set: { model.renameSpeaker(meeting: meeting, from: speaker, to: $0) }
                    ))
                }
            }
        }
    }

    private func lineView(_ line: TranscriptLine, displaySpeaker: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(TranscriptExport.stamp(line.start))  \(displaySpeaker)  ·  \(line.language)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(line.text)
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading) {
            Text(model.isRecording ? "Recording…" : "Idle")
            Button(model.isRecording ? "Stop" : "Start") {
                Task { if model.isRecording { await model.stop() } else { await model.start() } }
            }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(8)
    }
}
