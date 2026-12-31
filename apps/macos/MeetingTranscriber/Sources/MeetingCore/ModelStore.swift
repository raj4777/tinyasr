import Foundation

public struct ModelStatus: Sendable {
    public var ready: Bool
    public var missing: [String]
    public var message: String
}

public final class ModelStore: @unchecked Sendable {
    public let directory: URL
    public var repoModels: URL?

    public init(directory: URL = AppPaths.modelsDir, repoModels: URL? = nil) {
        self.directory = directory
        self.repoModels = repoModels
    }

    public func localURL(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    public func status(for languages: [String]) -> ModelStatus {
        let needed = ModelCatalog.modelFiles(for: languages)
        let missing = needed.filter { !FileManager.default.fileExists(atPath: localURL($0).path) }
        if missing.isEmpty {
            return ModelStatus(ready: true, missing: [], message: "Models ready")
        }
        return ModelStatus(ready: false, missing: missing, message: "Need \(missing.count) model file(s)")
    }

    public func ensure(
        languages: [String],
        progress: @escaping @Sendable (String, Double) -> Void
    ) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let needed = ModelCatalog.modelFiles(for: languages)
        for (i, name) in needed.enumerated() {
            let dest = localURL(name)
            if FileManager.default.fileExists(atPath: dest.path) {
                progress(name, Double(i + 1) / Double(needed.count))
                continue
            }
            progress("Preparing \(name)", Double(i) / Double(needed.count))
            if try copyFromRepo(name: name, to: dest) {
                progress(name, Double(i + 1) / Double(needed.count))
                continue
            }
            try await download(name: name, to: dest, progress: progress)
            progress(name, Double(i + 1) / Double(needed.count))
        }
    }

    private func copyFromRepo(name: String, to dest: URL) throws -> Bool {
        guard let repo = repoModels else { return false }
        let gz = repo.appendingPathComponent(name + ".gz")
        let plain = repo.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: gz.path) {
            let data = try Gzip.decompressFile(at: gz)
            try data.write(to: dest, options: .atomic)
            return true
        }
        if FileManager.default.fileExists(atPath: plain.path) {
            try FileManager.default.copyItem(at: plain, to: dest)
            return true
        }
        return false
    }

    private func download(name: String, to dest: URL, progress: @escaping @Sendable (String, Double) -> Void) async throws {
        let urls: [URL]
        if name == ModelCatalog.speakerModelFile {
            urls = [URL(string: ModelCatalog.speakerModelURL)!]
        } else {
            urls = [
                URL(string: "\(ModelCatalog.huggingFaceBase)/\(name).gz")!,
                URL(string: "\(ModelCatalog.githubFallbackBase)/\(name).gz")!,
                URL(string: "\(ModelCatalog.huggingFaceBase)/\(name)")!,
            ]
        }
        var lastError: Error = ModelStoreError.downloadFailed(name)
        for url in urls {
            do {
                progress("Downloading \(name)", 0)
                let (tmp, response) = try await URLSession.shared.download(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw ModelStoreError.http(http.statusCode, url.absoluteString)
                }
                let raw = try Data(contentsOf: tmp)
                let data = try Gzip.decompress(raw)
                try data.write(to: dest, options: .atomic)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

public enum ModelStoreError: Error, LocalizedError {
    case downloadFailed(String)
    case http(Int, String)

    public var errorDescription: String? {
        switch self {
        case .downloadFailed(let n): return "Could not download \(n)"
        case .http(let c, let u): return "HTTP \(c) for \(u)"
        }
    }
}
