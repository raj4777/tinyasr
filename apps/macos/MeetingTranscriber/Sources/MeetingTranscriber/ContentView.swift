import AppKit
import MeetingCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var trashing: MeetingRecord?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                BannerStack()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(model.isRecording ? "Recording" : (model.selectedMeeting?.title ?? "New Recording"))
        .toolbar { toolbar }
        .sheet(isPresented: $model.showFind) { FindReplaceSheet() }
        .sheet(isPresented: $model.showRetranscribe) {
            if let meeting = model.selectedMeeting { RetranscribeSheet(meeting: meeting) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL), !model.busy, model.modelsReady else { return false }
            Task { await model.importFile(url) }
            return true
        }
        .confirmationDialog("Move “\(trashing?.title ?? "")” to the Trash?", isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }), presenting: trashing) { meeting in
            Button("Move to Trash", role: .destructive) { model.moveToTrash(meeting) }
        } message: { _ in
            Text("This includes the meeting's audio and transcript.")
        }
    }

    @ViewBuilder private var detail: some View {
        if model.isRecording {
            RecordingView(meter: model.meter)
        } else if model.processing != nil && model.selectedMeeting == nil {
            ProcessingView()
        } else if let meeting = model.selectedMeeting {
            EditorView(meeting: meeting, playback: model.playback)
        } else {
            SetupView()
        }
    }

    private var sidebar: some View {
        List(selection: Binding(
            get: { model.selectedMeeting?.id },
            set: { id in if let id { model.selectMeeting(model.meetings.first { $0.id == id }) } }
        )) {
            Section("Meetings") {
                ForEach(model.meetings) { meeting in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meeting.title).lineLimit(1)
                            Text("\(meeting.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(clock(meeting.duration))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } icon: {
                        Image(systemName: meeting.mode == .online ? "video" : "person.2")
                    }
                    .tag(meeting.id)
                    .contextMenu {
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: meeting.folder)]) }
                        Button("Move to Trash…", role: .destructive) { trashing = meeting }.disabled(model.busy)
                    }
                }
            }
        }
        .overlay {
            if model.meetings.isEmpty {
                ContentUnavailableView("No Meetings", systemImage: "waveform", description: Text("Recordings appear here."))
            }
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isRecording {
                Button { Task { await model.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Stop and transcribe")
                    .disabled(model.processing != nil)
            } else {
                if model.selectedMeeting != nil {
                    Button { model.selectMeeting(nil) } label: { Label("New Recording", systemImage: "plus") }
                        .help("Set up a new recording")
                        .disabled(model.busy)
                }
                Button { model.importPanel() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                    .help("Import an audio or video file")
                    .disabled(model.busy || !model.modelsReady)
            }
        }
    }
}

func clock(_ seconds: Float) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Messages

struct BannerStack: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let text = model.errorMessage {
                banner(text, symbol: "exclamationmark.triangle.fill", tint: .red) { model.errorMessage = nil }
            }
            if let text = model.captureWarning {
                banner(text, symbol: "speaker.slash.fill", tint: .orange, close: nil)
            }
            if let pending = model.pendingCorrection {
                HStack {
                    Text("Always replace “\(pending.0)” with “\(pending.1)” in future transcripts?")
                    Spacer()
                    Button("Remember") { model.rememberCorrection() }
                    Button("Not Now") { model.pendingCorrection = nil }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.quaternary)
            }
        }
    }

    private func banner(_ text: String, symbol: String, tint: Color, close: (() -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).textSelection(.enabled)
            Spacer()
            if text.contains("System Settings") {
                Button("Open Settings") {
                    let pane = text.contains("→ Microphone") ? "Privacy_Microphone" : "Privacy_ScreenCapture"
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
            }
            if let close {
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(tint.opacity(0.12))
    }
}

struct ProcessingView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            ProgressView(value: model.processingProgress).frame(width: 280)
            Text(model.processing ?? "").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - New recording

struct SetupView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Meeting type", selection: $model.mode) {
                        ForEach(RecordingMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.mode) { Task { await model.refreshModels() } }
                    Text(model.mode.detail).font(.callout).foregroundStyle(.secondary)
                }
                Section("Languages") {
                    LanguageRow(title: model.mode == .online ? "You speak" : "Spoken in the room", stream: $model.micLang)
                    if model.mode == .online { LanguageRow(title: "Others speak", stream: $model.systemLang) }
                    Text("Choose only languages you expect. Fewer choices give better results.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .onChange(of: model.languageUnion) { Task { await model.refreshModels() } }
                Section("Audio") {
                    Toggle("Record my microphone", isOn: Binding(get: { model.micEnabled }, set: { model.setMicEnabled($0) }))
                    Picker("Microphone", selection: $model.preferredMicUID) {
                        Text("System default").tag("")
                        ForEach(model.inputDevices) { Text($0.name).tag($0.uid) }
                    }
                    .disabled(!model.micEnabled)
                    .onChange(of: model.preferredMicUID) { _, uid in UserDefaults.standard.set(uid, forKey: "preferredMicUID") }
                    if model.mode == .online {
                        LabeledContent("Record sound from") { appMenu }
                    }
                }
                Section("Speakers") {
                    Stepper(value: $model.expectedSpeakers, in: 0...12) {
                        LabeledContent("Number of people", value: model.expectedSpeakers == 0 ? "Automatic" : "\(model.expectedSpeakers), including you")
                    }
                    LabeledContent("Your voice") {
                        HStack {
                            if model.profiles.contains(where: \.isMe) { Label("Enrolled", systemImage: "checkmark").foregroundStyle(.secondary) }
                            Button(model.profiles.contains(where: \.isMe) ? "Record Again" : "Enroll…") { Task { await model.enrollMe() } }
                                .disabled(model.busy || !model.modelsReady)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(model.busy)
            Divider()
            HStack {
                if !model.modelsReady {
                    if model.modelMessage.hasPrefix("Model setup failed") {
                        Text(model.modelMessage).foregroundStyle(.red).lineLimit(2)
                        Button("Try Again") { Task { await model.refreshModels() } }
                    } else {
                        ProgressView(value: model.modelProgress).frame(width: 120)
                        Text(model.modelMessage).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button { Task { await model.start() } } label: {
                    Label("Start Recording", systemImage: "record.circle").padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .keyboardShortcut("r")
                .disabled(!model.modelsReady || model.busy)
            }
            .padding(16)
        }
        .onAppear {
            model.refreshInputs()
            model.refreshProcesses()
        }
    }

    private var appMenu: some View {
        Menu(model.tapBundleIDs.isEmpty ? "All apps" : "\(model.tapBundleIDs.count) selected") {
            Button("All apps") { model.tapBundleIDs = [] }
            Divider()
            ForEach(apps, id: \.bundleID) { app in
                Toggle(app.name, isOn: Binding(
                    get: { model.tapBundleIDs.contains(app.bundleID) },
                    set: { on in if on { model.tapBundleIDs.insert(app.bundleID) } else { model.tapBundleIDs.remove(app.bundleID) } }
                ))
            }
            Divider()
            Button("Refresh List") { model.refreshProcesses() }
        }
        .fixedSize()
    }

    private var apps: [AudioProcessInfo] {
        var seen = Set<String>()
        return model.availableProcesses.filter { !$0.bundleID.isEmpty && seen.insert($0.bundleID).inserted }
    }
}

struct LanguageRow: View {
    var title: String
    @Binding var stream: StreamLanguages
    @State private var open = false
    @State private var search = ""

    var body: some View {
        LabeledContent(title) {
            Button { open = true } label: {
                Text(stream.languages.map(ModelCatalog.displayName).joined(separator: ", ")).lineLimit(1)
            }
            .popover(isPresented: $open, arrowEdge: .bottom) { picker }
        }
    }

    private var picker: some View {
        VStack(spacing: 0) {
            TextField("Search languages", text: $search).textFieldStyle(.roundedBorder).padding(10)
            List(matches) { lang in
                Toggle(lang.name, isOn: Binding(
                    get: { stream.languages.contains(lang.code) },
                    set: { on in
                        if on { stream.languages.append(lang.code) }
                        // At least one language must stay chosen.
                        else if stream.languages.count > 1 { stream.languages.removeAll { $0 == lang.code } }
                        stream.autoDetect = stream.languages.count > 1
                    }
                ))
            }
        }
        .frame(width: 260, height: 360)
    }

    private var matches: [LanguageOption] {
        let found = search.isEmpty ? ModelCatalog.languages : ModelCatalog.languages.filter { $0.name.localizedCaseInsensitiveContains(search) }
        return found.sorted { $0.name < $1.name }
    }
}

// MARK: - Recording

struct RecordingView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var meter: RecordingMeter

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Label(clock(Float(meter.elapsed)), systemImage: "record.circle.fill")
                    .font(.title2.monospacedDigit()).foregroundStyle(.red)
                Spacer()
                if model.mode == .online {
                    Button(model.micEnabled ? "Turn Mic Off" : "Turn Mic On") { model.setMicEnabled(!model.micEnabled) }
                        .help("Only affects this recording. You stay unmuted in the call.")
                }
                Button { Task { await model.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(model.processing != nil)
            }
            .padding(16)
            VStack(spacing: 8) {
                LiveWaveform(name: model.micEnabled ? "Mic" : "Mic off", symbol: model.micEnabled ? "mic.fill" : "mic.slash.fill", peaks: meter.micPeaks, tint: .red)
                if model.mode == .online { LiveWaveform(name: "System", symbol: "speaker.wave.2.fill", peaks: meter.systemPeaks, tint: .blue) }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
            if model.mode == .online && !model.micEnabled {
                Label("Recording sound from \(model.tapBundleIDs.isEmpty ? "your Mac" : "the selected apps"). Your voice is not recorded while the mic is off.", systemImage: "speaker.wave.2.fill")
                    .font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
            }
            if model.suggestedMode == .inPerson {
                Text("Everyone in the same room? Use In-person next time so each voice gets its own label.")
                    .font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
            }
            Divider()
            LiveTranscript(lines: model.liveLines, systemOnly: model.mode == .online && !model.micEnabled)
        }
    }
}

struct LiveTranscript: View {
    var lines: [TranscriptLine]
    var systemOnly: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(line.speaker) · \(clock(line.start))").font(.caption).foregroundStyle(.secondary)
                            Text(line.text).font(.system(size: 14)).textSelection(.enabled)
                        }
                        .id(i)
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .overlay {
                if lines.isEmpty { ContentUnavailableView(systemOnly ? "Listening to System Audio…" : "Listening…", systemImage: "waveform", description: Text("Text appears once speech is recognized. A more accurate transcript is made after you stop.")) }
            }
            .onChange(of: lines.last) { if !lines.isEmpty { proxy.scrollTo(lines.count - 1, anchor: .bottom) } }
        }
    }
}

// MARK: - Editor

struct EditorView: View {
    @EnvironmentObject var model: AppModel
    var meeting: MeetingRecord
    @ObservedObject var playback: PlaybackController
    @AppStorage("showInspector") private var inspector = true

    var body: some View {
        VStack(spacing: 0) {
            if let text = model.processing {
                HStack {
                    ProgressView(value: model.processingProgress).frame(width: 160)
                    Text(text).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
            }
            transcript
            Divider()
            playbackBar
        }
        .inspector(isPresented: $inspector) {
            InspectorView(meeting: meeting).inspectorColumnWidth(min: 220, ideal: 260, max: 340)
        }
        .toolbar {
            ToolbarItemGroup(placement: .secondaryAction) {
                Menu {
                    ForEach(HighlightKind.allCases) { kind in
                        Button { model.addHighlight(kind: kind) } label: { Label(kind.title, systemImage: kind.symbol) }
                    }
                } label: { Label("Highlight", systemImage: "highlighter") }
                    .help("Select words in the transcript, then choose a highlight")
                    .disabled(!hasSelection)
                Button { model.saveAs() } label: { Label("Export", systemImage: "square.and.arrow.up") }.help("Export transcript")
                Button { model.showRetranscribe = true } label: { Label("Re-transcribe", systemImage: "arrow.clockwise") }
                    .help("Transcribe again with other languages or speaker count")
                    .disabled(model.busy)
                Button { inspector.toggle() } label: { Label("Details", systemImage: "sidebar.right") }.help("Show or hide details")
            }
        }
    }

    private var hasSelection: Bool {
        guard let sel = model.selectedTextRange else { return false }
        return sel.1 < sel.2 && !model.busy
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    TextField("Title", text: Binding(get: { meeting.title }, set: { model.renameMeeting($0) }))
                        .textFieldStyle(.plain).font(.title.bold())
                    Text("\(meeting.createdAt.formatted(date: .long, time: .shortened)) · \(clock(meeting.duration))\(model.isDirty ? " · Edited" : "")")
                        .foregroundStyle(.secondary).padding(.bottom, 12)
                    ForEach(meeting.lines) { line in
                        LineRow(line: line, meeting: meeting, playing: playback.followSegmentID == line.id, selected: model.selectedLineID == line.id)
                            .id(line.id)
                    }
                    if meeting.lines.isEmpty && model.processing == nil {
                        ContentUnavailableView {
                            Label("No Speech Recognized", systemImage: "text.badge.xmark")
                        } description: {
                            Text("Play the audio to check it. If you can hear speech, transcribe again with only the languages spoken.")
                        } actions: {
                            Button("Re-transcribe…") { model.showRetranscribe = true }
                        }
                    }
                }
                .frame(maxWidth: 780, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
                .disabled(model.processing != nil)
            }
            .onChange(of: playback.followSegmentID) { _, id in
                if playback.isPlaying, let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
            }
            .onChange(of: model.selectedLineID) { _, id in
                // Clicking into a visible line must not move it; jumping from elsewhere should.
                if let id, model.scrollToSelection { model.scrollToSelection = false; proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var playbackBar: some View {
        HStack(spacing: 12) {
            Button { playback.replayBackFive() } label: { Image(systemName: "gobackward.5") }.help("Back 5 seconds").accessibilityLabel("Back 5 seconds")
            Button { playback.toggle() } label: { Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 18) }
                .help(playback.isPlaying ? "Pause" : "Play").accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            Text(clock(playback.currentTime)).monospacedDigit().foregroundStyle(.secondary)
            SeekWaveform(playback: playback)
            Text(clock(playback.duration)).monospacedDigit().foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(!playback.hasAudio)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct LineRow: View {
    @EnvironmentObject var model: AppModel
    var line: TranscriptLine
    var meeting: MeetingRecord
    var playing: Bool
    var selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Menu(meeting.displaySpeaker(line.speaker)) {
                    ForEach(meeting.speakers, id: \.self) { speaker in Button(meeting.displaySpeaker(speaker)) { model.assignSpeaker(line.id, speaker) } }
                    Divider()
                    Button("New Speaker") { model.assignSpeaker(line.id, newSpeaker) }
                }
                .menuStyle(.borderlessButton).fixedSize().fontWeight(.semibold)
                Button(clock(line.start)) {
                    model.selectedLineID = line.id
                    model.playback.seek(line.start)
                    model.playback.play()
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).monospacedDigit().help("Play from here")
                if line.needsReview && !line.language.isEmpty {
                    Label("Check", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                        .help("The language was uncertain or the sentence was cut off")
                }
                Spacer()
                actions
            }
            TranscriptTextView(
                text: line.text,
                highlights: meeting.highlights.filter { $0.lineID == line.id },
                editable: !model.busy,
                onChange: { model.updateLineText(line.id, $0) },
                onSelect: { model.selectedTextRange = (line.id, $0, $1) },
                onFocus: { model.selectedLineID = line.id },
                onEnd: { model.finishedEditing(line.id) }
            )
        }
        .padding(10)
        .background(playing ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor.opacity(0.5) : .clear))
    }

    private var newSpeaker: String {
        var n = 1
        while meeting.speakers.contains("Speaker \(n)") { n += 1 }
        return "Speaker \(n)"
    }

    private var actions: some View {
        Menu {
            Button("Split at Cursor") {
                model.selectedLineID = line.id
                if let sel = model.selectedTextRange, sel.0 == line.id { model.splitSelected(at: sel.1) }
            }
            .disabled(model.selectedTextRange?.0 != line.id)
            Button("Merge with Next") { model.selectedLineID = line.id; model.mergeWithNext() }
                .disabled(meeting.lines.last?.id == line.id)
            Divider()
            Menu("Transcribe Again In") {
                ForEach(languages, id: \.self) { code in
                    Button(ModelCatalog.displayName(code)) { Task { await model.retranscribeSegment(line.id, language: code) } }
                }
            }
            Menu("Adjust Timing") {
                Button("Start 0.2 s Earlier") { nudge(-0.2, 0) }
                Button("Start 0.2 s Later") { nudge(0.2, 0) }
                Button("End 0.2 s Earlier") { nudge(0, -0.2) }
                Button("End 0.2 s Later") { nudge(0, 0.2) }
            }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Line actions")
    }

    private var languages: [String] {
        Array(Set(meeting.languages + [line.language])).filter { !$0.isEmpty }.sorted()
    }

    private func nudge(_ start: Float, _ end: Float) {
        model.selectedLineID = line.id
        model.nudgeTimestamps(startDelta: start, endDelta: end)
    }
}

struct InspectorView: View {
    @EnvironmentObject var model: AppModel
    var meeting: MeetingRecord

    var body: some View {
        Form {
            Section("Speakers") {
                ForEach(meeting.speakers, id: \.self) { speaker in SpeakerField(speaker: speaker, name: meeting.displaySpeaker(speaker)) }
            }
            Section("Highlights") {
                TextField("Note for the next highlight", text: $model.highlightNote)
                if meeting.highlights.isEmpty {
                    Text("Select words in the transcript, then choose Highlight.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(meeting.highlights) { h in
                    Button { model.jumpToHighlight(h) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(h.kind.title, systemImage: h.kind.symbol).font(.caption).foregroundStyle(.secondary)
                            Text(h.snippet).lineLimit(3)
                            if !h.note.isEmpty { Text(h.note).font(.callout).foregroundStyle(.secondary) }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Remove Highlight") { model.removeHighlight(h.id) } }
                }
            }
            Section("Audio") {
                Button("Show Files in Finder") { model.revealAudio() }
                Button("Export Audio…") { model.exportAudio() }
            }
        }
        .formStyle(.grouped)
        .disabled(model.busy)
    }
}

/// Commits a rename once, on Return or when focus leaves, instead of once per keystroke.
struct SpeakerField: View {
    @EnvironmentObject var model: AppModel
    var speaker: String
    var name: String
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(speaker, text: $draft)
            .focused($focused)
            .onAppear { draft = name }
            .onChange(of: name) { draft = name }
            .onChange(of: focused) { if !focused { commit() } }
            .onSubmit(commit)
    }

    private func commit() {
        let clean = draft.trimmingCharacters(in: .whitespaces)
        if clean.isEmpty { draft = name } else if clean != name { model.renameSpeaker(from: speaker, to: clean) }
    }
}

// MARK: - Sheets

struct FindReplaceSheet: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            TextField("Find", text: $model.findText)
            TextField("Replace with", text: $model.replaceText)
            Toggle("Match case", isOn: $model.findCase)
            Toggle("Whole words only", isOn: $model.findWholeWord)
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel") { model.showFind = false }.keyboardShortcut(.cancelAction)
                Button("Replace All") { model.applyFindReplace(); model.showFind = false }
                    .keyboardShortcut(.defaultAction).disabled(model.findText.isEmpty)
            }
            .padding(16)
        }
    }
}

struct RetranscribeSheet: View {
    @EnvironmentObject var model: AppModel
    var meeting: MeetingRecord
    @State private var mic: StreamLanguages
    @State private var system: StreamLanguages
    @State private var speakers: Int

    init(meeting: MeetingRecord) {
        self.meeting = meeting
        _mic = State(initialValue: meeting.micLanguages)
        _system = State(initialValue: meeting.systemLanguages)
        _speakers = State(initialValue: meeting.expectedSpeakers ?? 0)
    }

    var body: some View {
        Form {
            Section {
                LanguageRow(title: meeting.mode == .online ? "You speak" : "Spoken in the room", stream: $mic)
                if meeting.mode == .online { LanguageRow(title: "Others speak", stream: $system) }
                Stepper(value: $speakers, in: 0...12) {
                    LabeledContent("Number of people", value: speakers == 0 ? "Automatic" : "\(speakers), including you")
                }
            } footer: {
                Text("This replaces the transcript, including your edits and highlights. You can undo it until you open another meeting.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel") { model.showRetranscribe = false }.keyboardShortcut(.cancelAction)
                Button("Re-transcribe") {
                    model.showRetranscribe = false
                    Task { await model.retranscribeSelected(mic: mic, system: system, speakers: speakers) }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            Section("Storage") {
                folderRow("Meetings folder", path: $model.storageFolder, fallback: "Documents/MeetingTranscriber")
                folderRow("Also save Markdown to", path: $model.autoSaveFolder, fallback: "Off")
                Toggle("Keep a smaller AAC copy of the audio", isOn: $model.audioFormatM4A)
                Stepper(value: $model.autoDeleteDays, in: 0...365) {
                    LabeledContent("Delete audio after", value: model.autoDeleteDays == 0 ? "Never" : "\(model.autoDeleteDays) days")
                }
            }
            Section("Remembered corrections") {
                if model.corrections.isEmpty { Text("Fix a word in a transcript to add one.").foregroundStyle(.secondary) }
                ForEach(model.corrections) { rule in
                    LabeledContent("\(rule.from) → \(rule.to)") { Button("Remove") { model.removeCorrection(rule.id) } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 420)
        .onChange(of: [model.storageFolder, model.autoSaveFolder, "\(model.audioFormatM4A)", "\(model.autoDeleteDays)"]) { model.persistSettings() }
    }

    private func folderRow(_ title: String, path: Binding<String>, fallback: String) -> some View {
        LabeledContent(title) {
            HStack {
                Text(path.wrappedValue.isEmpty ? fallback : (path.wrappedValue as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
                }
                if !path.wrappedValue.isEmpty { Button("Reset") { path.wrappedValue = "" } }
            }
            .disabled(model.busy)
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if model.isRecording {
            Button("Stop Recording") { Task { await model.stop() } }.disabled(model.processing != nil)
        } else {
            Button("Start Recording") { Task { await model.start(); if model.errorMessage != nil { show() } } }
                .disabled(model.busy || !model.modelsReady)
        }
        Button(model.micEnabled ? "Turn Microphone Off" : "Turn Microphone On") { model.setMicEnabled(!model.micEnabled) }
        Divider()
        Button("Show Window", action: show)
        Button("Quit") { NSApplication.shared.terminate(nil) }
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
