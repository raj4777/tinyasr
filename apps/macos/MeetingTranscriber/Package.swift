// swift-tools-version: 5.9
import Foundation
import PackageDescription

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path

let brewOrt: String = {
    let candidates = [
        "/opt/homebrew/opt/onnxruntime",
        "/usr/local/opt/onnxruntime",
    ]
    return candidates.first { FileManager.default.fileExists(atPath: $0) } ?? candidates[0]
}()

let package = Package(
    name: "MeetingTranscriber",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MeetingTranscriber", targets: ["MeetingTranscriber"]),
        .executable(name: "mt-transcribe", targets: ["mt-transcribe"]),
    ],
    targets: [
        .target(
            name: "CTinyASR",
            path: "Sources/CTinyASR",
            publicHeadersPath: "include"
        ),
        .target(
            name: "COrt",
            path: "Sources/COrt",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(brewOrt)/include/onnxruntime"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(brewOrt)/lib"]),
                .linkedLibrary("onnxruntime"),
            ]
        ),
        .target(
            name: "MeetingCore",
            dependencies: ["CTinyASR", "COrt"],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("tinyasr"),
                .unsafeFlags(["-L\(repoRoot)/target/release"]),
            ]
        ),
        .executableTarget(
            name: "MeetingTranscriber",
            dependencies: ["MeetingCore"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Accelerate"),
                .linkedLibrary("tinyasr"),
                .unsafeFlags(["-L\(repoRoot)/target/release"]),
            ]
        ),
        .executableTarget(
            name: "mt-transcribe",
            dependencies: ["MeetingCore"],
            linkerSettings: [
                .linkedLibrary("tinyasr"),
                .unsafeFlags(["-L\(repoRoot)/target/release"]),
            ]
        ),
    ]
)
