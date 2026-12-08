import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers
import AnahtarPasskeyIpcTransport
import AnahtarPasskeyApprovalLifecycle
import AnahtarGlobalShortcut
import AnahtarIdleLock
import AnahtarDiagnostics
import AnahtarEntryDestination
import AnahtarPasswordGenerator

// Vault access: serial background queue, write conflict guard, snapshot cache.
extension AppModel {
    func refreshAfterWrite(selecting entryID: String?) async {
        do {
            let loaded = try await loadSnapshot(vaultRequest())
            applySnapshot(loaded)
            focusedEntryID = entryID
            selectedEntryID = entryID
            showCachedDetail()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    // MARK: - Backend calls

    struct LoadedSnapshot: Sendable {
        let snapshot: VaultSnapshot
        let fingerprint: String?
    }

    /// Runs FFI work on the serial backend queue so KDF and file IO never block the UI.
    private func runBackend<T: Sendable>(_ work: @escaping @Sendable (BackendBridge) throws -> T) async throws -> T {
        let backend = backend
        let queue = backendQueue
        backendCallsInFlight += 1
        defer { backendCallsInFlight -= 1 }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result(catching: { try work(backend) }))
            }
        }
    }

    /// Like runBackend, but refuses to write if the file changed since the last snapshot.
    private func runWrite<T: Sendable>(_ work: @escaping @Sendable (BackendBridge) throws -> T) async throws -> T {
        let path = vaultPath
        let expected = vaultFingerprint
        return try await runBackend { backend in
            // shortcut: check-then-write leaves a millisecond race with other writers; an advisory file lock would close it.
            if let expected, Self.fingerprint(ofVaultAt: path) != expected {
                throw VaultChangedError()
            }
            return try work(backend)
        }
    }

    /// Runs backend work and applies the result only if the same unlocked session is still current.
    func perform<T: Sendable>(
        write: Bool = false,
        _ work: @escaping @Sendable (BackendBridge) throws -> T,
        onError: (@MainActor (Error) -> Void)? = nil,
        onSuccess: @escaping @MainActor (T) async -> Void
    ) {
        let generation = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let value = write ? try await runWrite(work) : try await runBackend(work)
                guard generation == sessionGeneration else { return }
                await onSuccess(value)
            } catch {
                guard generation == sessionGeneration else { return }
                statusMessage = error.localizedDescription
                onError?(error)
                if error is VaultChangedError {
                    refresh(afterConflict: true)
                }
            }
        }
    }

    func loadSnapshot(_ request: VaultRequest) async throws -> LoadedSnapshot {
        try await runBackend { backend in
            // Hash before reading: a change that lands in between makes the next write refuse, never overwrite.
            let fingerprint = Self.fingerprint(ofVaultAt: request.path)
            return LoadedSnapshot(snapshot: try backend.unlockSnapshot(request), fingerprint: fingerprint)
        }
    }

    func applySnapshot(_ loaded: LoadedSnapshot) {
        let snapshot = loaded.snapshot
        vaultFingerprint = loaded.fingerprint
        entryDetails = Dictionary(snapshot.details.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        recycleBinPath = snapshot.recycle_bin_group_id
            .flatMap { id in snapshot.groups.first { $0.id == id } }
            .map { normalizeGroupPath($0.path) }
        entries = snapshot.entries
        visibleEntries = snapshot.entries
        groups = snapshot.groups
        passkeys = snapshot.passkeys
    }

    func showCachedDetail() {
        selectedDetail = selectedEntryID.flatMap { entryDetails[$0] }
        detailRevealed = false
    }

    nonisolated static func fingerprint(ofVaultAt path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            return nil
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
