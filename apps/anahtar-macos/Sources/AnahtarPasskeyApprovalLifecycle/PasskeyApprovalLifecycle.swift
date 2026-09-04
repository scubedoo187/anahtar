import Foundation

/// Opaque ownership token for one external approval. It intentionally contains no
/// RP, origin, challenge, credential, vault, or assertion data.
public struct PasskeyApprovalLease: Equatable, Sendable {
    public let generation: UUID
    public let requestID: String

    public init(generation: UUID, requestID: String) {
        self.generation = generation
        self.requestID = requestID
    }
}

public enum PasskeyApprovalPhase: Equatable, Sendable {
    case awaitingApproval
    case signing
}

public enum PasskeyApprovalBeginResult: Equatable, Sendable {
    case accepted(PasskeyApprovalLease)
    case requestInProgress
    case invalidRequestID
}

/// Pure single-approval ownership state machine. AppModel owns the UI, timer,
/// reply closure, and Rust signer; this type only arbitrates terminal ownership so
/// a late timer, disconnect, or signer completion cannot complete another request.
public struct PasskeyApprovalLifecycle: Sendable {
    private struct ActiveApproval: Equatable, Sendable {
        let lease: PasskeyApprovalLease
        var phase: PasskeyApprovalPhase
    }

    private var active: ActiveApproval?

    public init() {}

    public var activeLease: PasskeyApprovalLease? {
        active?.lease
    }

    public func isAwaiting(_ lease: PasskeyApprovalLease) -> Bool {
        guard let active, active.lease == lease else { return false }
        return active.phase == .awaitingApproval
    }

    public func isSigning(_ lease: PasskeyApprovalLease) -> Bool {
        guard let active, active.lease == lease else { return false }
        return active.phase == .signing
    }

    public mutating func begin(requestID: String, generation: UUID = UUID()) -> PasskeyApprovalBeginResult {
        guard isValidRequestID(requestID) else { return .invalidRequestID }
        guard active == nil else { return .requestInProgress }
        let lease = PasskeyApprovalLease(generation: generation, requestID: requestID)
        active = ActiveApproval(lease: lease, phase: .awaitingApproval)
        return .accepted(lease)
    }

    /// Signing is a one-way transition. Cancellation timers and disconnect cleanup
    /// are intentionally valid only before this transition.
    @discardableResult
    public mutating func beginSigning(_ lease: PasskeyApprovalLease) -> Bool {
        guard var active, active.lease == lease, active.phase == .awaitingApproval else {
            return false
        }
        active.phase = .signing
        self.active = active
        return true
    }

    /// Releases ownership after any terminal app response. A caller must first own
    /// the matching lease; late terminal paths return false and have no effect.
    @discardableResult
    public mutating func finish(_ lease: PasskeyApprovalLease) -> Bool {
        guard active?.lease == lease else { return false }
        active = nil
        return true
    }

    private func isValidRequestID(_ requestID: String) -> Bool {
        !requestID.isEmpty
            && requestID.utf8.count <= 128
            && requestID.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 95 || byte == 46
            }
    }
}
