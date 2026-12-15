import Darwin
import Foundation

// Agent protocol v1 (plans/cli-install-and-agent-access.md): one newline-terminated JSON
// request per Unix-socket connection, one JSON response, then close.

public enum AgentField: String, CaseIterable, Sendable {
    case password, username, url, notes, totp
}

public enum AgentEntryTarget: Equatable, Sendable {
    case id(String)
    /// `group == nil` means the ref named only a title, so it matches in any folder.
    case path(group: String?, title: String)
}

public struct AgentSecretRef: Equatable, Sendable {
    public let target: AgentEntryTarget
    public let field: AgentField

    public init(target: AgentEntryTarget, field: AgentField) {
        self.target = target
        self.field = field
    }

    /// `anahtar://<group path>/<title>/<field>`, `anahtar://<title>/<field>`, or
    /// `anahtar://<entry-uuid>/<field>`. Segments may be percent-encoded (`%2F` for a slash).
    public static func parse(_ raw: String) -> AgentSecretRef? {
        let scheme = "anahtar://"
        guard raw.hasPrefix(scheme) else { return nil }
        let rawSegments = raw.dropFirst(scheme.count).split(separator: "/", omittingEmptySubsequences: false)
        let segments = rawSegments.map { String($0).removingPercentEncoding ?? "" }
        guard segments.count >= 2, !segments.contains(where: \.isEmpty),
              let field = AgentField(rawValue: segments[segments.count - 1])
        else { return nil }
        let names = segments.dropLast()
        if names.count == 1, let uuid = UUID(uuidString: names[0]) {
            return AgentSecretRef(target: .id(uuid.uuidString.lowercased()), field: field)
        }
        let group = names.count == 1 ? nil : names.dropLast().joined(separator: "/")
        return AgentSecretRef(target: .path(group: group, title: names[names.count - 1]), field: field)
    }
}

public struct AgentEntryRecord: Sendable {
    public let id: String
    /// Folder path without the root group, e.g. `General/Web`; empty for the root.
    public let groupPath: String
    public let title: String

    public init(id: String, groupPath: String, title: String) {
        self.id = id
        self.groupPath = groupPath
        self.title = title
    }
}

public struct AgentCandidate: Codable, Equatable, Sendable {
    public let id: String
    public let path: String
}

public enum AgentResolution: Equatable, Sendable {
    case found(String)
    case notFound
    case ambiguous([AgentCandidate])
}

public enum AgentEntryResolver {
    public static func resolve(_ target: AgentEntryTarget, in entries: [AgentEntryRecord]) -> AgentResolution {
        let matches: [AgentEntryRecord]
        switch target {
        case let .id(id):
            matches = entries.filter { $0.id.lowercased() == id }
        case let .path(group, title):
            matches = entries.filter { $0.title == title && (group == nil || $0.groupPath == group) }
        }
        switch matches.count {
        case 0: return .notFound
        case 1: return .found(matches[0].id)
        default:
            return .ambiguous(matches.map {
                AgentCandidate(id: $0.id, path: $0.groupPath.isEmpty ? $0.title : "\($0.groupPath)/\($0.title)")
            })
        }
    }
}

// MARK: - Wire format

public struct AgentClient: Codable, Sendable {
    public let name: String?
    public let version: String?
    public let purpose: String?
}

public struct AgentRequest: Decodable, Sendable {
    public let v: Int
    public let op: String
    public let ref: String?
    public let client: AgentClient?
}

public enum AgentErrorKind: String, Codable, Sendable {
    case denied, locked, not_found, ambiguous, busy, disabled, bad_request
}

public struct AgentStatus: Codable, Equatable, Sendable {
    public let unlocked: Bool
    public let vault: String?
}

public struct AgentError: Codable, Sendable {
    public let kind: AgentErrorKind
    public let message: String
    public let reason: String?
    public let candidates: [AgentCandidate]?
}

public struct AgentResponse: Encodable, Sendable {
    public var v = 1
    public let ok: Bool
    public var status: AgentStatus?
    public var value: String?
    public var entry_id: String?
    public var field: String?
    public var error: AgentError?

    public static func status(unlocked: Bool, vault: String?) -> AgentResponse {
        AgentResponse(ok: true, status: AgentStatus(unlocked: unlocked, vault: vault))
    }

    public static func value(_ value: String, entryID: String, field: AgentField) -> AgentResponse {
        AgentResponse(ok: true, value: value, entry_id: entryID, field: field.rawValue)
    }

    public static func failure(
        _ kind: AgentErrorKind,
        _ message: String,
        reason: String? = nil,
        candidates: [AgentCandidate]? = nil
    ) -> AgentResponse {
        AgentResponse(ok: false, error: AgentError(kind: kind, message: message, reason: reason, candidates: candidates))
    }

