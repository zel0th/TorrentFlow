import Foundation

enum TransferSelection {
    /// Keep the user's visible selection, otherwise select the first visible task.
    static func resolve(_ selectedID: String?, visibleIDs: [String]) -> String? {
        if let selectedID, visibleIDs.contains(selectedID) { return selectedID }
        return visibleIDs.first
    }
}

/// One cached generation, confined to its owning store (MainActor in production).
/// Unlike an unbounded key cache, invalidate releases the old projection immediately.
final class SnapshotMemo<Value> {
    private var cached: Value?
    func value(_ compute: () -> Value) -> Value {
        if let cached { return cached }
        let result = compute()
        cached = result
        return result
    }
    func invalidate() { cached = nil }
}
