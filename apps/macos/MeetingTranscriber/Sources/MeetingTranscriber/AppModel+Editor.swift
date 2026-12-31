import AppKit
import Foundation
import MeetingCore
import UniformTypeIdentifiers

extension AppModel {
    // MARK: - Export and open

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
        panel.begin { [weak self] resp in
            guard resp == .OK, let dir = panel.url else { return }
            let src = URL(fileURLWithPath: meeting.folder)
            for name in meeting.audioFiles {
                let from = src.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: from.path) {
                    do { try FileManager.default.copyItem(at: from, to: dir.appendingPathComponent(name)) }
                    catch { Task { @MainActor in self?.errorMessage = "Could not export \(name): \(error.localizedDescription)" } }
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

    /// Called on every keystroke; edits to one line in quick succession are one undo step.
    func updateLineText(_ id: UUID, _ text: String) {
        guard var meeting = selectedMeeting, let i = meeting.lines.firstIndex(where: { $0.id == id }), meeting.lines[i].text != text else { return }
        if typing?.id != id || Date().timeIntervalSince(typing?.last ?? .distantPast) > 2 {
            pushUndo()
        }
        if typing?.id != id { typing = (id, meeting.lines[i].text, Date()) } else { typing?.last = Date() }
        let old = Array(meeting.lines[i].text)
        let new = Array(text)
        // Keep highlights on the words they mark when text before or after them changes.
        let head = zip(old, new).prefix { $0 == $1 }.count
        let tail = zip(old.dropFirst(head).reversed(), new.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        let oldEnd = old.count - tail
        meeting.highlights = meeting.highlights.compactMap { h in
            guard h.lineID == id else { return h }
            var h = h
            if h.startOffset >= oldEnd {
                h.startOffset += new.count - old.count
                h.endOffset += new.count - old.count
            } else if h.endOffset > head {
                return nil
            }
            return h
        }
        meeting.lines[i].text = text
        selectedMeeting = meeting
        markDirty()
    }

    func finishedEditing(_ id: UUID) {
        guard let edit = typing, edit.id == id else { return }
        typing = nil
        if let line = selectedMeeting?.lines.first(where: { $0.id == id }) { offerCorrection(from: edit.original, to: line.text) }
    }

    func renameMeeting(_ title: String) {
        guard var meeting = selectedMeeting, meeting.title != title else { return }
        meeting.title = title
        selectedMeeting = meeting
        markDirty()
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
        guard processing == nil, let meeting = selectedMeeting, let transcriber, let line = meeting.lines.first(where: { $0.id == id }) else { return }
        processing = "Re-transcribing segment…"
        defer { processing = nil }
        do {
            try await ensureModels([language])
            let dir = URL(fileURLWithPath: meeting.folder)
            let names = line.source == "system" ? ["system.wav", "system.m4a"] : ["mic.wav", "mic.m4a"]
            let rules = corrections
            let text = try await Task.detached(priority: .userInitiated) {
                let pcm = try AudioImport.loadFirst(dir, names: names)
                let raw = try transcriber.retranscribeSegment(pcm: pcm, start: line.start, end: line.end, language: language)
                return VocabularyStore.apply(raw, rules: rules)
            }.value
            guard var now = selectedMeeting, now.id == meeting.id, let i = now.lines.firstIndex(where: { $0.id == id }) else { return }
            guard !text.isEmpty else {
                errorMessage = "No \(ModelCatalog.displayName(language)) speech was recognized in that segment. The text was left as it was."
                return
            }
            pushUndo()
            now.lines[i].text = text
            now.lines[i].language = language
            now.lines[i].languageConfidence = 1
            now.highlights.removeAll { $0.lineID == id }
            selectedMeeting = now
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
        // Merging keeps the first line's id, so its highlights stay valid.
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
        // Offsets no longer point at the marked words in lines that changed.
        let before = Dictionary(uniqueKeysWithValues: (selectedMeeting?.lines ?? []).map { ($0.id, $0.text) })
        let changed = Set(lines.filter { before[$0.id] != $0.text }.map(\.id))
        meeting.highlights.removeAll { changed.contains($0.lineID) }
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
        selectedTextRange = nil
        markDirty()
    }

    func removeHighlight(_ id: UUID) {
        guard var meeting = selectedMeeting else { return }
        pushUndo()
        meeting.highlights.removeAll { $0.id == id }
        selectedMeeting = meeting
        markDirty()
    }

    func removeCorrection(_ id: UUID) {
        corrections.removeAll { $0.id == id }
        try? VocabularyStore.save(corrections)
    }

    func jumpToHighlight(_ h: TranscriptHighlight) {
        scrollToSelection = true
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

    func follow(time: Float) {
        guard let meeting = selectedMeeting else { return }
        playback.followSegmentID = meeting.lines.first { time >= $0.start && time <= $0.end }?.id
    }

    func moveSegment(_ delta: Int) {
        guard let meeting = selectedMeeting, !meeting.lines.isEmpty else { return }
        let idx = meeting.lines.firstIndex { $0.id == selectedLineID } ?? 0
        let next = min(max(0, idx + delta), meeting.lines.count - 1)
        scrollToSelection = true
        selectedLineID = meeting.lines[next].id
        playback.seek(meeting.lines[next].start)
    }

    func pushUndo() {
        guard let meeting = selectedMeeting else { return }
        undoStack.append(currentSnapshot(meeting))
        redoStack.removeAll()
        if undoStack.count > 100 { undoStack.removeFirst() }
    }

    func currentSnapshot(_ meeting: MeetingRecord) -> EditorSnapshot {
        EditorSnapshot(lines: meeting.lines, speakerNames: meeting.speakerNames, highlights: meeting.highlights, title: meeting.title)
    }

    func offerCorrection(from old: String, to new: String) {
        // Only a clean one-word swap is worth remembering.
        func words(_ s: String) -> [String] {
            s.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
        }
        let a = words(old), b = words(new)
        guard a.count == b.count else { return }
        let changed = zip(a, b).filter { $0 != $1 }
        guard changed.count == 1, let (from, to) = changed.first, !from.isEmpty, !to.isEmpty else { return }
        pendingCorrection = (from, to)
    }

    func writeExport(_ meeting: MeetingRecord, to url: URL) {
        do {
            switch url.pathExtension.lowercased() {
            case "md": try TranscriptExport.markdown(meeting).write(to: url, atomically: true, encoding: .utf8)
            case "srt": try TranscriptExport.srt(meeting).write(to: url, atomically: true, encoding: .utf8)
            case "rtf": try TranscriptExport.rtf(meeting).write(to: url, atomically: true, encoding: .utf8)
            case "docx": try DocxExport.write(meeting, to: url)
            case "json": try MeetingStore.encoder.encode(meeting).write(to: url)
            default: try TranscriptExport.txt(meeting).write(to: url, atomically: true, encoding: .utf8)
            }
            status = "Exported \(url.lastPathComponent)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openURL(_ url: URL) {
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
}
