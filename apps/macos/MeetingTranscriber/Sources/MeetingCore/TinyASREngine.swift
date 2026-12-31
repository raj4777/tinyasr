import CTinyASR
import Foundation

public final class TinyASREngine: @unchecked Sendable {
    private var lid: OpaquePointer?
    private var vadBytes: Data = Data()
    private var paraBytes: Data = Data()
    private var models: [String: OpaquePointer] = [:]
    private let lock = NSLock()
    public let store: ModelStore
    public let threads: UInt32

    public init(store: ModelStore, threads: UInt32 = 4) {
        self.store = store
        self.threads = max(1, threads)
    }

    deinit {
        for (_, m) in models { tinyasr_free(m) }
        if let lid { tinylid_free(lid) }
    }

    public func loadShared() throws {
        lock.lock(); defer { lock.unlock() }
        if lid != nil { return }
        let lidData = try Data(contentsOf: store.localURL("tinylid.bin"))
        let vad = try Data(contentsOf: store.localURL("silero_vad.onnx"))
        vadBytes = vad
        if FileManager.default.fileExists(atPath: store.localURL("tinypar.tpar").path) {
            paraBytes = try Data(contentsOf: store.localURL("tinypar.tpar"))
        }
        lid = lidData.withUnsafeBytes { raw in
            tinylid_load(raw.bindMemory(to: UInt8.self).baseAddress, lidData.count)
        }
        guard lid != nil else { throw EngineError.load("tinylid.bin") }
        _ = vad.withUnsafeBytes { raw in
            tinylid_set_vad(lid, raw.bindMemory(to: UInt8.self).baseAddress, vad.count)
        }
        tinylid_set_threads(lid, threads)
    }

    public func loadModel(file: String) throws -> OpaquePointer {
        lock.lock(); defer { lock.unlock() }
        if let m = models[file] { return m }
        let asrPath = store.localURL(file).path
        let vadPath = store.localURL("silero_vad.onnx").path
        var err = [CChar](repeating: 0, count: 512)
        let loaded: OpaquePointer? = asrPath.withCString { asr in
            vadPath.withCString { vad in
                tinyasr_load_file(asr, vad, &err, 512)
            }
        }
        guard let loaded else {
            throw EngineError.load("\(file): \(String(cString: err))")
        }
        tinyasr_set_threads(loaded, threads)
        if !paraBytes.isEmpty {
            let paraPath = store.localURL("tinypar.tpar").path
            _ = paraPath.withCString { tinyasr_set_para_file(loaded, $0, &err, 512) }
        }
        models[file] = loaded
        return loaded
    }

    public func detectLanguage(audio: [Float], candidates: [String]) -> (String, Float)? {
        lock.lock(); defer { lock.unlock() }
        guard let lid, !audio.isEmpty else { return nil }
        var lang = [CChar](repeating: 0, count: 32)
        var p: Float = 0
        let list = candidates.joined(separator: ",")
        let rc: Int32 = audio.withUnsafeBufferPointer { buf in
            list.withCString { cands in
                tinylid_detect(lid, buf.baseAddress, buf.count, cands, &lang, 32, &p)
            }
        }
        guard rc == 1 else { return nil }
        return (String(cString: lang), p)
    }

    /// Probability of each candidate for this audio, or nil when it holds no speech.
    /// Asking tinylid_detect about one candidate at a time does not work: it folds close languages
    /// (Hindi, Marathi) into whichever one is listed. Restricting to the full list keeps them apart.
    public func languageScores(audio: [Float], candidates: [String]) -> [Float]? {
        lock.lock(); defer { lock.unlock() }
        guard let lid, !audio.isEmpty else { return nil }
        var speech = [Float](repeating: 0, count: audio.count)
        let heard = Int(tinylid_speech(lid, audio, audio.count, &speech))
        guard heard >= 16_000 / 2 else { return nil }
        let classes = Int(tinylid_num_languages(lid))
        var probs = [Float](repeating: 0, count: classes)
        guard tinylid_predict_parallel(lid, speech, heard, 16_000, 1, &probs) == 0 else { return nil }
        var limited = [Float](repeating: 0, count: classes)
        guard tinylid_restrict(lid, probs, candidates.joined(separator: ","), &limited) == 0 else { return nil }
        func base(_ code: String) -> Substring { code.split(separator: "-").first ?? "" }
        let names = (0..<classes).map { tinylid_language(lid, UInt32($0)).map { String(cString: $0) } ?? "" }
        return candidates.map { code in
            if let exact = names.firstIndex(of: code) { return limited[exact] }
            return names.indices.reduce(0) { base(names[$1]) == base(code) ? $0 + limited[$1] : $0 }
        }
    }

