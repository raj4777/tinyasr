import AppKit
import MeetingCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { model.selectedMeeting?.id },
                set: { id in model.selectMeeting(model.meetings.first { $0.id == id }) }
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
            HSplitView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if let meeting = model.selectedMeeting, !model.isRecording {
                        editor(meeting)
                    } else {
                        livePane
                    }
                }
                .padding(16)
                if let meeting = model.selectedMeeting, !model.isRecording {
                    highlightsSidebar(meeting)
                        .frame(minWidth: 220, idealWidth: 260)
                }
            }
        }
        .sheet(isPresented: $model.showFind) { FindReplaceSheet() }
        .sheet(isPresented: $model.showSettings) { SettingsSheet() }
        .sheet(isPresented: $model.showRetranscribe) { RetranscribeSheet() }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else { url = item as? URL }
                if let url { Task { await model.importFile(url) } }
            }
            return true
        }
        .background(KeyCatcher(model: model))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Meeting Transcriber").font(.title2.bold())
                if model.isDirty { Text("Edited").font(.caption).foregroundStyle(.orange) }
                Spacer()
                Text(model.status).foregroundStyle(.secondary)
            }
            if let notice = model.recoveredNotice {
                Text(notice).font(.caption).foregroundStyle(.orange)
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
                    Text("No system audio detected. Switch to In-person / single mic?")
                    Button("Use \(suggestion.title)") { model.mode = suggestion; model.suggestedMode = nil }
                }
                .padding(8)
                .background(.yellow.opacity(0.15))
            }
            languageControls
            if model.mode == .online {
                processPicker
            }
            HStack {
                Toggle(model.micEnabled ? "Mic on" : "Mic off", isOn: Binding(
                    get: { model.micEnabled },
                    set: { model.setMicEnabled($0) }
                ))
                .toggleStyle(.switch)
                Picker("Input", selection: $model.preferredMicUID) {
                    Text("System default").tag("")
                    ForEach(model.inputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .frame(width: 220)
                .onChange(of: model.preferredMicUID) { _, uid in
                    UserDefaults.standard.set(uid, forKey: "preferredMicUID")
                }
                Spacer()
            }
            .onAppear { model.refreshInputs() }
            HStack {
                Stepper(model.expectedSpeakers == 0 ? "Speakers: auto" : "Speakers: \(model.expectedSpeakers)",
                        value: $model.expectedSpeakers, in: 0...12)
                Spacer()
                Button(model.isRecording ? "Stop" : "Start recording") {
                    Task { if model.isRecording { await model.stop() } else { await model.start() } }
                }
                .disabled(!model.modelsReady)
                Button("Enroll my voice") { Task { await model.enrollMe() } }
                    .disabled(model.isRecording || !model.modelsReady)
                Button("Import…") { model.importPanel() }
                    .disabled(model.isRecording || !model.modelsReady)
            }
            if let err = model.errorMessage {
                Text(err).foregroundStyle(.red).font(.caption)
            }
            Text(Permissions.systemAudioHelp).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var languageControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            languageRow(title: model.mode == .online ? "My mic languages" : "Meeting languages", stream: $model.micLang)
            if model.mode == .online {
                languageRow(title: "System audio languages", stream: $model.systemLang)
            }
        }
    }

    private func languageRow(title: String, stream: Binding<StreamLanguages>) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title).font(.caption)
                Toggle("Auto-detect", isOn: stream.autoDetect)
                Button("EN/HI/RU") { stream.wrappedValue.languages = ModelCatalog.defaultExpected }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(ModelCatalog.languages) { lang in
                        Toggle(lang.name, isOn: Binding(
                            get: { stream.wrappedValue.languages.contains(lang.code) },
                            set: { on in
                                var next = stream.wrappedValue
                                if on { if !next.languages.contains(lang.code) { next.languages.append(lang.code) } }
                                else { next.languages.removeAll { $0 == lang.code } }
                                stream.wrappedValue = next
                                Task { await model.refreshModels() }
                            }
                        ))
                        .toggleStyle(.button)
                    }
                }
            }
        }
    }

    private var processPicker: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Tap specific apps (optional; empty = all system audio except this app)").font(.caption)
                Button("Refresh apps") { model.refreshProcesses() }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(model.availableProcesses) { proc in
                        Toggle(proc.name, isOn: Binding(
                            get: { model.tapBundleIDs.contains(proc.bundleID) },
                            set: { on in
                                if on { model.tapBundleIDs.insert(proc.bundleID) }
                                else { model.tapBundleIDs.remove(proc.bundleID) }
                            }
                        ))
                        .toggleStyle(.button)
                    }
                }
            }
        }
        .onAppear { model.refreshProcesses() }
    }

    private var livePane: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if model.liveLines.isEmpty {
                    Text(model.isRecording ? "Listening…" : "Start a recording, import a file, or pick a past meeting.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.liveLines) { line in
                    Text("\(TranscriptExport.stamp(line.start))  \(line.speaker)  ·  \(line.language)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(line.text)
                }
            }
        }
    }

    private func editor(_ meeting: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            playbackBar
            highlightBar
            speakerRename(meeting)
            audioFiles(meeting)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(meeting.lines) { line in
                            segmentEditor(line, meeting: meeting)
                                .id(line.id)
                        }
                    }
                }
                .onChange(of: model.selectedLineID) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
            if let pending = model.pendingCorrection {
                HStack {
                    Text("Remember “\(pending.0)” → “\(pending.1)” for future transcripts?")
                    Button("Remember") { model.rememberCorrection() }
                    Button("Not now") { model.pendingCorrection = nil }
                }
                .font(.caption)
            }
        }
    }

    private var playbackBar: some View {
        HStack {
            Button(model.playback.isPlaying ? "Pause" : "Play") { model.playback.toggle() }
            Button("−5s") { model.playback.replayBackFive() }
            Slider(value: Binding(
                get: { Double(model.playback.currentTime) },
                set: { model.playback.seek(Float($0)) }
            ), in: 0...Double(max(model.playback.duration, 0.1)))
            Text("\(TranscriptExport.stamp(model.playback.currentTime)) / \(TranscriptExport.stamp(model.playback.duration))")
                .font(.caption.monospacedDigit())
        }
    }

    private var highlightBar: some View {
        HStack {
            TextField("Note for highlight", text: $model.highlightNote)
            ForEach(HighlightKind.allCases) { kind in
                Button(kind.title) { model.addHighlight(kind: kind) }
            }
            Button("Split") {
                if let sel = model.selectedTextRange { model.splitSelected(at: sel.1) }
            }
            Button("Merge next") { model.mergeWithNext() }
            Button("Find…") { model.showFind = true }
            Button("Re-transcribe…") { model.showRetranscribe = true }
        }
    }

    private func segmentEditor(_ line: TranscriptLine, meeting: MeetingRecord) -> some View {
        let following = model.playback.followSegmentID == line.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(TranscriptExport.stampPrecise(line.start)) {
                    model.selectedLineID = line.id
                    model.playback.seek(line.start)
                    model.playback.play()
                }
                Picker("Speaker", selection: Binding(
                    get: { line.speaker },
                    set: { model.assignSpeaker(line.id, $0) }
                )) {
                    ForEach(meeting.speakers, id: \.self) { Text(meeting.displaySpeaker($0)).tag($0) }
                }
                .frame(width: 140)
                Picker("Language", selection: Binding(
                    get: { line.language },
                    set: { model.setLanguage(line.id, $0) }
                )) {
                    ForEach(ModelCatalog.languages) { Text($0.name).tag($0.code) }
                }
                .frame(width: 140)
                Button("Re-transcribe segment") {
                    Task { await model.retranscribeSegment(line.id, language: line.language) }
                }
                if line.needsReview {
                    Text("Check").font(.caption2).padding(3).background(.orange.opacity(0.25))
                }
            }
            TextEditor(text: Binding(
                get: { line.text },
                set: { model.updateLineText(line.id, $0) }
            ))
            .font(.body)
            .frame(minHeight: 44)
            .overlay(highlightOverlay(line, meeting: meeting), alignment: .topLeading)
            .onTapGesture { model.selectedLineID = line.id }
        }
        .padding(8)
        .background(following ? Color.yellow.opacity(0.18) : (line.needsReview ? Color.orange.opacity(0.08) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(model.selectedLineID == line.id ? Color.accentColor : Color.clear))
    }

    private func highlightOverlay(_ line: TranscriptLine, meeting: MeetingRecord) -> some View {
        let marks = meeting.highlights.filter { $0.lineID == line.id }
        return Text(marks.isEmpty ? "" : marks.map(\.kind.title).joined(separator: " · "))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }

    private func speakerRename(_ meeting: MeetingRecord) -> some View {
        VStack(alignment: .leading) {
            Text("Rename speakers").font(.headline)
            ForEach(meeting.speakers, id: \.self) { speaker in
                HStack {
                    Text(speaker).frame(width: 120, alignment: .leading)
                    TextField("Display name", text: Binding(
                        get: { meeting.displaySpeaker(speaker) },
                        set: { model.renameSpeaker(from: speaker, to: $0) }
                    ))
                }
            }
        }
    }

    private func audioFiles(_ meeting: MeetingRecord) -> some View {
        HStack {
            Text("Audio: \(meeting.audioFiles.joined(separator: ", "))").font(.caption)
            Button("Reveal in Finder") { model.revealAudio() }
            Button("Export Audio…") { model.exportAudio() }
        }
    }

    private func highlightsSidebar(_ meeting: MeetingRecord) -> some View {
        VStack(alignment: .leading) {
            Text("Highlights").font(.headline).padding(.top, 16)
            List(meeting.highlights) { h in
                Button {
                    model.jumpToHighlight(h)
                } label: {
                    VStack(alignment: .leading) {
                        Text(h.kind.title).font(.caption).foregroundStyle(.secondary)
                        Text(h.snippet)
                        if !h.note.isEmpty { Text(h.note).font(.caption) }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }
}

struct FindReplaceSheet: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find & Replace").font(.headline)
            TextField("Find", text: $model.findText)
            TextField("Replace", text: $model.replaceText)
            Toggle("Case sensitive", isOn: $model.findCase)
            Toggle("Whole word", isOn: $model.findWholeWord)
            HStack {
                Button("Replace all") { model.applyFindReplace(); model.showFind = false }
                Button("Close") { model.showFind = false }
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

struct RetranscribeSheet: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Re-transcribe with different languages").font(.headline)
            Text("Uses the language choices in the main window.")
            Button("Re-transcribe") {
                Task { await model.retranscribeSelected(); model.showRetranscribe = false }
            }
            Button("Cancel") { model.showRetranscribe = false }
        }
        .padding(20)
        .frame(width: 360)
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.headline)
            Toggle("Save audio as AAC .m4a (WAV is always kept as the working copy)", isOn: $model.audioFormatM4A)
            Stepper(model.autoDeleteDays == 0 ? "Auto-delete audio: off" : "Auto-delete audio after \(model.autoDeleteDays) days",
                    value: $model.autoDeleteDays, in: 0...365)
            TextField("Storage folder (empty = Documents/MeetingTranscriber)", text: $model.storageFolder)
            TextField("Auto-save Markdown folder (optional)", text: $model.autoSaveFolder)
            Text("Correction list").font(.headline)
            ForEach(model.corrections) { rule in
                Text("\(rule.from) → \(rule.to)")
            }
            HStack {
                Button("Save") { model.persistSettings(); model.showSettings = false }
                Button("Close") { model.showSettings = false }
            }
        }
        .padding(20)
        .frame(width: 460)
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
            Button(model.micEnabled ? "Turn mic off" : "Turn mic on") {
                model.setMicEnabled(!model.micEnabled)
            }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(8)
    }
}

struct KeyCatcher: NSViewRepresentable {
    var model: AppModel
    func makeNSView(context: Context) -> NSView {
        let view = KeyView()
        view.model = model
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class KeyView: NSView {
    weak var model: AppModel?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers == "z" {
                if event.modifierFlags.contains(.shift) { model.redo() } else { model.undo() }
                return
            }
            if event.charactersIgnoringModifiers == "f" { model.showFind = true; return }
            if event.charactersIgnoringModifiers == "s" {
                if event.modifierFlags.contains(.shift) { model.saveAs() } else { model.saveMeeting() }
                return
            }
        }
        switch event.keyCode {
        case 49: model.playback.toggle()
        case 123 where event.modifierFlags.contains(.option): model.playback.replayBackFive()
        case 124: model.nextSegment()
        case 123: model.prevSegment()
        default: super.keyDown(with: event)
        }
    }
}
