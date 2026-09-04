import Foundation
import AnahtarDiagnostics

@main
struct AnahtarDiagnosticsHarness {
    static func main() {
        do {
            try testAllowlistedSchema()
            try testSecretSentinelsCannotEnterSnapshot()
            try testBoundedPublicMetadata()
            print("Diagnostics harness: 3 passed")
        } catch {
            fputs("Diagnostics harness failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func snapshot() -> DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            appVersion: "0.1.0",
            buildVersion: "42",
            platform: "macOS 15.0",
            architecture: "arm64",
            sessionState: .unlocked,
            passkeyTransportState: .developmentLoopback,
            lastErrorKind: .transportUnavailable
        )
    }

    private static func testAllowlistedSchema() throws {
        let encoded = try snapshot().encoded()
        let object = try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any]
        let expected: Set<String> = [
            "schemaVersion", "appVersion", "buildVersion", "platform", "architecture",
            "sessionState", "passkeyTransportState", "lastErrorKind", "features",
        ]
        try expect(object.map { Set($0.keys) } == expected, "diagnostics top-level schema changed")
        let features = object?["features"] as? [String: Any]
        try expect(
            features.map { Set($0.keys) } == ["passkeys", "chromeWebAuthnProxy", "productionXpc", "signedDistribution"],
            "diagnostics feature schema changed"
        )
    }

    private static func testSecretSentinelsCannotEnterSnapshot() throws {
        let excludedContext = [
            "vaultPath": "SECRET_VAULT_SENTINEL",
            "password": "SECRET_PASSWORD_SENTINEL",
            "rpId": "SECRET_RP_SENTINEL",
            "origin": "SECRET_ORIGIN_SENTINEL",
            "requestId": "SECRET_REQUEST_SENTINEL",
            "sessionToken": "SECRET_TOKEN_SENTINEL",
            "credentialId": "SECRET_CREDENTIAL_SENTINEL",
            "signature": "SECRET_SIGNATURE_SENTINEL",
        ]
        try expect(excludedContext.count == 8, "test context is incomplete")
        let encoded = try snapshot().encoded()
        for sentinel in excludedContext.values {
            try expect(!encoded.contains(sentinel), "diagnostics leaked an excluded sentinel")
        }
        for forbiddenKey in excludedContext.keys {
            try expect(!encoded.contains("\"\(forbiddenKey)\""), "diagnostics exposed a forbidden key")
        }
    }

    private static func testBoundedPublicMetadata() throws {
        let longVersion = String(repeating: "x", count: 400) + "\ncontrol"
        let value = DiagnosticsSnapshot(
            appVersion: longVersion,
            buildVersion: "dev",
            platform: "macOS",
            architecture: "arm64",
            sessionState: .locked,
            passkeyTransportState: .inactive,
            lastErrorKind: nil
        )
        try expect(value.appVersion.count == 160, "public metadata was not bounded")
        try expect(!value.appVersion.contains("\n"), "control characters were not removed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw HarnessError.failed(message) }
    }

    private enum HarnessError: Error, CustomStringConvertible {
        case failed(String)
        var description: String { switch self { case let .failed(message): return message } }
    }
}
