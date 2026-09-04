import Foundation

public enum EntryDestinationPolicy {
    public static func normalizedPath(_ path: String, rootPath: String?) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let root = rootPath?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? "Root"
        if trimmed == root {
            return ""
        }
        let rootPrefix = "\(root)/"
        if trimmed.hasPrefix(rootPrefix) {
            return String(trimmed.dropFirst(rootPrefix.count))
        }
        return trimmed
    }

    public static func availablePaths(_ paths: [String], rootPath: String?) -> [String] {
        Array(Set(paths.map { normalizedPath($0, rootPath: rootPath) }.filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func preferredPath(selectedPath: String?, availablePaths: [String]) -> String? {
        if let selectedPath, availablePaths.contains(selectedPath) {
            return selectedPath
        }
        if availablePaths.contains("General/Web") {
            return "General/Web"
        }
        return availablePaths.first
    }
}