    public func transcribeFile(pcm: [Float], language: String, progress: ((Float) -> Void)? = nil) throws -> [ASRWord] {
        guard let opt = ModelCatalog.option(for: language) else { throw EngineError.language(language) }
        let model = try loadModel(file: opt.modelFile)
        var err = [CChar](repeating: 0, count: 512)
        let file: OpaquePointer? = opt.asrCode.withCString { lang in
            tinyasr_file_new(model, lang, 4, &err, 512)
        }
        guard let file else { throw EngineError.session(String(cString: err)) }
        defer { tinyasr_file_free(file) }

        var words: [ASRWord] = []
        let chunk = 16_000
        var i = 0
        while i < pcm.count {
            let n = min(chunk, pcm.count - i)
            pcm.withUnsafeBufferPointer { buf in
                tinyasr_file_push(file, buf.baseAddress!.advanced(by: i), n)
            }
            drain(file, into: &words)
            progress?(tinyasr_file_progress(file))
            i += n
        }
        tinyasr_file_finish(file)
        drain(file, into: &words)
        progress?(1)
        return words
    }

    public func makeSession(language: String) throws -> LiveSession {
        guard let opt = ModelCatalog.option(for: language) else { throw EngineError.language(language) }
        let model = try loadModel(file: opt.modelFile)
        return try LiveSession(models: model, language: opt.asrCode)
    }

    private func drain(_ file: OpaquePointer, into words: inout [ASRWord]) {
        while let ptr = tinyasr_file_next(file) {
            words.append(contentsOf: JSONBits.words(from: String(cString: ptr)))
        }
    }
}

public final class LiveSession {
    private var session: OpaquePointer?
    public let language: String

    init(models: OpaquePointer, language: String) throws {
        var err = [CChar](repeating: 0, count: 512)
        session = language.withCString { lang in
            tinyasr_session_new(models, lang, nil, 4, 0, &err, 512)
        }
        guard session != nil else { throw EngineError.session(String(cString: err)) }
        self.language = language
    }

    deinit { tinyasr_session_free(session) }

    public func push(_ pcm: [Float]) -> LiveEvents {
        guard let session else { return LiveEvents() }
        let json: String = pcm.withUnsafeBufferPointer { buf in
            guard let p = tinyasr_session_push(session, buf.baseAddress, buf.count) else { return "[]" }
            return String(cString: p)
        }
        return LiveEvents.parse(json)
    }

    public func finish() -> LiveEvents {
        guard let session, let p = tinyasr_session_finish(session) else { return LiveEvents() }
        return LiveEvents.parse(String(cString: p))
    }
}

public struct LiveEvents {
    public var committed: [ASRWord] = []
    public var replaced: [ASRWord]?
    public var partial: [ASRWord] = []

    static func parse(_ json: String) -> LiveEvents {
        var ev = LiveEvents()
        for item in JSONBits.events(from: json) {
            let type = item["type"] as? String
            switch type {
            case "commit":
                ev.committed.append(contentsOf: JSONBits.words(from: item["words"]))
            case "replace":
                ev.replaced = JSONBits.words(from: item["words"])
            case "partial":
                ev.partial = JSONBits.words(from: item["open"]) + JSONBits.words(from: item["tail"])
            default:
                break
            }
        }
        return ev
    }
}

public enum EngineError: Error, LocalizedError {
    case load(String)
    case language(String)
    case session(String)

    public var errorDescription: String? {
        switch self {
        case .load(let s): return "Model load failed: \(s)"
        case .language(let s): return "Unsupported language \(s)"
        case .session(let s): return "Recognizer error: \(s)"
        }
    }
}