    public func encodedLine() -> Data {
        var data = (try? JSONEncoder().encode(self)) ?? Data(#"{"v":1,"ok":false}"#.utf8)
        data.append(0x0A)
        return data
    }
}

// MARK: - 10-minute grants

/// Grants are keyed by entry + field + requesting program; lock clears them all.
public struct AgentGrantStore: Sendable {
    private var expiries: [String: Date] = [:]

    public init() {}

    public static func key(entryID: String, field: AgentField, program: String) -> String {
        "\(entryID)\u{1F}\(field.rawValue)\u{1F}\(program)"
    }

    public mutating func grant(_ key: String, until: Date) {
        expiries[key] = until
    }

    public mutating func isGranted(_ key: String, now: Date = Date()) -> Bool {
        guard let expiry = expiries[key] else { return false }
        if expiry > now { return true }
        expiries[key] = nil
        return false
    }

    public mutating func clear() {
        expiries.removeAll()
    }
}

// MARK: - Peer process chain

public struct AgentProcess: Equatable, Sendable {
    public let pid: Int32
    public let path: String
    public var name: String { (path as NSString).lastPathComponent }

    /// Name to show people. Some tools install as a bare version
    /// (`~/.local/share/claude/versions/2.1.345`), so climb to the first folder that reads as a name.
    public var displayName: String {
        var components = (path as NSString).pathComponents
        while let last = components.popLast() {
            if last.contains(where: \.isLetter), !["versions", "bin", "libexec"].contains(last.lowercased()) {
                return last
            }
        }
        return name
    }

    public init(pid: Int32, path: String) {
        self.pid = pid
        self.path = path
    }
}

public enum AgentPeer {
    static let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "env", "sudo"]

    public static func pid(ofSocket fd: Int32) -> Int32? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return nil }
        return pid
    }

    /// The peer and up to `maxParents` ancestors, stopping before launchd.
    public static func processChain(pid: Int32, maxParents: Int = 4) -> [AgentProcess] {
        var chain: [AgentProcess] = []
        var current = pid
        while current > 1, chain.count <= maxParents {
            chain.append(AgentProcess(pid: current, path: executablePath(of: current) ?? "pid \(current)"))
            guard let parent = parentPID(of: current) else { break }
            current = parent
        }
        return chain
    }

    /// The program a grant is tied to: skip the `anahtar` CLI itself and shells, take the
    /// nearest remaining ancestor (e.g. `claude` in `anahtar ← zsh ← claude ← Terminal`).
    public static func requestingProgram(_ chain: [AgentProcess]) -> AgentProcess? {
        let callers = chain.first?.name == "anahtar" ? Array(chain.dropFirst()) : chain
        return callers.first { !shells.contains($0.name) } ?? chain.first
    }

    public static func displayChain(_ chain: [AgentProcess]) -> String {
        chain.map(\.displayName).joined(separator: " ← ")
    }

    private static func parentPID(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

// MARK: - Socket transport

public struct AgentSocketLimits: Sendable {
    public let maxRequestBytes: Int
    public let requestTimeoutMilliseconds: Int32
    public let maxConnections: Int

    public init(maxRequestBytes: Int, requestTimeoutMilliseconds: Int32, maxConnections: Int) {
        self.maxRequestBytes = maxRequestBytes
        self.requestTimeoutMilliseconds = requestTimeoutMilliseconds
        self.maxConnections = maxConnections
    }

    public static let production = AgentSocketLimits(maxRequestBytes: 16 * 1024, requestTimeoutMilliseconds: 30_000, maxConnections: 16)
}

public enum AgentSocketError: Error, Equatable {
    case pathTooLong
    case alreadyServed
    case notASocket
    case system(String, Int32)
}

/// One accepted connection. `reply` is safe to call from any thread, once; later calls are ignored.
public final class AgentConnection: @unchecked Sendable {
    public let peerPID: Int32?
    private let fd: Int32
    private let lock = NSLock()
    private var finished = false
    private var watcher: DispatchSourceRead?
    private var disconnectHandler: (@Sendable () -> Void)?
    private let onClose: @Sendable () -> Void

    init(fd: Int32, onClose: @escaping @Sendable () -> Void) {
        self.fd = fd
        self.onClose = onClose
        peerPID = AgentPeer.pid(ofSocket: fd)
    }

    public func reply(_ response: AgentResponse) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let watcher = watcher
        self.watcher = nil
        disconnectHandler = nil
        lock.unlock()
        let data = response.encodedLine()
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written <= 0 { break }
                offset += written
            }
        }
        if let watcher {
            watcher.cancel() // the cancel handler closes the descriptor
        } else {
            close(fd)
            onClose()
        }
    }

    /// Called at most once if the peer hangs up before a reply (e.g. the CLI was interrupted).
    public func onDisconnect(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, watcher == nil else { return }
        disconnectHandler = handler
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        let fd = fd
        let onClose = onClose
        // Strong capture: the cycle ends when the source is cancelled and drops its handlers.
        source.setEventHandler {
            var byte: UInt8 = 0
            guard recv(fd, &byte, 1, 0) <= 0 else { return } // stray bytes after the request are discarded
            self.lock.lock()
            guard !self.finished else { self.lock.unlock(); return }
            self.finished = true
            let handler = self.disconnectHandler
            self.disconnectHandler = nil
            self.watcher = nil
            self.lock.unlock()
            source.cancel()
            handler?()
        }
        source.setCancelHandler {
            close(fd)
            onClose()
        }
        watcher = source
        source.resume()
    }
}

