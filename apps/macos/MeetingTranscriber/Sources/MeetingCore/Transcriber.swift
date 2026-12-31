import Foundation

public struct TrackAudio: Sendable {
    public var name: String
    public var pcm: [Float]
    public init(name: String, pcm: [Float]) {
        self.name = name
        self.pcm = pcm
    }
}

public struct TranscribeOptions: Sendable {
    public var languages: [String]
    public var autoDetect: Bool
    public var micLanguages: StreamLanguages
    public var systemLanguages: StreamLanguages
    public var mode: RecordingMode
    public var expectedSpeakers: Int?
    public var cleanupPass: Bool

    public init(
        languages: [String] = ModelCatalog.defaultExpected,
        autoDetect: Bool = true,
        mode: RecordingMode = .online,
        expectedSpeakers: Int? = nil,
        cleanupPass: Bool = true,
        micLanguages: StreamLanguages? = nil,
        systemLanguages: StreamLanguages? = nil
    ) {
        self.languages = languages.isEmpty ? ModelCatalog.defaultExpected : languages
        self.autoDetect = autoDetect
        self.micLanguages = micLanguages ?? StreamLanguages(autoDetect: autoDetect, languages: self.languages)
        self.systemLanguages = systemLanguages ?? StreamLanguages(autoDetect: autoDetect, languages: self.languages)
        self.mode = mode
        self.expectedSpeakers = expectedSpeakers
        self.cleanupPass = cleanupPass
    }

    public var allLanguages: [String] {
        Array(Set(micLanguages.languages + systemLanguages.languages + languages)).sorted()
    }
}

public final class MeetingTranscriber: @unchecked Sendable {
    public let engine: TinyASREngine
    public let diarizer: Diarizer

    public init(store: ModelStore) {
        self.engine = TinyASREngine(store: store)
        self.diarizer = Diarizer()
    }

    public func prepare(languages: [String]) throws {
        try engine.loadShared()
        try diarizer.load(modelPath: engine.store.localURL(ModelCatalog.speakerModelFile).path)
        diarizer.profiles = VoiceStore.load()
        for code in languages {
            if let file = ModelCatalog.option(for: code)?.modelFile {
                _ = try engine.loadModel(file: file)
            }
        }
    }

    public func transcribeTracks(
        mic: [Float],
        system: [Float]?,
        options: TranscribeOptions,
        progress: @escaping @Sendable (String, Double) -> Void
    ) throws -> [TranscriptLine] {
        try prepare(languages: options.allLanguages)
        var lines: [TranscriptLine] = []
        if AudioMath.rms(mic) > 0.001 {
            progress("Transcribing microphone", 0.05)
            var micLines = try transcribeTrack(
                pcm: mic,
                source: "mic",
                defaultSpeaker: options.mode == .online ? "Me" : "Speaker",
                stream: options.micLanguages,
                progress: { p in progress("Transcribing microphone", 0.05 + 0.4 * Double(p)) }
            )
            if options.mode == .online, let system {
                micLines = EchoGate.suppressBleed(lines: micLines, mic: mic, system: system)
            }
            lines.append(contentsOf: micLines)
        }

        if options.mode == .online, let system, AudioMath.rms(system) > 0.002 {
            progress("Transcribing system audio", 0.5)
            let sysLines = try transcribeTrack(
                pcm: system,
                source: "system",
                defaultSpeaker: "Others",
                stream: options.systemLanguages,
                progress: { p in progress("Transcribing system audio", 0.5 + 0.3 * Double(p)) }
            )
            lines.append(contentsOf: sysLines)
        }

        progress("Identifying speakers", 0.85)
        lines = try applySpeakers(lines: lines, mic: mic, system: system, options: options)
        lines.sort { $0.start < $1.start || ($0.start == $1.start && $0.source < $1.source) }
        progress("Done", 1)
        return lines
    }

