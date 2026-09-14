import Foundation
import AnahtarPasskeyXpcProtocol

@main
struct AnahtarAutoFillContractHarness {
    static func main() {
        do {
            try testBoundedListContract()
            try testSelectedCredentialContract()
            try testListMetadataNeverContainsPassword()
            print("AutoFill contract harness: 3 passed")
        } catch {
            fputs("AutoFill contract harness failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testBoundedListContract() throws {
        let request = try AutoFillListRequest(
            requestID: "request-1",
            serviceIdentifiers: [
                AutoFillServiceIdentifier(kind: .url, identifier: "https://example.com/login"),
                AutoFillServiceIdentifier(kind: .domain, identifier: "example.com")
            ]
        )
        let encoded = try AutoFillBrokerPayload.encode(request)
        let decoded = try AutoFillBrokerPayload.decode(AutoFillListRequest.self, from: encoded)
        guard decoded == request else { throw HarnessError("list request did not round-trip") }

        do {
            _ = try AutoFillListRequest(requestID: "bad request", serviceIdentifiers: [])
            throw HarnessError("invalid request ID was accepted")
        } catch AutoFillContractError.invalidRequest {
            // expected
        }
    }

    private static func testSelectedCredentialContract() throws {
        let request = try AutoFillProvideRequest(
            requestID: "request-2",
            identityRecordID: "session-entry-opaque-id",
            serviceIdentifier: AutoFillServiceIdentifier(kind: .domain, identifier: "example.com"),
            interactive: true
        )
        let encoded = try AutoFillBrokerPayload.encode(request)
        let decoded = try AutoFillBrokerPayload.decode(AutoFillProvideRequest.self, from: encoded)
        guard decoded == request, decoded.interactive else {
            throw HarnessError("selected credential request was not preserved")
        }
    }

    private static func testListMetadataNeverContainsPassword() throws {
        let candidate = AutoFillCandidate(
            identityRecordID: "session-entry-opaque-id",
            serviceHost: "example.com",
            title: "Example",
            username: "alice@example.com"
        )
        let encoded = try AutoFillBrokerPayload.encode([candidate])
        let text = String(decoding: encoded, as: UTF8.self)
        guard text.contains("alice@example.com"), !text.contains("password") else {
            throw HarnessError("list metadata contains a password field")
        }
    }
}

enum HarnessError: Error, LocalizedError {
    case message(String)

    init(_ message: String) {
        self = .message(message)
    }

    var errorDescription: String? {
        switch self {
        case let .message(message): return message
        }
    }
}
