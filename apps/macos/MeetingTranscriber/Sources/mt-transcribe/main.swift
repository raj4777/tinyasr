import Foundation
import MeetingCore

struct Args {
    var audio: String?
    var system: String?
    var models: String?
    var repoModels: String?
    var langs: [String] = ModelCatalog.defaultExpected
    var auto = true
    var mode: RecordingMode = .inPerson
    var speakers: Int?
    var out: String?
    var enrollMe: String?
}

func parse() -> Args {
    var a = Args()
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let tok = it.next() {
        switch tok {
        case "--audio": a.audio = it.next()
        case "--system": a.system = it.next()
        case "--models": a.models = it.next()
        case "--repo-models": a.repoModels = it.next()
        case "--langs": a.langs = (it.next() ?? "").split(separator: ",").map(String.init)
        case "--no-auto": a.auto = false
        case "--mode":
            a.mode = (it.next() == "online") ? .online : .inPerson
        case "--speakers": a.speakers = Int(it.next() ?? "")
        case "--out": a.out = it.next()
        case "--enroll-me": a.enrollMe = it.next()
        case "--help":
            print("""
            mt-transcribe --audio file.wav [--system others.wav] [--langs en,hi,ru] [--mode online|in-person]
                          [--speakers N] [--models DIR] [--repo-models DIR] [--out transcript.json] [--enroll-me me.wav]
            """)
            exit(0)
        default:
            fputs("unknown arg \(tok)\n", stderr)
        }
    }
    return a
}

let args = parse()
guard let audioPath = args.audio else {
    fputs("need --audio\n", stderr)
    exit(2)
}

let modelsDir = URL(fileURLWithPath: args.models ?? AppPaths.modelsDir.path)
let repo = args.repoModels.map { URL(fileURLWithPath: $0) }
let store = ModelStore(directory: modelsDir, repoModels: repo)

let sem = DispatchSemaphore(value: 0)
var exitCode: Int32 = 0
Task {
    do {
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try await store.ensure(languages: args.langs) { msg, p in
            fputs(String(format: "[models] %@ %.0f%%\n", msg, p * 100), stderr)
        }
        let tx = MeetingTranscriber(store: store)
        try tx.prepare(languages: args.langs)
        if let me = args.enrollMe {
            let pcm = try WAV.readMono16k(URL(fileURLWithPath: me))
            let emb = try tx.diarizer.embed(audio: pcm)
            var profiles = VoiceStore.load()
            profiles.removeAll { $0.isMe }
            profiles.append(VoiceProfile(id: "me", name: "Me", embedding: emb, isMe: true))
            try VoiceStore.save(profiles)
            tx.diarizer.profiles = profiles
            fputs("enrolled Me from \(me)\n", stderr)
        }
        let mic = try WAV.readMono16k(URL(fileURLWithPath: audioPath))
        let system = try args.system.map { try WAV.readMono16k(URL(fileURLWithPath: $0)) }
        let options = TranscribeOptions(languages: args.langs, autoDetect: args.auto, mode: args.mode, expectedSpeakers: args.speakers)
        let t0 = Date()
        let lines = try tx.transcribeTracks(mic: mic, system: system, options: options) { msg, p in
            fputs(String(format: "[%@] %.0f%%\n", msg, p * 100), stderr)
        }
        let elapsed = Date().timeIntervalSince(t0)
        let meeting = MeetingRecord(
            id: UUID().uuidString,
            title: URL(fileURLWithPath: audioPath).deletingPathExtension().lastPathComponent,
            createdAt: Date(),
            mode: args.mode,
            languages: args.langs,
            expectedSpeakers: args.speakers,
            duration: Float(mic.count) / 16000,
            lines: lines,
            folder: args.out ?? ""
        )
        print(TranscriptExport.txt(meeting), terminator: "")
        fputs(String(format: "elapsed %.2fs  audio %.2fs  rtf %.3f\n", elapsed, meeting.duration, elapsed / Double(max(meeting.duration, 0.01))), stderr)
        if let out = args.out {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(meeting).write(to: URL(fileURLWithPath: out))
        }
    } catch {
        fputs("error: \(error)\n", stderr)
        exitCode = 1
    }
    sem.signal()
}
sem.wait()
exit(exitCode)
