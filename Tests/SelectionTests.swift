import Foundation

@main struct SelectionTests {
    static func main() {
        let cases: [(String?, [String], String?)] = [
            (nil, [], nil), (nil, ["a"], "a"), (nil, ["a", "b"], "a"),
            ("b", ["a", "b"], "b"), ("removed", ["a", "b"], "a"),
            ("a", [], nil), ("a", ["b"], "b"), ("b", ["b", "a"], "b")
        ]
        for (selected, visible, expected) in cases {
            precondition(TransferSelection.resolve(selected, visibleIDs: visible) == expected)
        }
        testDraftNames()
        testMemo()
        print("PASS: \(cases.count) selection checks (restore, remove, filter, empty list)")
    }

    private static func testMemo() {
        let memo = SnapshotMemo<[String]>()
        var calls = 0
        func projected(_ rows: [String]) -> [String] {
            memo.value { calls += 1; return rows }
        }
        precondition(projected(["a", "b"]) == ["a", "b"])
        precondition(projected(["unused"]) == ["a", "b"] && calls == 1)
        memo.invalidate()
        precondition(projected([]).isEmpty && calls == 2)
        precondition(projected(["unused"]).isEmpty && calls == 2)
        memo.invalidate()
        precondition(projected(["new"]) == ["new"] && calls == 3)
        print("PASS: single-generation list projection cache, including empty results")
    }

    private static func testDraftNames() {
        let font = (17, "Torrent/Bonus/Fonts/Smudger LET Plain:1.0.ttf", "Smudger LET Plain:1.0.ttf")
        let movie = (23, "Torrent/Video.mkv", "Video.mkv")
        let otherFont = (42, "Torrent/Bonus/Fonts/Other.ttf", "Other.ttf")
        let files = [movie, font, otherFont]
        precondition(DraftFileNames.firstIssue(in: files, overrides: [:]) == .invalid(17))
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: " "]) == .empty(17))
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: ".."]) == .invalid(17))
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "folder/file.ttf"]) == .invalid(17))
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "OTHER.ttf"]) == .duplicate(first: 17, second: 42))
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "OTHER.ttf"])?.fileIndex == 42)
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "Smudger LET Plain-1.0.ttf"]) == nil)
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "Video.mkv"]) == nil)
        precondition(DraftFileNames.firstIssue(in: files, overrides: [:], skipped: [17]) == nil)
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "bad:name.ttf"], skipped: [17]) == .invalid(17))
        precondition(DraftFileNames.firstIssue(in: files, overrides: [17: "Other.ttf"], skipped: [17]) == .duplicate(first: 17, second: 42))
        print("PASS: blocked file indexes, skipped originals, nested paths and rename validation")
    }
}
