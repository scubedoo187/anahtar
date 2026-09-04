import Foundation
import AnahtarPasskeyXpcProtocol

@main
struct AnahtarPasskeyBrokerStateHarness {
    static func main() {
        do {
            try testRegistrationAndSingleForward()
            try testGenerationAndDeregistration()
            try testRestartAndPayloadBounds()
            print("Passkey broker state harness: 3 passed")
        } catch {
            fputs("Passkey broker state harness failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func testRegistrationAndSingleForward() throws {
        var state = PasskeyBrokerStateMachine()
        try expect(state.beginForward(requestID: "request-a") == .appUnavailable, "forward without registration")

        guard case let .accepted(registration, replaced) = state.register(generation: 1) else {
            throw HarnessError("first registration was not accepted")
        }
        try expect(replaced == nil, "first registration replaced a request")
        try expect(registration.generation == 1, "wrong registration generation")
        try expect(state.beginForward(requestID: "bad request") == .invalidRequest, "invalid request ID was accepted")
        try expect(state.beginForward(requestID: "request-a") == .forward(registration), "first forward was not routed")
        try expect(state.beginForward(requestID: "request-b") == .requestInProgress, "second forward was accepted")
        try expect(!state.finishForward(requestID: "request-b"), "late reply released active request")
        try expect(state.finishForward(requestID: "request-a"), "matching reply did not release active request")
        try expect(state.activeRequestID == nil, "active request not cleared")
    }

    private static func testGenerationAndDeregistration() throws {
        var state = PasskeyBrokerStateMachine()
        guard case let .accepted(first, _) = state.register(generation: 3) else {
            throw HarnessError("registration was not accepted")
        }
        try expect(state.register(generation: 3) == .staleGeneration(current: 3), "equal generation was accepted")
        try expect(state.deregister(generation: 2) == .ignored, "stale deregistration removed current endpoint")
        try expect(state.beginForward(requestID: "request-a") == .forward(first), "forward after stale deregistration failed")

        guard case let .accepted(second, replaced) = state.register(generation: 4) else {
            throw HarnessError("newer registration was not accepted")
        }
        try expect(replaced == "request-a", "newer registration did not report replaced request")
        try expect(second.generation == 4, "newer registration has wrong generation")
        try expect(state.activeRequestID == nil, "replacement left old request active")
        try expect(state.deregister(generation: 4) == .removed(terminatedActiveRequestID: nil), "current deregistration failed")
    }

    private static func testRestartAndPayloadBounds() throws {
        _ = AnahtarPasskeyBrokerXpcInterfaces.registration()
        _ = AnahtarPasskeyBrokerXpcInterfaces.appEndpoint()
        _ = AnahtarPasskeyBrokerXpcInterfaces.host()

        var state = PasskeyBrokerStateMachine()
        _ = state.register(generation: 1)
        _ = state.beginForward(requestID: "request-a")
        state.resetForBrokerRestart()
        try expect(state.currentRegistration == nil, "restart retained registration")
        try expect(state.activeRequestID == nil, "restart retained active request")
        try expect(state.beginForward(requestID: "request-b") == .appUnavailable, "restart forwarded without re-registration")

        let small = PasskeyBrokerResponse.failure(.appUnavailable, "app unavailable")
        let encoded = try PasskeyBrokerPayload.encode(small)
        let decoded = try PasskeyBrokerPayload.decode(PasskeyBrokerResponse.self, from: encoded)
        try expect(decoded == small, "payload round trip changed response")
        do {
            _ = try PasskeyBrokerPayload.decode(PasskeyBrokerResponse.self, from: Data(repeating: 0, count: PasskeyBrokerPayload.maximumBytes + 1))
            throw HarnessError("oversized payload was accepted")
        } catch PasskeyBrokerPayloadError.oversized {
            // Expected.
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        guard condition() else { throw HarnessError(description) }
    }
}

private struct HarnessError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
