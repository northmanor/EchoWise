// swift-tools-version: 6.0
// EchoWise -- local meeting recorder, offline transcription, glossary-driven correction and notes.
import PackageDescription

let package = Package(
    name: "EchoWise",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "EchoWise", targets: ["EchoWise"]),
        .library(name: "EchoWiseCore", targets: ["EchoWiseCore"]),
    ],
    targets: [
        // Platform-light core: glossary engine, LLM providers, pipeline, transcription.
        .target(name: "EchoWiseCore", path: "Sources/EchoWiseCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        // SwiftUI app shell.
        .executableTarget(name: "EchoWise", dependencies: ["EchoWiseCore"], path: "Sources/EchoWise"),
        .testTarget(name: "EchoWiseCoreTests", dependencies: ["EchoWiseCore"], path: "Tests/EchoWiseCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
