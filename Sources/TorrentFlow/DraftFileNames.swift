import Foundation

enum DraftFileNames {
    enum Issue: Equatable {
        case empty(Int)
        case invalid(Int)
        case duplicate(first: Int, second: Int)

        var fileIndex: Int {
            switch self {
            case .empty(let index), .invalid(let index): index
            case .duplicate(_, let second): second
            }
        }
    }

    /// Unchanged names from the torrent don't need editing when the file is skipped.
    /// Still check collisions for all destinations and validate every explicit rename.
    static func firstIssue(in files: [(index: Int, path: String, name: String)], overrides: [Int: String], skipped: Set<Int> = []) -> Issue? {
        var destinations: [String: Int] = [:]
        for file in files {
            let name = overrides[file.index] ?? file.name
            if !skipped.contains(file.index) || overrides[file.index] != nil {
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty(file.index) }
                if name == "." || name == ".." || name.contains("/") || name.contains(":") || name.unicodeScalars.contains(where: { $0.value == 0 }) {
                    return .invalid(file.index)
                }
            }
            let parent = (file.path as NSString).deletingLastPathComponent
            let fullPath = parent.isEmpty ? name : parent + "/" + name
            let key = fullPath.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if let other = destinations[key] { return .duplicate(first: other, second: file.index) }
            destinations[key] = file.index
        }
        return nil
    }
}
