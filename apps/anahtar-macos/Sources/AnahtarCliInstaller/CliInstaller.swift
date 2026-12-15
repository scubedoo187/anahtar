import Foundation

public enum CliLinkStatus: Equatable, Sendable {
    case installed(link: URL, target: String)
    case notInstalled
    case conflict(URL)
}

public enum CliInstallerError: Error, Equatable {
    case conflict(URL)
}

/// Manages the `anahtar` symlink that points at the CLI bundled in `Anahtar.app/Contents/Helpers`.
/// Only links that point into an Anahtar app bundle are ever replaced or removed (plan D3).
public enum CliInstaller {
    public static let commandName = "anahtar"
    static let bundledSuffix = ".app/Contents/Helpers/anahtar"

    public static func isAnahtarLinkTarget(_ target: String) -> Bool {
        target.hasSuffix(bundledSuffix)
    }

    /// The bundled CLI inside an app bundle, or nil when not running from an `.app` (e.g. `swift run`).
    public static func bundledCli(in bundleURL: URL) -> URL? {
        let url = bundleURL.appendingPathComponent("Contents/Helpers/anahtar")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// First Anahtar link found wins; otherwise the first unrelated `anahtar` file is a conflict.
    public static func status(linkDirs: [URL]) -> CliLinkStatus {
        var firstConflict: URL?
        for dir in linkDirs {
            let link = dir.appendingPathComponent(commandName)
            switch entry(at: link) {
            case .none: continue
            case .ours(let target): return .installed(link: link, target: target)
            case .foreign: if firstConflict == nil { firstConflict = link }
            }
        }
        return firstConflict.map(CliLinkStatus.conflict) ?? .notInstalled
    }

    /// Creates `dir` if needed and points `dir/anahtar` at `cli`, replacing only an earlier Anahtar link.
    @discardableResult
    public static func install(cli: URL, into dir: URL) throws -> URL {
        let link = dir.appendingPathComponent(commandName)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        switch entry(at: link) {
        case .none: break
        case .ours: try FileManager.default.removeItem(at: link)
        case .foreign: throw CliInstallerError.conflict(link)
        }
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: cli.path)
        return link
    }

    /// Anahtar links in `linkDirs` (the only files `uninstall` may remove).
    public static func ownedLinks(in linkDirs: [URL]) -> [URL] {
        linkDirs.map { $0.appendingPathComponent(commandName) }.filter {
            if case .ours = entry(at: $0) { return true }
            return false
        }
    }

    /// Removes the Anahtar links it can; returns the ones it could not remove (e.g. root-owned dir).
    public static func uninstall(linkDirs: [URL]) -> [URL] {
        ownedLinks(in: linkDirs).filter { (try? FileManager.default.removeItem(at: $0)) == nil }
    }

    /// Whether `dir` can be written now, or created under a writable existing ancestor.
    public static func canWrite(_ dir: URL) -> Bool {
        var probe = dir
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent == probe { return false }
            probe = parent
        }
        return FileManager.default.isWritableFile(atPath: probe.path)
    }

    // MARK: Admin shell commands (run by the app through osascript)

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static func adminInstallCommand(cli: URL, dir: URL) -> String {
        let link = dir.appendingPathComponent(commandName)
        return "/bin/mkdir -p \(shellQuote(dir.path)) && /bin/ln -sfn \(shellQuote(cli.path)) \(shellQuote(link.path))"
    }

    public static func adminRemoveCommand(links: [URL]) -> String {
        "/bin/rm -f " + links.map { shellQuote($0.path) }.joined(separator: " ")
    }

    public static func adminAppleScript(_ shellCommand: String) -> String {
        "do shell script \(appleScriptString(shellCommand)) with administrator privileges"
    }

    // MARK: PATH

    public static func pathContains(_ dir: URL, path: String) -> Bool {
        let wanted = dir.standardizedFileURL.path
        return path.split(separator: ":").contains { URL(fileURLWithPath: String($0)).standardizedFileURL.path == wanted }
    }

    /// The one line the user adds to their shell config so `dir` is on PATH.
    public static func pathHint(for dir: URL, shell: String, home: String) -> String {
        let shown = dir.path.hasPrefix(home + "/") ? "$HOME" + dir.path.dropFirst(home.count) : dir.path
        if shell.hasSuffix("/fish") {
            return "fish_add_path \(shown.replacingOccurrences(of: "$HOME", with: "~"))"
        }
        return "export PATH=\"\(shown):$PATH\""
    }

    // MARK: Private

    private enum Entry { case none, ours(String), foreign }

    private static func entry(at link: URL) -> Entry {
        let manager = FileManager.default
        if let target = try? manager.destinationOfSymbolicLink(atPath: link.path) {
            return isAnahtarLinkTarget(target) ? .ours(target) : .foreign
        }
        // fileExists follows links, so a dangling foreign link is caught above.
        return manager.fileExists(atPath: link.path) ? .foreign : .none
    }
}
