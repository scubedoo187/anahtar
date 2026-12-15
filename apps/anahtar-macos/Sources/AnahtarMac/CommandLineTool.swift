import Foundation
import AnahtarCliInstaller

/// Install state of the `anahtar` command (plan D2–D4), shared by Settings and the unlock screen.
@MainActor
final class CommandLineToolModel: ObservableObject {
    static let shared = CommandLineToolModel()
    static let cardDismissedKey = "AnahtarCliCardDismissed"

    @Published private(set) var status: CliLinkStatus = .notInstalled
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var pathHint: String?
    /// `anahtar unlock` session length, read from and written to the CLI config (plan S2).
    @Published private(set) var sessionMinutes = 240

    let bundledCli = CliInstaller.bundledCli(in: Bundle.main.bundleURL)
    /// Test hook: link only into this directory (no admin prompt, no fallback).
    private let overrideDir = ProcessInfo.processInfo.environment["ANAHTAR_CLI_LINK_DIR"].map { URL(fileURLWithPath: $0) }
    private let systemDir = URL(fileURLWithPath: "/usr/local/bin")
    private let userDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")

    private var linkDirs: [URL] { overrideDir.map { [$0] } ?? [systemDir, userDir] }

    var isInstalled: Bool {
        if case .installed = status { return true }
        return false
    }

    var statusText: String {
        if bundledCli == nil { return L10n.text("cli.unavailable") }
        switch status {
        case .installed(let link, _): return L10n.format("cli.status_installed", link.path)
        case .notInstalled: return L10n.text("cli.status_not_installed")
        case .conflict(let path): return L10n.format("cli.status_conflict", path.path)
        }
    }

    func refresh() {
        status = CliInstaller.status(linkDirs: linkDirs)
    }

    /// Picker choices in minutes; a value set from Terminal (say 90) stays selectable.
    var sessionChoices: [Int] {
        let presets = [60, 120, 240, 480, 720]
        return presets.contains(sessionMinutes) ? presets : (presets + [sessionMinutes]).sorted()
    }

    func refreshSessionLength() {
        guard let cli = bundledCli else { return }
        Task.detached {
            let output = Self.run(cli.path, ["config", "get", "session-ttl"], timeout: 5)
            guard let minutes = output.flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { return }
            await MainActor.run { self.sessionMinutes = minutes }
        }
    }

    func setSessionLength(minutes: Int) {
        guard let cli = bundledCli, minutes != sessionMinutes else { return }
        let previous = sessionMinutes
        sessionMinutes = minutes
        let length = minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
        Task.detached {
            let saved = Self.run(cli.path, ["config", "set", "session-ttl", length], timeout: 5) != nil
            guard !saved else { return }
            await MainActor.run {
                self.sessionMinutes = previous
                self.message = L10n.text("cli.session_length_failed")
            }
        }
    }

    func install() {
        guard let cli = bundledCli, !busy else { return }
        begin()
        let dirs = (override: overrideDir, system: systemDir, user: userDir)
        Task.detached {
            let outcome = Self.performInstall(cli: cli, override: dirs.override, system: dirs.system, user: dirs.user)
            await self.finish(outcome)
        }
    }

    func uninstall() {
        guard !busy else { return }
        begin()
        let dirs = linkDirs
        Task.detached {
            let outcome = Self.performUninstall(linkDirs: dirs)
            await self.finish(outcome)
        }
    }

    private func begin() {
        busy = true
        message = nil
        pathHint = nil
    }

    private func finish(_ outcome: Outcome) {
        busy = false
        refresh()
        switch outcome {
        case .installed: message = L10n.text("cli.installed")
        case .installedNeedsPath(let dir, let hint):
            message = L10n.format("cli.installed_needs_path", dir.path)
            pathHint = hint
        case .conflict: message = nil // the refreshed status line already says it
        case .installFailed: message = L10n.text("cli.install_failed")
        case .removed: message = L10n.text("cli.removed")
        case .removeFailed: message = L10n.text("cli.remove_failed")
        }
    }

    private enum Outcome: Sendable {
        case installed
        case installedNeedsPath(URL, hint: String)
        case conflict(URL)
        case installFailed
        case removed
        case removeFailed
    }

    // MARK: Blocking work (runs off the main actor)

    private nonisolated static func performInstall(cli: URL, override: URL?, system: URL, user: URL) -> Outcome {
        if let override {
            return link(cli, into: override) ?? .installed
        }
        if case .conflict(let path) = CliInstaller.status(linkDirs: [system]) {
            return .conflict(path)
        }
        // D2: /usr/local/bin directly, then with an admin password, then ~/.local/bin.
        if CliInstaller.canWrite(system), link(cli, into: system) == nil {
            return .installed
        }
        if runAsAdmin(CliInstaller.adminInstallCommand(cli: cli, dir: system)),
           case .installed = CliInstaller.status(linkDirs: [system]) {
            return .installed
        }
        if let failure = link(cli, into: user) { return failure }
        if let path = loginShellPath(), CliInstaller.pathContains(user, path: path) {
            return .installed
        }
        let hint = CliInstaller.pathHint(for: user, shell: loginShell(), home: NSHomeDirectory())
        return .installedNeedsPath(user, hint: hint)
    }

    private nonisolated static func performUninstall(linkDirs: [URL]) -> Outcome {
        let leftover = CliInstaller.uninstall(linkDirs: linkDirs)
        if leftover.isEmpty { return .removed }
        _ = runAsAdmin(CliInstaller.adminRemoveCommand(links: leftover))
        return CliInstaller.ownedLinks(in: leftover.map { $0.deletingLastPathComponent() }).isEmpty ? .removed : .removeFailed
    }

    /// nil on success.
    private nonisolated static func link(_ cli: URL, into dir: URL) -> Outcome? {
        do {
            try CliInstaller.install(cli: cli, into: dir)
            return nil
        } catch CliInstallerError.conflict(let path) {
            return .conflict(path)
        } catch {
            return .installFailed
        }
    }

    /// Shows the macOS administrator password prompt; false if cancelled or failed.
    private nonisolated static func runAsAdmin(_ shellCommand: String) -> Bool {
        run("/usr/bin/osascript", ["-e", CliInstaller.adminAppleScript(shellCommand)], timeout: 300) != nil
    }

    private nonisolated static func loginShell() -> String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            return String(cString: shell)
        }
        return "/bin/zsh"
    }

    private nonisolated static func loginShellPath() -> String? {
        // Last line: login scripts may print banners before it.
        run(loginShell(), ["-l", "-c", "printenv PATH"], timeout: 5)?
            .split(separator: "\n").last.map(String.init)
    }

    /// Stdout when the process exits 0 within `timeout` seconds.
    private nonisolated static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        // shortcut: read after exit, fine for outputs under the 64 KiB pipe buffer (PATH, osascript).
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
