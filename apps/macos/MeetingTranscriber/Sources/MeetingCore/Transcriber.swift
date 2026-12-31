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
            let micLines = try transcribeTrack(
                pcm: mic,
                source: "mic",
                defaultSpeaker: options.mode == .online ? "Me" : "Speaker",
                stream: options.micLanguages,
                progress: { p in progress("Transcribing microphone", 0.05 + 0.4 * Double(p)) }
            )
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
            lines = EchoGate.suppressBleed(lines: lines, mic: mic, system: system)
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
            lines.append(contentsOf: Self.linesFrom(words: words, offset: offset, language: chunk.language, confidence: chunk.confidence(at:), speaker: defaultSpeaker, source: source, pause: 0.35, maxWords: 12))
        }
        progress(1)
        return lines
    }

    private struct LangChunk {
        var start: Int
        var end: Int
        var language: String
        /// Speech windows inside the chunk with the chosen language's share among the candidates.
        var windows: [(start: Int, end: Int, confidence: Float)]

        func confidence(at time: Float) -> Float {
            let t = Int(time * 16000)
            return windows.min { distance($0, t) < distance($1, t) }?.confidence ?? 1
        }

        private func distance(_ w: (start: Int, end: Int, confidence: Float), _ t: Int) -> Int {
            t < w.start ? w.start - t : max(0, t - w.end)
        }
    }

    public func retranscribeSegment(pcm: [Float], start: Float, end: Float, language: String) throws -> String {
        let s = max(0, Int(start * 16000))
        let e = min(pcm.count, Int(end * 16000))
        guard e > s else { return "" }
        let words = try engine.transcribeFile(pcm: Array(pcm[s..<e]), language: language)
        return JSONBits.join(words)
    }

    private func languageChunks(pcm: [Float], stream: StreamLanguages) -> [LangChunk] {
        if stream.languages.count == 1 {
            return [LangChunk(start: 0, end: pcm.count, language: stream.languages[0], windows: [])]
        }
        // Windows without speech (music, noise, silence) say nothing about the language: skip them.
        var windows: [(start: Int, end: Int, scores: [Float])] = []
        let maxWin = 16_000 * 8
        for (s, e) in AudioMath.speechRanges(pcm) {
            var t = s
            while t < e {
                let u = min(e, t + maxWin)
                if let scores = engine.languageScores(audio: Array(pcm[t..<u]), candidates: stream.languages) {
                    windows.append((t, u, scores))
                }
                t = u
            }
        }
        guard !windows.isEmpty else { return [] }

        let path = Self.smoothLanguages(windows.map { (Float($0.end - $0.start) / 16000, $0.scores) })
        var chunks: [LangChunk] = []
        for (w, k) in zip(windows, path) {
            let share = w.scores[k] / max(w.scores.reduce(0, +), 1e-6)
            let item = (start: w.start, end: w.end, confidence: share)
            // Long stretches without speech are cut out: decoding across them drops nearby words.
            let gap = chunks.last.map { w.start - $0.end } ?? w.start
            if let last = chunks.indices.last, chunks[last].language == stream.languages[k], gap <= Self.maxGap {
                chunks[last].windows.append(item)
                chunks[last].end = w.end
            } else {
                chunks.append(LangChunk(start: gap <= Self.maxGap ? w.start - gap : w.start - Self.edge, end: w.end, language: stream.languages[k], windows: [item]))
            }
        }
        for i in chunks.indices {
            let limit = i + 1 < chunks.count ? chunks[i + 1].start : pcm.count
            chunks[i].end = min(limit, chunks[i].end + Self.edge)
        }
        return chunks
    }

    private static let maxGap = 16_000 * 4
    private static let edge = 8_000

    /// Most likely language sequence (Viterbi). Switching costs evidence, so one unsure window
    /// cannot flip the language, while a clear change of speaker language still does.
    static func smoothLanguages(_ windows: [(seconds: Float, scores: [Float])], switchCost: Float = 1.5) -> [Int] {
        guard let n = windows.first?.scores.count else { return [] }
        var best = [Float](repeating: 0, count: n)
        var back: [[Int]] = []
        for w in windows {
            let weight = min(1, w.seconds / 3)
            let top = best.indices.max { best[$0] < best[$1] }!
            var from = [Int](repeating: 0, count: n)
            var next = best
            for k in 0..<n {
                let jump = best[top] - switchCost
                from[k] = best[k] >= jump ? k : top
                next[k] = max(best[k], jump) + weight * log(w.scores[k] + 0.02)
            }
            best = next
            back.append(from)
        }
        var k = best.indices.max { best[$0] < best[$1] }!
        var path = [Int](repeating: 0, count: windows.count)
        for i in windows.indices.reversed() {
            path[i] = k
            k = back[i][k]
        }
        return path
    }

    static func linesFrom(
        words: [ASRWord],
        offset: Float,
        language: String,
        confidence: (Float) -> Float,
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
                    languageConfidence: confidence(bucket.first!.start + offset),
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
                ranges: Self.ranges(of: out, source: "mic"),
                expectedSpeakers: options.expectedSpeakers,
                labelPrefix: "Speaker",
                matchMe: true
            )
            out = assign(lines: out, turns: turns, source: "mic", fallback: "Speaker 1")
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
                    ranges: Self.ranges(of: out, source: "system"),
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
            // Most overlap wins. A line too short to have its own voice sample takes the nearest turn.
            var best = fallback
            var score = -Float.greatestFiniteMagnitude
            for t in turns {
                let overlap = min(line.end, t.end) - max(line.start, t.start)
                if overlap > score {
                    score = overlap
                    best = t.speaker
                }
            }
            copy.speaker = best
            return copy
        }
    }

    /// Only audio that produced words is worth comparing voices on; music and noise are not.
    private static func ranges(of lines: [TranscriptLine], source: String) -> [(Int, Int)] {
        lines.filter { $0.source == source }.map { (Int($0.start * 16000), Int($0.end * 16000)) }
    }

    private func mergeAdjacent(_ lines: [TranscriptLine]) -> [TranscriptLine] {
        var out: [TranscriptLine] = []
        for line in lines {
            if var last = out.last,
               last.speaker == line.speaker,
               last.language == line.language,
               last.source == line.source,
               line.start - last.end < 0.45,
               line.end - last.start < 20 {
                last.languageConfidence = min(last.languageConfidence, line.languageConfidence)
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

/// Live, per-track streaming recognizer with periodic language checks. Not thread-safe:
/// use each instance from one queue.
public final class LiveTrackTranscriber: @unchecked Sendable {
    private let engine: TinyASREngine
    private let source: String
    private let speaker: String
    private var session: LiveSession?
    private var language: String
    private let candidates: [String]
    private let autoDetect: Bool
    /// Last few seconds only, for language checks and replay.
    private var recent: [Float] = []
    private var total = 0
    /// Where the current session began in the track.
    private var sessionStart: Float = 0
    /// Lines from earlier sessions (before a language switch).
    private var archived: [TranscriptLine] = []
    private var committed: [ASRWord] = []
    private var partial: [ASRWord] = []
    private var confidence: Float = 1
    private var samplesSinceLID = 0
    private var evidence: [Float]
    private static let window = 16_000 * 6

    public init(engine: TinyASREngine, language: String, candidates: [String], autoDetect: Bool, speaker: String, source: String) throws {
        self.engine = engine
        self.language = language
        self.candidates = candidates
        self.evidence = [Float](repeating: 0, count: candidates.count)
        self.autoDetect = autoDetect && candidates.count > 1
        self.speaker = speaker
        self.source = source
        self.session = try engine.makeSession(language: language)
    }

    public func push(_ chunk: [Float]) throws {
        recent.append(contentsOf: chunk)
        if recent.count > Self.window * 2 { recent.removeFirst(recent.count - Self.window) }
        total += chunk.count
        samplesSinceLID += chunk.count
        if let session { apply(session.push(chunk)) }
        if autoDetect && samplesSinceLID >= 16_000 * 2 {
            samplesSinceLID = 0
            try maybeSwitchLanguage()
        }
    }

    public func finish() {
        if let session { apply(session.finish()) }
        partial = []
    }

    public func lines() -> [TranscriptLine] {
        archived + sessionLines(committed + partial)
    }

    private func sessionLines(_ words: [ASRWord]) -> [TranscriptLine] {
        MeetingTranscriber.linesFrom(words: words, offset: sessionStart, language: language, confidence: { _ in self.confidence }, speaker: speaker, source: source)
    }

    private func maybeSwitchLanguage() throws {
        let slice = Array(recent.suffix(Self.window))
        guard slice.count > 16_000 * 2, let scores = engine.languageScores(audio: slice, candidates: candidates),
              let current = candidates.firstIndex(of: language) else { return }
        // Add up evidence for each other language over the current one. Scores over music are low
        // in absolute terms, so a fixed threshold would leave the wrong language on screen.
        // One window counts for at most 1.5, so a single odd one cannot switch the language.
        for k in scores.indices {
            evidence[k] = max(0, evidence[k] * 0.85 + min(1.5, log((scores[k] + 0.02) / (scores[current] + 0.02))))
        }
        confidence = scores[current] / max(scores.reduce(0, +), 1e-6)
        guard let best = evidence.indices.max(by: { evidence[$0] < evidence[$1] }), evidence[best] > 2.25 else { return }
        let found = candidates[best]
        evidence = [Float](repeating: 0, count: candidates.count)
        let next = try engine.makeSession(language: found)
        if let session { apply(session.finish()) }
        // The new session hears the recent audio again, so drop the old words for that stretch.
        let replayStart = Float(total - slice.count) / 16000
        archived += sessionLines(committed.filter { $0.end + sessionStart <= replayStart })
        committed = []
        partial = []
        language = found
        confidence = scores[best] / max(scores.reduce(0, +), 1e-6)
        sessionStart = replayStart
        session = next
        apply(next.push(slice))
    }

    private func apply(_ events: LiveEvents) {
        if let replaced = events.replaced { committed = replaced }
        committed.append(contentsOf: events.committed)
        partial = events.partial
    }
}
