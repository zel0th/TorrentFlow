import Darwin
import Foundation

/// The benchmark compiles production Store.swift projection methods/property
/// observers verbatim into a test-only @MainActor facade. The app's engine is
/// never initialized. Actual Models/Workload/Localization are compiled too.
@main struct TransferProjectionBenchmark {
    static func cpu() -> Double {
        var info = rusage(); getrusage(RUSAGE_SELF, &info)
        return Double(info.ru_utime.tv_sec + info.ru_stime.tv_sec)
            + Double(info.ru_utime.tv_usec + info.ru_stime.tv_usec) / 1e6
    }
    static func fixture(_ count: Int, revision: Int) -> [Transfer] {
        let names = ["Alpha", "alpha", "Ёж", "еж", "Café", "Бета", "Zebra", "éclair", "シリーズ", "Alpha"]
        let phases = ["downloading", "seeding", "paused", "checking", "error", "metadata"]
        // Identical names and queue positions deliberately exercise stable ID ties.
        return (0..<count).compactMap { i in
            if revision == 1 && i == 7 { return nil }
            let label = names[i % names.count] + " " + String(i % 95)
            let files = (0..<8).map { f in
                TorrentFile(index: f, path: "Synthetic/\(i)/file-\(f).bin", size: 8192,
                    done: Int64((i+f+revision)%8192), priority: 4, padding: false, symlink: false)
            }
            let phase = phases[(i + (revision == 1 && i % 11 == 0 ? 1 : 0)) % phases.count]
            var transfer = Transfer(id: "fixture-\(i)", draft: i % 19 == 0, name: revision == 1 && i == 11 ? "Renamed 2" : label,
                phase: phase, hasMetadata: phase != "metadata", hasKnownPeers: i % 3 == 0,
                size: 65536, wanted: 65536, done: Int64(i+revision),
                downloadRate: phase == "downloading" ? Int64(i+revision) : 0,
                uploadRate: phase == "seeding" ? 100 : 0, downloaded: Int64(i), uploaded: 0,
                peers: 0, seeds: 0, ratio: 0, destination: "/fixture-only", error: phase == "error" ? "synthetic error" : "",
                hash: "synthetic-\(i)", files: files, trackers: [])
            transfer.autoManaged = i % 3 == 0
            transfer.queuePosition = i % 13
            transfer.networkPaused = i % 17 == 0
            return transfer
        }
    }

    @MainActor static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 3, let count = Int(args[1]), count >= 100 else { fatalError("count, result path required") }
        let destination = URL(fileURLWithPath: args[2])
        let original = fixture(count, revision: 0), changed = fixture(count, revision: 1)
        var categories = TransferCategories()
        for i in 0..<count where i % 4 != 0 {
            precondition(categories.assign(i % 2 == 0 ? "Archive" : "Работа", to: "fixture-\(i)"))
        }
        let store = ProjectionStore()
        var checkpoints: [[String: Any]] = []
        var checksum: Int64 = 0
        var reads = 0

        // Full state equivalence, not only counts. All transfer fields whose
        // synthetic snapshots vary are serialized along with ordered row IDs.
        func row(_ item: Transfer) -> [String: Any] {
            ["id":item.id, "name":item.name, "phase":item.phase, "done":item.done,
             "rate":item.downloadRate, "up":item.uploadRate, "draft":item.draft]
        }
        func checkpoint(_ name: String) {
            let all = store.downloads, visible = store.visible, ranks = store.queueRanks
            precondition(all.allSatisfy { !$0.draft })
            precondition(visible.allSatisfy { !$0.draft })
            let selected = store.selectedID
            precondition(visible.isEmpty ? selected == nil : visible.contains { $0.id == selected })
            checkpoints.append(["step":name,"downloads":all.map(row),"visible":visible.map(row),
                "ranks":ranks,"selected":selected as Any? ?? NSNull(),
                "app_locale":L10n.locale.identifier,"system_locale":Locale.current.identifier])
        }
        func readsForView() {
            // Repeated reads mimic status bar/filter bar/table and rank column.
            for _ in 0..<8 {
                let all=store.downloads, visible=store.visible, ranks=store.queueRanks
                checksum += Int64(all.count + visible.count + ranks.count)
                checksum += (all.first?.done ?? 0) + (visible.last?.downloadRate ?? 0)
                if let first=visible.first { checksum += Int64(ranks[first.id] ?? 0) }
                reads += 1
            }
        }
        func stage(_ name: String) {
            store.reconcile()
            checkpoint(name)
            readsForView()
        }

        let start = DispatchTime.now().uptimeNanoseconds, beginCPU = cpu()
        store.transfers = original
        store.replaceCategories(categories)
        store.selectedID = "fixture-7"
        stage("initial")
        for filter in TransferFilter.allCases {
            store.filter = filter; stage("filter-\(filter.rawValue)")
        }
        store.filter = .all
        store.categoryFilter = .label("Archive"); stage("category")
        store.categoryFilter = .unassigned; stage("unassigned")
        store.categoryFilter = .all
        for search in ["alpha", "ёж", "Café", "not-present-fixture", ""] {
            store.search = search; stage("search-\(search)")
        }
        store.sortByQueue = true; stage("queue-order")
        store.showQueuedOnly = true; stage("managed-only")
        store.showQueuedOnly = false
        store.selectedID = "fixture-7"
        store.transfers = changed; stage("rename-rate-removal")
        precondition(store.selectedID != "fixture-7")
        store.sortByQueue = false; stage("name-order")
        categories.remove("fixture-2")
        precondition(categories.assign("Other", to:"fixture-3"))
        store.replaceCategories(categories)
        store.categoryFilter = .label("Other"); stage("category-edit")
        store.categoryFilter = .all
        for language in ["ru", "en", "system"] {
            store.setLanguage(language)
            store.refreshLocalization()
            stage("app-language-\(language)")
        }
        store.transfers = []; stage("empty-snapshot")
        store.transfers = original; stage("restore-snapshot")
        let end = DispatchTime.now().uptimeNanoseconds, endCPU = cpu()
        // Serialization outside timed region; time -l peak includes it.
        let data = try JSONSerialization.data(withJSONObject: checkpoints, options: [.sortedKeys])
        try data.write(to: destination)
        let report: [String: Any] = ["wall_s":Double(end-start)/1e9,"cpu_s":endCPU-beginCPU,
            "reads":reads,"checksum":checksum,"checkpoints":checkpoints.count,
            "effective_system_locale":Locale.current.identifier]
        let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
    }
}
