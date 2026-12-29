import Foundation

public struct LanguageOption: Hashable, Identifiable, Sendable {
    public var id: String { code }
    public let code: String
    public let name: String
    public let modelFile: String
    public let asrCode: String
}

public enum ModelCatalog {
    public static let huggingFaceBase = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"
    public static let githubFallbackBase = "https://github.com/raj4777/tinyasr/raw/main/models"
    public static let speakerModelURL = "https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM/resolve/main/voxceleb_resnet34_LM.onnx"
    public static let speakerModelFile = "voxceleb_resnet34_LM.onnx"

    public static let sharedFiles = ["tinylid.bin", "silero_vad.onnx", "tinypar.tpar"]

    public static let defaultExpected = ["en", "hi", "ru"]

    public static let languages: [LanguageOption] = [
        .init(code: "en", name: "English", modelFile: "en-ru-uk.tzf", asrCode: "en"),
        .init(code: "ru", name: "Russian", modelFile: "en-ru-uk.tzf", asrCode: "ru"),
        .init(code: "uk", name: "Ukrainian", modelFile: "en-ru-uk.tzf", asrCode: "uk"),
        .init(code: "hi", name: "Hindi", modelFile: "hi-mr-ur.tzf", asrCode: "hi"),
        .init(code: "mr", name: "Marathi", modelFile: "hi-mr-ur.tzf", asrCode: "mr"),
        .init(code: "ur", name: "Urdu", modelFile: "hi-mr-ur.tzf", asrCode: "ur"),
        .init(code: "es", name: "Spanish", modelFile: "en-es-it-pt.tzf", asrCode: "es"),
        .init(code: "it", name: "Italian", modelFile: "en-es-it-pt.tzf", asrCode: "it"),
        .init(code: "pt", name: "Portuguese", modelFile: "en-es-it-pt.tzf", asrCode: "pt"),
        .init(code: "fr", name: "French", modelFile: "fr-de.tzf", asrCode: "fr"),
        .init(code: "de", name: "German", modelFile: "fr-de.tzf", asrCode: "de"),
        .init(code: "ar", name: "Arabic", modelFile: "ar.tzf", asrCode: "ar"),
        .init(code: "zh", name: "Chinese (Simplified)", modelFile: "zh.tzf", asrCode: "zh-Hans"),
        .init(code: "ja", name: "Japanese", modelFile: "ja.tzf", asrCode: "ja"),
        .init(code: "ko", name: "Korean", modelFile: "ko.tzf", asrCode: "ko"),
        .init(code: "tr", name: "Turkish", modelFile: "tr-az.tzf", asrCode: "tr"),
        .init(code: "pl", name: "Polish", modelFile: "pl-cs-sk.tzf", asrCode: "pl"),
        .init(code: "nl", name: "Dutch", modelFile: "nl-sv-no-da-is-af.tzf", asrCode: "nl"),
        .init(code: "id", name: "Indonesian", modelFile: "id-ms.tzf", asrCode: "id"),
        .init(code: "vi", name: "Vietnamese", modelFile: "vi.tzf", asrCode: "vi"),
        .init(code: "fa", name: "Persian", modelFile: "fa.tzf", asrCode: "fa"),
        .init(code: "he", name: "Hebrew", modelFile: "he.tzf", asrCode: "he"),
        .init(code: "bn", name: "Bengali", modelFile: "bn.tzf", asrCode: "bn"),
        .init(code: "ta", name: "Tamil", modelFile: "ta-te-kn-ml.tzf", asrCode: "ta"),
        .init(code: "th", name: "Thai", modelFile: "th-lo.tzf", asrCode: "th"),
    ]

    public static func option(for code: String) -> LanguageOption? {
        let base = code.split(separator: "-").first.map(String.init)?.lowercased() ?? code.lowercased()
        return languages.first { $0.code == code || $0.code == base || $0.asrCode.lowercased() == code.lowercased() }
    }

    public static func modelFiles(for codes: [String]) -> [String] {
        var files = Set(sharedFiles)
        files.insert(speakerModelFile)
        for code in codes {
            if let opt = option(for: code) {
                files.insert(opt.modelFile)
            }
        }
        if files.contains("en-ru-uk.tzf") == false && codes.contains(where: { ["en", "ru", "uk"].contains($0) }) {
            files.insert("en-ru-uk.tzf")
        }
        return files.sorted()
    }

    public static func displayName(_ code: String) -> String {
        option(for: code)?.name ?? code
    }
}
