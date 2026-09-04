import Foundation
import AnahtarPasskeyApprovalLifecycle

@main
struct AnahtarPasskeyApprovalLifecycleHarness {
    static func main() {
        do {
            try testSingleOwnerAndRequestIDValidation()
            try testCancelTimeoutAndLockReleaseOnce()
            try testSigningPreventsAwaitingOnlyCancellation()
            try testLateCompletionCannotReleaseNewOwner()
            print("Passkey approval lifecycle harness: 4 passed")
        } catch {
            fputs("Passkey approval lifecycle harness failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func testSingleOwnerAndRequestIDValidation() throws {
        var lifecycle = PasskeyApprovalLifecycle()
        try expect(lifecycle.begin(requestID: "bad request") == .invalidRequestID, "invalid request ID was accepted")
        guard case let .accepted(first) = lifecycle.begin(requestID: "request-a", generation: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) else {
            throw HarnessError("first request was not accepted")
        }
        try expect(lifecycle.isAwaiting(first), "first request is not awaiting approval")
        try expect(lifecycle.begin(requestID: "request-b") == .requestInProgress, "second request replaced active owner")
        try expect(lifecycle.activeLease == first, "active owner changed after second request")
    }

    private static func testCancelTimeoutAndLockReleaseOnce() throws {
        for terminalName in ["cancel", "timeout", "lock", "disconnect"] {
            var lifecycle = PasskeyApprovalLifecycle()
            guard case let .accepted(lease) = lifecycle.begin(requestID: "request-\(terminalName)") else {
                throw HarnessError("\(terminalName) setup failed")
            }
            try expect(lifecycle.finish(lease), "\(terminalName) did not release owner")
            try expect(!lifecycle.finish(lease), "\(terminalName) completed twice")
            try expect(lifecycle.activeLease == nil, "\(terminalName) retained active owner")
        }
    }

    private static func testSigningPreventsAwaitingOnlyCancellation() throws {
        var lifecycle = PasskeyApprovalLifecycle()
        guard case let .accepted(lease) = lifecycle.begin(requestID: "request-signing") else {
            throw HarnessError("signing setup failed")
        }
        try expect(lifecycle.beginSigning(lease), "signing transition failed")
        try expect(lifecycle.isSigning(lease), "signing phase missing")
        try expect(!lifecycle.isAwaiting(lease), "signing request remained cancellable as awaiting")
        try expect(!lifecycle.beginSigning(lease), "signing transition ran twice")
        try expect(lifecycle.finish(lease), "signing completion failed")
    }

    private static func testLateCompletionCannotReleaseNewOwner() throws {
        var lifecycle = PasskeyApprovalLifecycle()
        guard case let .accepted(first) = lifecycle.begin(requestID: "request-first") else {
            throw HarnessError("first setup failed")
        }
        try expect(lifecycle.finish(first), "first completion failed")
        guard case let .accepted(second) = lifecycle.begin(requestID: "request-second") else {
            throw HarnessError("second setup failed")
        }
        try expect(!lifecycle.finish(first), "late first completion released second owner")
        try expect(lifecycle.activeLease == second, "late first completion changed second owner")
        try expect(lifecycle.finish(second), "second completion failed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw HarnessError(message) }
    }
}

private struct HarnessError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
