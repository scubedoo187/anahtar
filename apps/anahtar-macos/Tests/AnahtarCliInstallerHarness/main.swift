import Foundation
import AnahtarCliInstaller

@main
struct AnahtarCliInstallerHarness {
    static func main() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("anahtar-cli-installer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try testInstallStatusUninstall(root)
            try testConflictIsNeverReplaced(root)
            try testReinstallRepointsOwnLink(root)
            try testCanWrite(root)
            try testQuotingAndHints()
            try testAdminCommandsRunThroughOsascript(root)
            print("CLI installer harness: 6 passed")
        } catch {
            fputs("CLI installer harness failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func makeCli(_ root: URL, app: String) throws -> URL {
        let helpers = root.appendingPathComponent("\(app).app/Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let cli = helpers.appendingPathComponent("anahtar")
        FileManager.default.createFile(atPath: cli.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        return cli
    }

    private static func testInstallStatusUninstall(_ root: URL) throws {
        let base = root.appendingPathComponent("basic")
        let cli = try makeCli(base, app: "Anahtar")
        let bin = base.appendingPathComponent("missing/bin")
        try expect(CliInstaller.status(linkDirs: [bin]) == .notInstalled, "nothing installed")
        try expect(CliInstaller.bundledCli(in: base.appendingPathComponent("Anahtar.app")) == cli, "bundled cli found")
        try expect(CliInstaller.bundledCli(in: base) == nil, "no cli outside app")

        let link = try CliInstaller.install(cli: cli, into: bin)
        try expect(CliInstaller.status(linkDirs: [bin]) == .installed(link: link, target: cli.path), "installed after link")
        try expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == cli.path, "link target")

        try expect(CliInstaller.uninstall(linkDirs: [bin]).isEmpty, "uninstall removes link")
        try expect(CliInstaller.status(linkDirs: [bin]) == .notInstalled, "gone after uninstall")
    }

    private static func testConflictIsNeverReplaced(_ root: URL) throws {
        let base = root.appendingPathComponent("conflict")
        let cli = try makeCli(base, app: "Anahtar")
        let plain = base.appendingPathComponent("plain")
        let foreignLink = base.appendingPathComponent("foreignlink")
        let ours = base.appendingPathComponent("ours")
        for dir in [plain, foreignLink, ours] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let plainFile = plain.appendingPathComponent("anahtar")
        FileManager.default.createFile(atPath: plainFile.path, contents: Data("other tool".utf8))
        try FileManager.default.createSymbolicLink(
            atPath: foreignLink.appendingPathComponent("anahtar").path,
            withDestinationPath: "/opt/somewhere/anahtar"
        )

        try expect(CliInstaller.status(linkDirs: [plain]) == .conflict(plainFile), "plain file conflicts")
        try expect(CliInstaller.status(linkDirs: [foreignLink]) == .conflict(foreignLink.appendingPathComponent("anahtar")), "foreign link conflicts")
        do {
            try CliInstaller.install(cli: cli, into: plain)
            throw HarnessError.failed("install over a foreign file must fail")
        } catch let error as CliInstallerError {
            try expect(error == .conflict(plainFile), "conflict error")
        }
        try expect(try String(contentsOf: plainFile, encoding: .utf8) == "other tool", "foreign file untouched")

        let link = try CliInstaller.install(cli: cli, into: ours)
        try expect(CliInstaller.status(linkDirs: [plain, ours]) == .installed(link: link, target: cli.path), "ours wins over conflict")
        _ = CliInstaller.uninstall(linkDirs: [plain, foreignLink, ours])
        try expect(FileManager.default.fileExists(atPath: plainFile.path), "uninstall keeps foreign file")
        try expect((try? FileManager.default.destinationOfSymbolicLink(atPath: foreignLink.appendingPathComponent("anahtar").path)) != nil, "uninstall keeps foreign link")
        try expect(CliInstaller.ownedLinks(in: [ours]).isEmpty, "own link removed")
    }

    private static func testReinstallRepointsOwnLink(_ root: URL) throws {
        let base = root.appendingPathComponent("repoint")
        let old = try makeCli(base.appendingPathComponent("dist"), app: "Anahtar")
        let new = try makeCli(base.appendingPathComponent("Applications"), app: "Anahtar")
        let bin = base.appendingPathComponent("bin")
        try CliInstaller.install(cli: old, into: bin)
        let link = try CliInstaller.install(cli: new, into: bin)
        try expect(CliInstaller.status(linkDirs: [bin]) == .installed(link: link, target: new.path), "reinstall points at new app")
    }

    private static func testCanWrite(_ root: URL) throws {
        try expect(CliInstaller.canWrite(root.appendingPathComponent("a/b/c")), "creatable under temp")
        try expect(!CliInstaller.canWrite(URL(fileURLWithPath: "/System/anahtar-test/bin")), "system dir not writable")
    }

    private static func testQuotingAndHints() throws {
        try expect(CliInstaller.shellQuote("it's") == "'it'\\''s'", "single quote escaped")
        let cli = URL(fileURLWithPath: "/Applications/My \"A\" App's.app/Contents/Helpers/anahtar")
        let command = CliInstaller.adminInstallCommand(cli: cli, dir: URL(fileURLWithPath: "/usr/local/bin"))
        try expect(command == "/bin/mkdir -p '/usr/local/bin' && /bin/ln -sfn '/Applications/My \"A\" App'\\''s.app/Contents/Helpers/anahtar' '/usr/local/bin/anahtar'", "install command: \(command)")
        let script = CliInstaller.adminAppleScript("echo \"x\" \\ y")
        try expect(script == "do shell script \"echo \\\"x\\\" \\\\ y\" with administrator privileges", "applescript escaping: \(script)")
        try expect(CliInstaller.adminRemoveCommand(links: [URL(fileURLWithPath: "/a b/anahtar")]) == "/bin/rm -f '/a b/anahtar'", "remove command")

        let local = URL(fileURLWithPath: "/Users/t/.local/bin")
        try expect(CliInstaller.pathContains(local, path: "/usr/bin:/Users/t/.local/bin/"), "path contains (trailing slash)")
        try expect(!CliInstaller.pathContains(local, path: "/usr/bin:/Users/t/.local"), "path lacks dir")
        try expect(CliInstaller.pathHint(for: local, shell: "/bin/zsh", home: "/Users/t") == "export PATH=\"$HOME/.local/bin:$PATH\"", "zsh hint")
        try expect(CliInstaller.pathHint(for: local, shell: "/opt/homebrew/bin/fish", home: "/Users/t") == "fish_add_path ~/.local/bin", "fish hint")
        try expect(CliInstaller.isAnahtarLinkTarget("/Applications/Anahtar.app/Contents/Helpers/anahtar"), "app target")
        try expect(!CliInstaller.isAnahtarLinkTarget("/usr/local/Cellar/anahtar/bin/anahtar"), "foreign target")
    }

    /// Runs the generated AppleScript without the admin clause on a path with quotes and spaces.
    private static func testAdminCommandsRunThroughOsascript(_ root: URL) throws {
        let base = root.appendingPathComponent("osa it's \"quoted\" \\ dir")
        let cli = try makeCli(base, app: "Anahtar")
        let bin = base.appendingPathComponent("new bin")
        func osascript(_ shell: String) throws {
            let script = CliInstaller.adminAppleScript(shell).replacingOccurrences(of: " with administrator privileges", with: "")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            try process.run()
            process.waitUntilExit()
            try expect(process.terminationStatus == 0, "osascript failed for: \(script)")
        }
        try osascript(CliInstaller.adminInstallCommand(cli: cli, dir: bin))
        let link = bin.appendingPathComponent("anahtar")
        try expect(CliInstaller.status(linkDirs: [bin]) == .installed(link: link, target: cli.path), "osascript install links")
        try osascript(CliInstaller.adminRemoveCommand(links: [link]))
        try expect(CliInstaller.status(linkDirs: [bin]) == .notInstalled, "osascript remove unlinks")
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw HarnessError.failed(message) }
    }

    private enum HarnessError: Error, CustomStringConvertible {
        case failed(String)
        var description: String {
            switch self { case .failed(let message): message }
        }
    }
}
