import Darwin
import Foundation
import AnahtarAgentIpc

struct HarnessFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw HarnessFailure(description: message) }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// Minimal blocking client: connect, send bytes, optionally read one line.
struct Client {
    let fd: Int32

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try expect(result == 0, "connect failed: \(errno)")
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func send(_ text: String) {
        _ = text.withCString { Darwin.write(fd, $0, strlen($0)) }
    }

    func send(_ data: Data) {
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
    }

    func readJSON() throws -> [String: Any] {
        var data = Data()
        var byte: UInt8 = 0
        while recv(fd, &byte, 1, 0) == 1 {
            if byte == 0x0A { break }
            data.append(byte)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HarnessFailure(description: "response was not a JSON object")
        }
        return object
    }

    func close() { Darwin.close(fd) }
}

func errorKind(_ response: [String: Any]) -> String? {
    (response["error"] as? [String: Any])?["kind"] as? String
}

func temporaryDirectory() -> String {
    // Short path: sun_path is limited to 104 bytes.
    let path = "/tmp/anahtar-agent-harness-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
    return path
}

func testRefParsing() throws {
    let path = AgentSecretRef.parse("anahtar://General/Web/Github Test/password")
    try expect(path == AgentSecretRef(target: .path(group: "General/Web", title: "Github Test"), field: .password), "group path ref")
    let titleOnly = AgentSecretRef.parse("anahtar://Duplicate Title/username")
    try expect(titleOnly == AgentSecretRef(target: .path(group: nil, title: "Duplicate Title"), field: .username), "title-only ref")
    let id = AgentSecretRef.parse("anahtar://3F2504E0-4F89-11D3-9A0C-0305E82C3301/totp")
    try expect(id == AgentSecretRef(target: .id("3f2504e0-4f89-11d3-9a0c-0305e82c3301"), field: .totp), "uuid ref lowercased")
    let encoded = AgentSecretRef.parse("anahtar://Web/a%2Fb/url")
    try expect(encoded == AgentSecretRef(target: .path(group: "Web", title: "a/b"), field: .url), "percent-encoded title")
    for bad in ["", "anahtar://", "anahtar://password", "anahtar://Web/GitHub/secret", "https://Web/GitHub/password", "anahtar://Web//password", "anahtar://Web/GitHub/"] {
        try expect(AgentSecretRef.parse(bad) == nil, "rejects \(bad)")
    }
}

func testResolver() throws {
    let entries = [
        AgentEntryRecord(id: "a", groupPath: "General/Web", title: "Duplicate Title"),
        AgentEntryRecord(id: "b", groupPath: "General/Email", title: "Duplicate Title"),
        AgentEntryRecord(id: "c", groupPath: "", title: "Root Item"),
    ]
    try expect(AgentEntryResolver.resolve(.path(group: "General/Web", title: "Duplicate Title"), in: entries) == .found("a"), "group disambiguates")
    try expect(AgentEntryResolver.resolve(.path(group: nil, title: "Root Item"), in: entries) == .found("c"), "title anywhere")
    try expect(AgentEntryResolver.resolve(.path(group: "General", title: "Root Item"), in: entries) == .notFound, "wrong group")
    try expect(AgentEntryResolver.resolve(.id("b"), in: entries) == .found("b"), "by id")
    guard case let .ambiguous(candidates) = AgentEntryResolver.resolve(.path(group: nil, title: "Duplicate Title"), in: entries) else {
        throw HarnessFailure(description: "duplicate title must be ambiguous")
    }
    try expect(candidates.map(\.path) == ["General/Web/Duplicate Title", "General/Email/Duplicate Title"], "candidate paths")
}

func testGrantsAndProgram() throws {
    var grants = AgentGrantStore()
    let key = AgentGrantStore.key(entryID: "a", field: .password, program: "/usr/local/bin/claude")
    let now = Date()
    grants.grant(key, until: now.addingTimeInterval(600))
    try expect(grants.isGranted(key, now: now), "grant active")
    try expect(!grants.isGranted(AgentGrantStore.key(entryID: "a", field: .username, program: "/usr/local/bin/claude"), now: now), "field is part of the key")
    try expect(!grants.isGranted(key, now: now.addingTimeInterval(601)), "grant expires")
    grants.grant(key, until: now.addingTimeInterval(600))
    grants.clear()
    try expect(!grants.isGranted(key, now: now), "clear drops grants")

    let chain = [
        AgentProcess(pid: 10, path: "/usr/local/bin/anahtar"),
        AgentProcess(pid: 9, path: "/bin/zsh"),
        AgentProcess(pid: 8, path: "/opt/claude/claude"),
        AgentProcess(pid: 7, path: "/Applications/Terminal.app/Contents/MacOS/Terminal"),
    ]
    try expect(AgentPeer.requestingProgram(chain)?.name == "claude", "skips CLI and shell")
    try expect(AgentPeer.displayChain(chain) == "anahtar ← zsh ← claude ← Terminal", "display chain")
    try expect(AgentPeer.requestingProgram(Array(chain.prefix(2)))?.name == "anahtar", "falls back to the peer")
    let versioned = AgentProcess(pid: 6, path: "/Users/u/.local/share/claude/versions/2.1.345")
    try expect(versioned.displayName == "claude", "version-named binary shows its tool name: \(versioned.displayName)")
    try expect(AgentProcess(pid: 5, path: "/bin/zsh").displayName == "zsh", "plain names unchanged")
    let own = AgentPeer.processChain(pid: getpid())
    try expect(own.first?.name == "AnahtarAgentIpcHarness" && own.count <= 5, "own process chain: \(own.map(\.name))")
}