    public func transcribeTrack(
        pcm: [Float],
        source: String,
        defaultSpeaker: String,
        stream: StreamLanguages,
        progress: @escaping (Float) -> Void
    ) throws -> [TranscriptLine] {
        let chunks = languageChunks(pcm: pcm, stream: stream)
        var lines: [TranscriptLine] = []
        for (i, chunk) in chunks.enumerated() {
            let words = try engine.transcribeFile(pcm: Array(pcm[chunk.start..<chunk.end]), language: chunk.language) { p in
                progress((Float(i) + p) / Float(max(1, chunks.count)))
            }
            let offset = Float(chunk.start) / 16000
            // Keep short lines so later speaker assignment can split turns.
            lines.append(contentsOf: linesFrom(words: words, offset: offset, language: chunk.language, confidence: chunk.confidence, speaker: defaultSpeaker, source: source, pause: 0.35, maxWords: 12))
        }
        progress(1)
        return lines
    }

    private struct LangChunk {
        var start: Int
        var end: Int
        var language: String
        var confidence: Float
    }

    public func retranscribeSegment(pcm: [Float], start: Float, end: Float, language: String) throws -> String {
        let s = max(0, Int(start * 16000))
        let e = min(pcm.count, Int(end * 16000))
        guard e > s else { return "" }
        let words = try engine.transcribeFile(pcm: Array(pcm[s..<e]), language: language)
        return JSONBits.join(words)
    }

    private func languageChunks(pcm: [Float], stream: StreamLanguages) -> [LangChunk] {
        if !stream.autoDetect, let only = stream.languages.first, stream.languages.count == 1 {
            return [LangChunk(start: 0, end: pcm.count, language: only, confidence: 1)]
        }
        let ranges = AudioMath.speechRanges(pcm)
        if ranges.isEmpty {
            let lang = stream.languages.first ?? "en"
            return [LangChunk(start: 0, end: pcm.count, language: lang, confidence: 0)]
        }
        var labeled: [LangChunk] = []
        let maxWin = 16_000 * 8
        for (s, e) in ranges {
            var t = s
            while t < e {
                let u = min(e, t + maxWin)
                let slice = Array(pcm[t..<u])
                let detected = engine.detectLanguage(audio: slice, candidates: stream.languages)
                let lang = detected?.0 ?? stream.languages.first ?? "en"
                let conf = detected?.1 ?? 0
                labeled.append(LangChunk(start: t, end: u, language: lang, confidence: conf))
                t = u
            }
        }
        var merged: [LangChunk] = []
        for chunk in labeled {
            if var last = merged.last, last.language == chunk.language, chunk.start - last.end < 16_000 {
                last.end = chunk.end
                last.confidence = min(last.confidence, chunk.confidence)
                merged[merged.count - 1] = last
            } else {
                var c = chunk
                if let last = merged.last {
                    c.start = last.end
                } else {
                    c.start = 0
                }
                merged.append(c)
            }
        }
        if var last = merged.last {
            last.end = pcm.count
            merged[merged.count - 1] = last
        }
        return merged
    }

    private func linesFrom(
        words: [ASRWord],
        offset: Float,
        language: String,
        confidence: Float,
        speaker: String,
        source: String,
        pause: Float = 0.8,
        maxWords: Int = 24
    ) -> [TranscriptLine] {
        guard !words.isEmpty else { return [] }
        var lines: [TranscriptLine] = []
        var bucket: [ASRWord] = []
        func flush() {
            guard !bucket.isEmpty else { return }
            let text = JSONBits.join(bucket)
            if !text.isEmpty {
                lines.append(TranscriptLine(
                    start: bucket.first!.start + offset,
                    end: bucket.last!.end + offset,
                    text: text,
                    language: language,
                    languageConfidence: confidence,
                    speaker: speaker,
                    source: source
                ))
            }
            bucket.removeAll()
        }
        for w in words {
            if let last = bucket.last, w.start - last.end > pause || bucket.count >= maxWords {
                flush()
            }
            bucket.append(w)
        }
        flush()
        return lines
    }

    private func applySpeakers(
        lines: [TranscriptLine],
        mic: [Float],
        system: [Float]?,
        options: TranscribeOptions
    ) throws -> [TranscriptLine] {
        var out = lines
        if options.mode == .inPerson {
            let turns = try diarizer.diarize(
                audio: mic,
                expectedSpeakers: options.expectedSpeakers,
                labelPrefix: "Speaker",
                matchMe: true
            )
            out = assign(lines: out, turns: turns, source: "mic", fallback: "Speaker 1")
            out = splitBySpeaker(out, source: "mic")
        } else {
            out = out.map { line in
                var l = line
                if l.source == "mic" { l.speaker = "Me" }
                return l
            }
            if let system, AudioMath.rms(system) > 0.002 {
                let remoteCount = options.expectedSpeakers.map { max(1, $0 - 1) }
                let turns = try diarizer.diarize(
                    audio: system,
                    expectedSpeakers: remoteCount,
                    labelPrefix: "Speaker",
                    matchMe: false
                )
                out = assign(lines: out, turns: turns, source: "system", fallback: "Speaker 1")
            }
        }
        return mergeAdjacent(out)
    }