public final class AgentSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Result<AgentRequest, AgentResponse>, AgentConnection) -> Void

    public let path: String
    private let limits: AgentSocketLimits
    private let handler: Handler
    private let queue = DispatchQueue(label: "app.anahtar.agent-socket")
    private let lock = NSLock()
    private var listenSource: DispatchSourceRead?
    private var socketInode: ino_t?
    private var activeConnections = 0

    public init(path: String, limits: AgentSocketLimits = .production, handler: @escaping Handler) {
        self.path = path
        self.limits = limits
        self.handler = handler
    }

    /// Creates the parent directory (0700 when new) and the socket (0600). Refuses to replace
    /// a path that another live server answers on or that is not a socket.
    public func start() throws {
        // A peer that hangs up must cost an EPIPE, never the process: SO_NOSIGPIPE alone still let SIGPIPE through.
        signal(SIGPIPE, SIG_IGN)
        guard listenSource == nil else { return }
        var address = sockaddr_un()
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw AgentSocketError.pathTooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes)
        }

        let directory = (path as NSString).deletingLastPathComponent
        if !FileManager.default.fileExists(atPath: directory) {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try removeStaleSocket(address: address)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentSocketError.system("socket", errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw AgentSocketError.system("bind", code)
        }
        // shortcut: chmod follows bind, so the socket is briefly umask-default; the 0700 parent covers the default path.
        guard chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            unlink(path)
            throw AgentSocketError.system("listen", code)
        }
        var info = stat()
        socketInode = stat(path, &info) == 0 ? info.st_ino : nil
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending(listenFD: fd) }
        source.setCancelHandler { close(fd) }
        listenSource = source
        source.resume()
    }

    /// Stops accepting and removes the socket file if it is still ours. Accepted connections
    /// finish on their own (the app replies `locked` to anything still pending).
    public func stop() {
        guard let source = listenSource else { return }
        listenSource = nil
        source.cancel()
        var info = stat()
        if let socketInode, stat(path, &info) == 0, info.st_ino == socketInode {
            unlink(path)
        }
        socketInode = nil
    }

    public var isRunning: Bool { listenSource != nil }

    private func removeStaleSocket(address: sockaddr_un) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw AgentSocketError.notASocket }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw AgentSocketError.system("socket", errno) }
        // Closing a probe that reached a live server can raise SIGPIPE, which would kill the app.
        var on: Int32 = 1
        setsockopt(probe, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        defer { close(probe) }
        var address = address
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if connected == 0 { throw AgentSocketError.alreadyServed }
        unlink(path)
    }

    private func acceptPending(listenFD: Int32) {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var sendTimeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
            lock.lock()
            let admitted = activeConnections < limits.maxConnections
            if admitted { activeConnections += 1 }
            lock.unlock()
            guard admitted else {
                AgentConnection(fd: fd, onClose: {}).reply(.failure(.busy, "Too many Anahtar requests at once."))
                continue
            }
            let connection = AgentConnection(fd: fd, onClose: { [weak self] in self?.connectionClosed() })
            let limits = limits
            let handler = handler
            DispatchQueue.global().async {
                handler(Self.readRequest(fd: fd, limits: limits), connection)
            }
        }
    }

    private func connectionClosed() {
        lock.lock()
        activeConnections -= 1
        lock.unlock()
    }

    static func readRequest(fd: Int32, limits: AgentSocketLimits) -> Result<AgentRequest, AgentResponse> {
        var buffer = Data()
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(limits.requestTimeoutMilliseconds) * 1_000_000
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return .failure(.failure(.bad_request, "Request timed out.")) }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Int32((deadline - now) / 1_000_000) + 1)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return .failure(.failure(.bad_request, "Request timed out.")) }
            let count = recv(fd, &chunk, chunk.count, 0)
            guard count > 0 else { return .failure(.failure(.bad_request, "Connection closed before a full request.")) }
            buffer.append(contentsOf: chunk[0..<count])
            if let newline = buffer.firstIndex(of: 0x0A) {
                guard newline <= limits.maxRequestBytes else { break }
                guard let request = try? JSONDecoder().decode(AgentRequest.self, from: buffer[..<newline]) else {
                    return .failure(.failure(.bad_request, "Request is not valid JSON."))
                }
                guard request.v == 1 else { return .failure(.failure(.bad_request, "Unsupported protocol version.")) }
                return .success(request)
            }
            if buffer.count > limits.maxRequestBytes { break }
        }
        return .failure(.failure(.bad_request, "Request is too large."))
    }
}

extension AgentResponse: Error {}
