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
        .init(code: "zh-Hant", name: "Chinese (Traditional)", modelFile: "zh.tzf", asrCode: "zh-Hant"),
        .init(code: "yue", name: "Cantonese", modelFile: "yue.tzf", asrCode: "yue"),
        .init(code: "ja", name: "Japanese", modelFile: "ja.tzf", asrCode: "ja"),
        .init(code: "ko", name: "Korean", modelFile: "ko.tzf", asrCode: "ko"),
        .init(code: "tr", name: "Turkish", modelFile: "tr-az.tzf", asrCode: "tr"),
        .init(code: "az", name: "Azerbaijani", modelFile: "tr-az.tzf", asrCode: "az"),
        .init(code: "pl", name: "Polish", modelFile: "pl-cs-sk.tzf", asrCode: "pl"),
        .init(code: "cs", name: "Czech", modelFile: "pl-cs-sk.tzf", asrCode: "cs"),
        .init(code: "sk", name: "Slovak", modelFile: "pl-cs-sk.tzf", asrCode: "sk"),
        .init(code: "nl", name: "Dutch", modelFile: "nl-sv-no-da-is-af.tzf", asrCode: "nl"),
        .init(code: "sv", name: "Swedish", modelFile: "nl-sv-no-da-is-af.tzf", asrCode: "sv"),
        .init(code: "da", name: "Danish", modelFile: "nl-sv-no-da-is-af.tzf", asrCode: "da"),
        .init(code: "id", name: "Indonesian", modelFile: "id-ms.tzf", asrCode: "id"),
        .init(code: "ms", name: "Malay", modelFile: "id-ms.tzf", asrCode: "ms"),
        .init(code: "vi", name: "Vietnamese", modelFile: "vi.tzf", asrCode: "vi"),
        .init(code: "fa", name: "Persian", modelFile: "fa.tzf", asrCode: "fa"),
        .init(code: "he", name: "Hebrew", modelFile: "he.tzf", asrCode: "he"),
        .init(code: "bn", name: "Bengali", modelFile: "bn.tzf", asrCode: "bn"),
        .init(code: "ta", name: "Tamil", modelFile: "ta-te-kn-ml.tzf", asrCode: "ta"),
        .init(code: "te", name: "Telugu", modelFile: "ta-te-kn-ml.tzf", asrCode: "te"),
        .init(code: "kn", name: "Kannada", modelFile: "ta-te-kn-ml.tzf", asrCode: "kn"),
        .init(code: "ml", name: "Malayalam", modelFile: "ta-te-kn-ml.tzf", asrCode: "ml"),
        .init(code: "th", name: "Thai", modelFile: "th-lo.tzf", asrCode: "th"),
        .init(code: "gu", name: "Gujarati", modelFile: "gu-bn-pa-si-or-as.tzf", asrCode: "gu"),
        .init(code: "pa", name: "Punjabi", modelFile: "gu-bn-pa-si-or-as.tzf", asrCode: "pa"),
        .init(code: "bg", name: "Bulgarian", modelFile: "bg-sr-hr-bs-sl-mk.tzf", asrCode: "bg"),
        .init(code: "sr", name: "Serbian", modelFile: "bg-sr-hr-bs-sl-mk.tzf", asrCode: "sr"),
        .init(code: "hr", name: "Croatian", modelFile: "bg-sr-hr-bs-sl-mk.tzf", asrCode: "hr"),
        .init(code: "hu", name: "Hungarian", modelFile: "hu-fi-et.tzf", asrCode: "hu"),
        .init(code: "fi", name: "Finnish", modelFile: "hu-fi-et.tzf", asrCode: "fi"),
        .init(code: "el", name: "Greek", modelFile: "el.tzf", asrCode: "el"),
        .init(code: "ro", name: "Romanian", modelFile: "ro-sq.tzf", asrCode: "ro"),
        .init(code: "kk", name: "Kazakh", modelFile: "kk-ky.tzf", asrCode: "kk"),
        .init(code: "uz", name: "Uzbek", modelFile: "uz.tzf", asrCode: "uz-Latn"),
        .init(code: "be", name: "Belarusian", modelFile: "be.tzf", asrCode: "be"),
        .init(code: "km", name: "Khmer", modelFile: "en-km.tzf", asrCode: "km"),
        .init(code: "my", name: "Burmese", modelFile: "my.tzf", asrCode: "my"),
        .init(code: "am", name: "Amharic", modelFile: "am.tzf", asrCode: "am"),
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