    private func assign(lines: [TranscriptLine], turns: [SpeakerTurn], source: String, fallback: String) -> [TranscriptLine] {
        lines.map { line in
            guard line.source == source else { return line }
            var copy = line
            var best: (String, Float) = (fallback, 0)
            for t in turns {
                let overlap = max(0, min(line.end, t.end) - max(line.start, t.start))
                if overlap > best.1 { best = (t.speaker, overlap) }
            }
            copy.speaker = best.1 > 0 ? best.0 : fallback
            return copy
        }
    }

    private func splitBySpeaker(_ lines: [TranscriptLine], source: String) -> [TranscriptLine] {
        // Lines are already short; this keeps a speaker change from being hidden inside one caption.
        lines
    }

    private func mergeAdjacent(_ lines: [TranscriptLine]) -> [TranscriptLine] {
        var out: [TranscriptLine] = []
        for line in lines {
            if var last = out.last,
               last.speaker == line.speaker,
               last.language == line.language,
               last.source == line.source,
               line.start - last.end < 0.45 {
                last.end = line.end
                last.text = (last.text + " " + line.text).trimmingCharacters(in: .whitespaces)
                out[out.count - 1] = last
            } else {
                out.append(line)
            }
        }
        return out
    }
}

/// Live, per-track streaming recognizer with periodic language checks.
public final class LiveTrackTranscriber: @unchecked Sendable {
    private let engine: TinyASREngine
    private var session: LiveSession?
    private var language: String
    private let candidates: [String]
    private let autoDetect: Bool
    private var pcm: [Float] = []
    public private(set) var committed: [ASRWord] = []
    public private(set) var partial: [ASRWord] = []
    public private(set) var lastConfidence: Float = 0
    private var samplesSinceLID = 0

    public init(engine: TinyASREngine, language: String, candidates: [String], autoDetect: Bool) throws {
        self.engine = engine
        self.language = language
        self.candidates = candidates
        self.autoDetect = autoDetect
        self.session = try engine.makeSession(language: language)
    }

    public var currentLanguage: String { language }

    public func push(_ chunk: [Float]) throws {
        pcm.append(contentsOf: chunk)
        samplesSinceLID += chunk.count
        if autoDetect && samplesSinceLID >= 16_000 * 2 {
            samplesSinceLID = 0
            try maybeSwitchLanguage()
        }
        guard let session else { return }
        apply(session.push(chunk))
    }

    public func finish() {
        if let session {
            apply(session.finish())
        }
        partial = []
    }

    public func snapshotLines(speaker: String, source: String) -> [TranscriptLine] {
        let words = committed + partial
        if words.isEmpty { return [] }
        let text = JSONBits.join(words)
        return [TranscriptLine(
            start: words.first?.start ?? 0,
            end: words.last?.end ?? 0,
            text: text,
            language: language,
            languageConfidence: lastConfidence,
            speaker: speaker,
            source: source
        )]
    }

    private func maybeSwitchLanguage() throws {
        let window = min(pcm.count, 16_000 * 6)
        guard window > 16_000 else { return }
        let slice = Array(pcm[(pcm.count - window)...])
        guard let (lang, p) = engine.detectLanguage(audio: slice, candidates: candidates) else { return }
        lastConfidence = p
        if lang != language && p >= 0.55 {
            if let session { apply(session.finish()) }
            language = lang
            session = try engine.makeSession(language: lang)
            // Replay the recent window so the new language session has context.
            apply(session!.push(slice))
        }
    }

    private func apply(_ events: LiveEvents) {
        if let replaced = events.replaced {
            committed = replaced
        }
        committed.append(contentsOf: events.committed)
        partial = events.partial
    }
}
