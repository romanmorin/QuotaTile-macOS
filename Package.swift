// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Historical feasibility tooling stays local; public source exports omit it.
let probeSource = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Tools/TouchBarProbe/main.swift").path
let localProbeTargets: [Target] = FileManager.default.fileExists(atPath: probeSource)
    ? [.executableTarget(name: "TouchBarProbe", dependencies: ["TouchBarBridge", "TouchBarUI"], path: "Tools/TouchBarProbe")]
    : []

let package = Package(
    name: "CodexUsage",
    defaultLocalization: "en-US",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CodexUsage", targets: ["CodexUsage"]),
               .executable(name: "CodexUsageIconHelper", targets: ["CodexUsageIconHelper"])],
    targets: [
        .target(name: "CodexCore"),
        .target(name: "IconSwitching"),
        .target(name: "TouchBarUI", linkerSettings: [.linkedFramework("AppKit")]),
        .target(name: "TouchBarBridge", linkerSettings: [.linkedFramework("AppKit")]),
        .executableTarget(name: "CodexUsage", dependencies: ["CodexCore", "TouchBarBridge", "TouchBarUI", "IconSwitching"], resources: [.copy("Resources/Translations.json")]),
        .executableTarget(name: "CodexUsageIconHelper", dependencies: ["IconSwitching"], path: "Tools/IconSwitchHelper"),
        .testTarget(name: "CodexUsageTests", dependencies: ["CodexUsage", "CodexCore", "TouchBarUI"]),
        .testTarget(name: "IconSwitchingTests", dependencies: ["IconSwitching"]),
        .testTarget(name: "CodexCoreTests", dependencies: ["CodexCore"], resources: [.copy("Fixtures")])
    ] + localProbeTargets
)
