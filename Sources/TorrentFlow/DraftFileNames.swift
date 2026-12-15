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

    /// Check every managed path, including skipped files: torrent pieces may span file boundaries.
    static func firstIssue(in files: [(index: Int, path: String, name: String)], overrides: [Int: String]) -> Issue? {
        var destinations: [String: Int] = [:]
        for file in files {
            let name = overrides[file.index] ?? file.name
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty(file.index) }
            if name == "." || name == ".." || name.contains("/") || name.contains(":") || name.unicodeScalars.contains(where: { $0.value == 0 }) {
                return .invalid(file.index)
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