func withServer(
    limits: AgentSocketLimits = .production,
    handler: @escaping AgentSocketServer.Handler,
    body: (AgentSocketServer) throws -> Void
) throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let server = AgentSocketServer(path: directory + "/agent.sock", limits: limits, handler: handler)
    try server.start()
    defer { server.stop() }
    try body(server)
}

func testRoundTripPermissionsAndPeer() throws {
    let seenPID = Box<Int32?>(nil)
    try withServer(handler: { result, connection in
        seenPID.value = connection.peerPID
        switch result {
        case let .success(request) where request.op == "status":
            connection.reply(.status(unlocked: true, vault: "phase3.kdbx"))
        case .success:
            connection.reply(.value("s3cret", entryID: "a", field: .password))
        case let .failure(response):
            connection.reply(response)
        }
    }) { server in
        let directory = (server.path as NSString).deletingLastPathComponent
        let socketMode = try FileManager.default.attributesOfItem(atPath: server.path)[.posixPermissions] as? Int
        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory)[.posixPermissions] as? Int
        try expect(socketMode == 0o600, "socket mode \(String(socketMode ?? 0, radix: 8))")
        try expect(directoryMode == 0o700, "directory mode \(String(directoryMode ?? 0, radix: 8))")

        let client = try Client(path: server.path)
        client.send(#"{"v":1,"op":"status"}"# + "\n")
        let status = try client.readJSON()
        client.close()
        try expect((status["status"] as? [String: Any])?["vault"] as? String == "phase3.kdbx", "status round trip")
        try expect(seenPID.value == getpid(), "peer pid is our pid")

        let read = try Client(path: server.path)
        read.send(#"{"v":1,"op":"read","ref":"anahtar://Web/GitHub/password","client":{"name":"anahtar","version":"0.1.0","purpose":"read"}}"# + "\n")
        let value = try read.readJSON()
        read.close()
        try expect(value["value"] as? String == "s3cret" && value["field"] as? String == "password", "read round trip")
    }
}

func testBadRequests() throws {
    let limits = AgentSocketLimits(maxRequestBytes: 256, requestTimeoutMilliseconds: 150, maxConnections: 4)
    let handled = Box(0)
    try withServer(limits: limits, handler: { result, connection in
        switch result {
        case .success: handled.value += 1; connection.reply(.status(unlocked: true, vault: nil))
        case let .failure(response): connection.reply(response)
        }
    }) { server in
        let oversized = try Client(path: server.path)
        oversized.send(Data(repeating: 0x78, count: 600))
        try expect(errorKind(try oversized.readJSON()) == "bad_request", "oversized rejected")
        oversized.close()

        let slow = try Client(path: server.path)
        slow.send("{")
        try expect(errorKind(try slow.readJSON()) == "bad_request", "incomplete request times out")
        slow.close()

        let garbage = try Client(path: server.path)
        garbage.send("not json\n")
        try expect(errorKind(try garbage.readJSON()) == "bad_request", "invalid JSON rejected")
        garbage.close()

        let version = try Client(path: server.path)
        version.send(#"{"v":2,"op":"status"}"# + "\n")
        try expect(errorKind(try version.readJSON()) == "bad_request", "unknown version rejected")
        version.close()
        try expect(handled.value == 0, "bad requests never reach the app")
    }
}

func testDisconnectAndLateReply() throws {
    let pending = Box<AgentConnection?>(nil)
    let disconnected = DispatchSemaphore(value: 0)
    try withServer(handler: { _, connection in
        connection.onDisconnect { disconnected.signal() }
        pending.value = connection
    }) { server in
        let client = try Client(path: server.path)
        client.send(#"{"v":1,"op":"read","ref":"anahtar://a/password"}"# + "\n")
        Thread.sleep(forTimeInterval: 0.2)
        client.close()
        try expect(disconnected.wait(timeout: .now() + 2) == .success, "disconnect reported")
        pending.value?.reply(.failure(.denied, "late")) // must be a harmless no-op
    }
}

func testStopAndStaleSocket() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let path = directory + "/agent.sock"
    let handler: AgentSocketServer.Handler = { _, connection in connection.reply(.status(unlocked: true, vault: nil)) }
    let first = AgentSocketServer(path: path, handler: handler)
    try first.start()
    let second = AgentSocketServer(path: path, handler: handler)
    do {
        try second.start()
        throw HarnessFailure(description: "second server must not steal a live socket")
    } catch AgentSocketError.alreadyServed {}
    first.stop()
    try expect(!FileManager.default.fileExists(atPath: path), "stop removes the socket")

    // A socket left by a crashed app is replaced.
    let stale = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    close(stale)
    try second.start()
    let client = try Client(path: path)
    client.send(#"{"v":1,"op":"status"}"# + "\n")
    try expect(try client.readJSON()["ok"] as? Bool == true, "restarted over stale socket")
    client.close()
    second.stop()

    FileManager.default.createFile(atPath: path, contents: Data())
    do {
        try second.start()
        throw HarnessFailure(description: "must not replace a regular file")
    } catch AgentSocketError.notASocket {}
}

@main
struct AnahtarAgentIpcHarness {
    static func main() {
        let tests: [(String, () throws -> Void)] = [
            ("ref parsing", testRefParsing),
            ("resolver", testResolver),
            ("grants and program", testGrantsAndProgram),
            ("round trip", testRoundTripPermissionsAndPeer),
            ("bad requests", testBadRequests),
            ("disconnect", testDisconnectAndLateReply),
            ("stop and stale socket", testStopAndStaleSocket),
        ]
        for (name, test) in tests {
            do {
                try test()
            } catch {
                fputs("Agent IPC harness failed in \(name): \(error)\n", stderr)
                exit(1)
            }
        }
        print("Agent IPC harness: \(tests.count) passed")
    }
}
