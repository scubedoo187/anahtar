// swift-tools-version: 6.0
import Foundation
import PackageDescription

#if arch(arm64)
let defaultRustTarget = "aarch64-apple-darwin"
#else
let defaultRustTarget = "x86_64-apple-darwin"
#endif
let rustTarget = ProcessInfo.processInfo.environment["ANAHTAR_RUST_TARGET"] ?? defaultRustTarget
let browserPreviewSwiftSettings: [SwiftSetting] = ProcessInfo.processInfo.environment["ANAHTAR_BROWSER_SIGNIN_PREVIEW"] == "1"
    ? [.define("ANAHTAR_BROWSER_SIGNIN_PREVIEW")]
    : []

let package = Package(
    name: "AnahtarMac",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Anahtar", targets: ["AnahtarMac"]),
        .library(name: "AnahtarPasskeyXpcProtocol", targets: ["AnahtarPasskeyXpcProtocol"]),
        .library(name: "AnahtarCredentialProvider", targets: ["AnahtarCredentialProvider"])
    ],
    targets: [
        .target(
            name: "AnahtarPasskeyXpcProtocol",
            path: "Sources/AnahtarPasskeyXpcProtocol"
        ),
        .target(
            name: "AnahtarCredentialProvider",
            dependencies: ["AnahtarPasskeyXpcProtocol"],
            path: "Sources/AnahtarCredentialProvider"
        ),
        .target(
            name: "AnahtarPasskeyIpcTransport",
            path: "Sources/AnahtarPasskeyIpcTransport"
        ),
        .target(
            name: "AnahtarPasskeyApprovalLifecycle",
            path: "Sources/AnahtarPasskeyApprovalLifecycle"
        ),
        .target(
            name: "AnahtarGlobalShortcut",
            path: "Sources/AnahtarGlobalShortcut"
        ),
        .target(
            name: "AnahtarIdleLock",
            path: "Sources/AnahtarIdleLock"
        ),
        .target(
            name: "AnahtarDiagnostics",
            path: "Sources/AnahtarDiagnostics"
        ),
        .target(
            name: "AnahtarEntryDestination",
            path: "Sources/AnahtarEntryDestination"
        ),
        .target(
            name: "AnahtarPasswordGenerator",
            path: "Sources/AnahtarPasswordGenerator"
        ),
        .target(
            name: "AnahtarKeymap",
            path: "Sources/AnahtarKeymap"
        ),
        .target(
            name: "AnahtarCliInstaller",
            path: "Sources/AnahtarCliInstaller"
        ),
        .target(
            name: "AnahtarAgentIpc",
            path: "Sources/AnahtarAgentIpc"
        ),
        .executableTarget(
            name: "AnahtarMac",
            dependencies: ["AnahtarPasskeyXpcProtocol", "AnahtarPasskeyIpcTransport", "AnahtarPasskeyApprovalLifecycle", "AnahtarGlobalShortcut", "AnahtarIdleLock", "AnahtarDiagnostics", "AnahtarEntryDestination", "AnahtarPasswordGenerator", "AnahtarKeymap", "AnahtarCliInstaller", "AnahtarAgentIpc"],
            path: "Sources/AnahtarMac",
            resources: [.process("Resources")],
            swiftSettings: browserPreviewSwiftSettings,
            linkerSettings: [
                .unsafeFlags(["-L", "../../target/\(rustTarget)/release", "-lanahtar_ffi"])
            ]
        ),
        .executableTarget(
            name: "AnahtarAutoFillContractHarness",
            dependencies: ["AnahtarPasskeyXpcProtocol"],
            path: "Tests/AnahtarAutoFillContractHarness"
        ),
        .executableTarget(
            name: "AnahtarPasskeyBrokerStateHarness",
            dependencies: ["AnahtarPasskeyXpcProtocol"],
            path: "Tests/AnahtarPasskeyBrokerStateHarness"
        ),
        .executableTarget(
            name: "AnahtarPasskeyIpcTransportHarness",
            dependencies: ["AnahtarPasskeyIpcTransport"],
            path: "Tests/AnahtarPasskeyIpcTransportHarness"
        ),
        .executableTarget(
            name: "AnahtarPasskeyApprovalLifecycleHarness",
            dependencies: ["AnahtarPasskeyApprovalLifecycle"],
            path: "Tests/AnahtarPasskeyApprovalLifecycleHarness"
        ),
        .executableTarget(
            name: "AnahtarGlobalShortcutHarness",
            dependencies: ["AnahtarGlobalShortcut"],
            path: "Tests/AnahtarGlobalShortcutHarness"
        ),
        .executableTarget(
            name: "AnahtarIdleLockHarness",
            dependencies: ["AnahtarIdleLock"],
            path: "Tests/AnahtarIdleLockHarness"
        ),
        .executableTarget(
            name: "AnahtarDiagnosticsHarness",
            dependencies: ["AnahtarDiagnostics"],
            path: "Tests/AnahtarDiagnosticsHarness"
        ),
        .executableTarget(
            name: "AnahtarEntryDestinationHarness",
            dependencies: ["AnahtarEntryDestination"],
            path: "Tests/AnahtarEntryDestinationHarness"
        ),
        .executableTarget(
            name: "AnahtarPasswordGeneratorHarness",
            dependencies: ["AnahtarPasswordGenerator"],
            path: "Tests/AnahtarPasswordGeneratorHarness"
        ),
        .executableTarget(
            name: "AnahtarKeymapHarness",
            dependencies: ["AnahtarKeymap"],
            path: "Tests/AnahtarKeymapHarness"
        ),
        .executableTarget(
            name: "AnahtarCliInstallerHarness",
            dependencies: ["AnahtarCliInstaller"],
            path: "Tests/AnahtarCliInstallerHarness"
        ),
        .executableTarget(
            name: "AnahtarAgentIpcHarness",
            dependencies: ["AnahtarAgentIpc"],
            path: "Tests/AnahtarAgentIpcHarness"
        )
    ]
)
