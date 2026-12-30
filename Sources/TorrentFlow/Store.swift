import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor final class AppStore: ObservableObject {
    static let shared = AppStore()
    @Published var transfers: [Transfer] = [] { didSet { downloadsMemo.invalidate(); visibleMemo.invalidate(); ranksMemo.invalidate() } }
    @Published var selectedID: String? {
        didSet { if oldValue != selectedID { peers = []; logs = []; Task { await refresh() } } }
    }
    @Published var peers: [PeerDetail] = []
    @Published var logs: [LogEntry] = []
    @Published var inspectorTab = 0 {
        didSet { if oldValue != inspectorTab { Task { await refreshDetails() } } }
    }
    @Published var filter: TransferFilter = .all { didSet { visibleMemo.invalidate(); reconcileSelection() } }
    @Published var categoryFilter: CategoryFilter = .all { didSet { visibleMemo.invalidate(); reconcileSelection() } }
    @Published var sortByQueue = false { didSet { visibleMemo.invalidate(); reconcileSelection() } }
    @Published var showQueuedOnly = false { didSet { visibleMemo.invalidate(); reconcileSelection() } }
    @Published private(set) var categories = TransferCategories() { didSet { visibleMemo.invalidate() } }
    @Published private(set) var scheduledQuiet = false
    @Published var editingCategoryID: String?
    @Published var categoryText = ""
    @Published var categoryError: String?
    @Published var search = "" { didSet { visibleMemo.invalidate(); reconcileSelection() } }
    @Published var inspector = true {
        didSet { if inspector { Task { await refreshDetails() } } else { peers = [] } }
    }
    @Published var showMagnet = false
    @Published var draftID: String?
    @Published var error: String?
    @Published var editorError: String?
    @Published var busy = false
    @Published var removeID: String?
    @Published private(set) var chooseRemovalMode = false
    @Published var removeFiles = false
    @Published private(set) var networkStatus: NetworkStatus = .starting
    @Published private(set) var interfaceInventory: InterfaceInventory = .unknown
    @Published var preferences: Preferences {
        didSet {
            if oldValue.language != preferences.language { L10n.configure(preferences.language); visibleMemo.invalidate() }
            updateSleepPrevention()
            if let bytes = try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(bytes, forKey: "preferences.v1") }
            scheduledQuiet = preferences.bandwidthSchedule.isActive()
            var previous = oldValue
            previous.language = preferences.language
            previous.socks5Proxy = preferences.socks5Proxy // Startup-only; edits do not reconfigure the current session.
            previous.interfaceProfile = preferences.interfaceProfile
            guard previous != preferences else { return }
            configTask?.cancel()
            configTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { return }
                await applyEngineConfiguration()
            }
        }
    }
    let engine: TorrentEngine
    private var pollTask: Task<Void, Never>?
    private var configTask: Task<Void, Never>?
    private var lastAttemptedConfiguration: Preferences?
    private var configurationInProgress = false
    private var categoryRecordDamaged = false
    private let categoriesKey = "transfer-categories.v1"
    private var queuedDrafts: [String] = []
    private var advancingDraft = false
    private var importing = false
    private var sources: [String] = []
    private var trackerMetadataPaths = Set<String>()
    private var refreshing = false
    private var refreshRequested = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopping = false
    private let sleepPrevention = SleepPreventionController()
    // Single generation only; arrays share immutable nested transfer values.
    private let downloadsMemo = SnapshotMemo<[Transfer]>()
    private let visibleMemo = SnapshotMemo<[Transfer]>()
    private let ranksMemo = SnapshotMemo<[String: Int]>()
    private init() {
        var restoredPreferences = Preferences()
        if let saved = UserDefaults.standard.data(forKey: "preferences.v1") {
            if let decoded = try? JSONDecoder().decode(Preferences.self, from: saved) {
                restoredPreferences = decoded
            } else {
                // A damaged record could contain an enabled proxy. Do not start a direct session.
                restoredPreferences.socks5Proxy.enabled = true
            }
        }
        preferences = restoredPreferences
        L10n.configure(restoredPreferences.language)
        let root: URL
        if let custom = ProcessInfo.processInfo.environment["TORRENTFLOW_STATE_ROOT"] { root = URL(fileURLWithPath: custom) }
        else { root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("TorrentFlow", isDirectory: true) }
        engine = TorrentEngine(root: root, proxy: restoredPreferences.socks5Proxy,
                               interface: restoredPreferences.interfaceProfile, port: restoredPreferences.port, startupPreferences: restoredPreferences)
        scheduledQuiet = restoredPreferences.bandwidthSchedule.isActive()
        if let saved = TransferCategories.restore(UserDefaults.standard.data(forKey: categoriesKey)) { categories = saved }
        else { categoryRecordDamaged = true }
        if restoredPreferences.interfaceProfile.enabled {
            networkStatus = NetworkStatus(state: restoredPreferences.socks5Proxy.enabled ? "conflict" : "starting",
                                          interfaceName: restoredPreferences.interfaceProfile.name, blocked: true)
        }
        pollTask = Task { [weak self] in
            guard let self else { return }
            let configured = await applyEngineConfiguration()
            if !configured && (engine.startupProxy.enabled && (!engine.startupProxy.isUsable || engine.startupInterface.enabled) || engine.startupInterface.enabled) { return }
            var lastSave = Date()
            while !Task.isCancelled {
                await applyEngineConfiguration()
                await refresh()
                if Date().timeIntervalSince(lastSave) >= 15 {
                    do { try await engine.save() } catch { self.error = error.localizedDescription }
                    lastSave = Date()
                }
                let waitingForMetadata = transfers.contains { $0.draft && !$0.hasMetadata }
                try? await Task.sleep(for: waitingForMetadata ? .milliseconds(250) : .seconds(1))
            }
        }
    }
    func refreshLocalization() {
        if preferences.language == "system" { L10n.configure("system"); visibleMemo.invalidate() }
    }
    var downloads: [Transfer] { downloadsMemo.value { transfers.filter { !$0.draft } } }
    var visible: [Transfer] { visibleMemo.value {
        let filtered: [Transfer] = downloads.filter { transfer in
            guard !showQueuedOnly || transfer.managed else { return false }
            guard filter.matches(transfer) else { return false }
            guard categoryFilter.matches(categories.label(for: transfer.id)) else { return false }
            return search.isEmpty || transfer.name.localizedCaseInsensitiveContains(search)
        }
        return filtered.sorted { left, right in
            if sortByQueue {
                let leftPosition: Int = left.queueOrder ?? Int.max
                let rightPosition: Int = right.queueOrder ?? Int.max
                if leftPosition != rightPosition { return leftPosition < rightPosition }
            }
            let comparison = left.name.localizedStandardCompare(right.name)
            if comparison == .orderedSame { return left.id < right.id }
            return comparison == .orderedAscending
        }
    } }
    var queueRanks: [String: Int] { ranksMemo.value {
        var ordered: [(id: String, position: Int)] = []
        for transfer in downloads {
            if let position = transfer.queueOrder {
                ordered.append((id: transfer.id, position: position))
            }
        }
        ordered.sort { left, right in
            if left.position == right.position { return left.id < right.id }
            return left.position < right.position
        }
        var entries: [(String, Int)] = []
        for (index, item) in ordered.enumerated() {
            entries.append((item.id, index + 1))
        }
        return Dictionary(uniqueKeysWithValues: entries)
    } }
    var effectiveQuiet: Bool { preferences.alternate || scheduledQuiet }
    @discardableResult private func applyEngineConfiguration() async -> Bool {
        let active = preferences.bandwidthSchedule.isActive()
        if active != scheduledQuiet { scheduledQuiet = active }
        guard !stopping, !configurationInProgress else { return true }
        var effective = preferences
        effective.alternate = preferences.alternate || active
        // Startup-only route settings and unrelated UI values are not re-applied.
        effective.language = "system"
        effective.appearance = "system"
        effective.filterFont = 17
        effective.downloadPath = ""
        effective.startImmediately = true
        effective.confirmRemove = true
        effective.preventSleepWhileDownloading = true
        effective.socks5Proxy = engine.startupProxy
        effective.interfaceProfile = engine.startupInterface
        effective.bandwidthSchedule = BandwidthSchedule()
        guard effective != lastAttemptedConfiguration else { return true }
        configurationInProgress = true
        lastAttemptedConfiguration = effective
        defer { configurationInProgress = false }
        do { try await engine.configure(effective); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func editCategory(_ id: String) {
        guard downloads.contains(where: { $0.id == id }) else { return }
        editingCategoryID = id; categoryText = categories.label(for: id) ?? ""; categoryError = nil
    }
    func saveCategory() {
        guard let id = editingCategoryID else { return }
        guard downloads.contains(where: { $0.id == id }) else { editingCategoryID = nil; return }
        guard !categoryRecordDamaged else { categoryError = L10n.text("Список категорий повреждён; сохранённые данные не перезаписаны."); return }
        var updated = categories
        guard updated.assign(categoryText, to: id), let data = try? JSONEncoder().encode(updated), data.count <= TransferCategories.maximumRecordBytes else {
            categoryError = L10n.text("Введите короткое название категории без управляющих символов."); return
        }
        categories = updated; UserDefaults.standard.set(data, forKey: categoriesKey)
        editingCategoryID = nil
        if case .label(let name) = categoryFilter, !categories.names.contains(name) { categoryFilter = .all }
        reconcileSelection()
    }
    private func forgetCategory(_ id: String) {
        guard categories.label(for: id) != nil, !categoryRecordDamaged else { return }
        categories.remove(id)
        if let data = try? JSONEncoder().encode(categories) { UserDefaults.standard.set(data, forKey: categoriesKey) }
        if case .label(let name) = categoryFilter, !categories.names.contains(name) { categoryFilter = .all }
    }
    var selected: Transfer? { downloads.first { $0.id == selectedID } }
    var draft: Transfer? { transfers.first { $0.id == draftID } }
    var downloadRate: Int64 { downloads.reduce(0) { $0 + $1.downloadRate } }
    var uploadRate: Int64 { downloads.reduce(0) { $0 + $1.uploadRate } }
    private func reconcileSelection() {
        let rows = visible
        let newID = selectedID.flatMap { current in rows.contains { $0.id == current } ? current : nil } ?? rows.first?.id
        if newID != selectedID { selectedID = newID }
    }
    private func updateSleepPrevention() {
        guard let change = sleepPrevention.update(preventSleep: !stopping && preferences.preventSleepWhileDownloading, transfers: transfers) else { return }
        let message: String
        let level: String
        switch change {
        case .started: message = "Автоматический сон Mac приостановлен на время загрузки"; level = "info"
        case .stopped: message = "Обычный режим сна Mac восстановлен"; level = "info"
        case .failed(let code): message = "Не удалось обновить блокировку сна Mac (IOKit: \(code))"; level = "warning"
        }
        Task { await engine.note(message, level: level) }
    }
    func refresh() async {
        guard !stopping else { return }
        guard !refreshing else {
            refreshRequested = true
            await withCheckedContinuation { refreshWaiters.append($0) }
            return
        }
        refreshing = true
        defer {
            refreshing = false
            let waiters = refreshWaiters
            refreshWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        repeat {
            refreshRequested = false
            let requestedID = selectedID
            do {
                let response = try await engine.summary(selectedID: requestedID)
                let updated = response.items ?? []
                if let network = response.network, network != networkStatus { networkStatus = network }
                if updated != transfers { transfers = updated }
                reconcileSelection()
                updateSleepPrevention()
                // A newly selected row needs its full files immediately, not on the next poll.
                if requestedID != selectedID { refreshRequested = true }
                await refreshDetails()
            } catch { self.error = error.localizedDescription }
        } while refreshRequested && !stopping
    }
    func refreshDetails() async {
        guard inspector, inspectorTab == 3 || inspectorTab == 4 else { return }
        let id = selectedID, tab = inspectorTab
        do {
            let details = try await engine.details(id, includePeers: tab == 3, includeLogs: tab == 4)
            guard id == selectedID, tab == inspectorTab, inspector else { return }
            let newPeers = details.peers ?? [], newLogs = details.logs ?? []
            if tab == 3 && newPeers != peers { peers = newPeers }
            if tab == 4 && newLogs != logs { logs = newLogs }
        } catch { self.error = error.localizedDescription }
    }
    func refreshInterfaces() async {
        do {
            let next = try await engine.interfaceInventory()
            if next != interfaceInventory { interfaceInventory = next }
        } catch { interfaceInventory = .unknown }
    }
    func confirmInterface(_ name: String) {
        if name.isEmpty {
            preferences.interfaceProfile = InterfaceProfile()
        } else if let adapter = interfaceInventory.interfaces.first(where: { $0.name == name }) {
            // Confirmation records the exact address inventory as well as the name.
            var next = preferences
            next.socks5Proxy.enabled = false
            next.interfaceProfile = InterfaceProfile(enabled: true, name: adapter.name, signature: adapter.signature)
            preferences = next
        }
    }
    func clearLogs() {
        let id = selectedID
        Task {
            do { try await engine.clearLogs(id); await refreshDetails() }
            catch { self.error = error.localizedDescription }
        }
    }
    func openFiles() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]; panel.allowsMultipleSelection = true
        panel.message = L10n.text("Выберите торрент-файлы. Перед загрузкой можно выбрать содержимое и приоритеты.")
        panel.title = L10n.text("Открыть торрент…")
        panel.prompt = L10n.text("Открыть")
        if panel.runModal() == .OK { importSources(panel.urls.map(\.path)) }
    }
    @discardableResult
    func importTrackerTorrent(_ url: URL) -> Bool {
        // Own only the random temporary folder created by the tracker WebView.
        guard TrackerSearchPolicy.ownsTemporaryMetadata(url) else { return false }
        trackerMetadataPaths.insert(url.path)
        importSources([url.path])
        return true
    }
    func importSources(_ new: [String]) {
        sources.append(contentsOf: new)
        guard !importing else { return }; importing = true
        Task {
            while !sources.isEmpty {
                let source = sources.removeFirst()
                let temporaryTrackerFile = trackerMetadataPaths.remove(source) != nil
                defer {
                    if temporaryTrackerFile {
                        try? FileManager.default.removeItem(at: URL(fileURLWithPath: source).deletingLastPathComponent())
                    }
                }
                do {
                    let id = try await engine.stage(source)
                    await refresh()
                    if draftID == nil && !advancingDraft { draftID = id } else { queuedDrafts.append(id) }
                } catch { self.error = error.localizedDescription }
            }
            importing = false
        }
    }
    func finishDraft(cancel: Bool = false) {
        guard !advancingDraft, let id = draftID else { return }
        advancingDraft = true
        Task {
            defer { advancingDraft = false }
            if cancel { do { try await engine.command(id, "cancel") } catch { self.error = error.localizedDescription; return } }
            draftID = nil
            await refresh()
            if !queuedDrafts.isEmpty { let next = queuedDrafts.removeFirst(); try? await Task.sleep(for: .milliseconds(300)); draftID = next }
        }
    }
    func commit(path: String, priorities: [Int32], start: Bool, names: [Int: String] = [:], queued: Bool = false) async -> Bool {
        guard !busy, let draftID else { return false }; busy = true; defer { busy = false }
        editorError = nil
        do { try await engine.commit(draftID, path: path, priorities: priorities, start: start, names: names, queued: queued); selectedID = draftID; finishDraft(); return true }
        catch { editorError = error.localizedDescription; return false }
    }
    func command(_ id: String, _ command: String) {
        Task { do { try await engine.command(id, command); if command == "remove" { forgetCategory(id) }; await refresh() } catch { self.error = error.localizedDescription } }
    }
    func applyPriorities(_ id: String, values: [Int32]) {
        Task { do { try await engine.priorities(id, values); await refresh(); try await engine.save() } catch { self.error = error.localizedDescription } }
    }
    func setFilePriority(_ id: String, index: Int, priority: Int) async -> Bool {
        guard !busy, !stopping else { return false }
        do {
            try await engine.filePriority(id, index: index, priority: priority)
            await refresh()
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func addTrackers(_ id: String, urls: [String]) async -> Bool {
        guard !busy, !stopping else { return false }
        editorError = nil
        do {
            try await engine.addTrackers(id, urls: urls)
            await refresh()
            return true
        } catch { editorError = error.localizedDescription; return false }
    }
    func remove(_ id: String) {
        guard !busy else { return }
        chooseRemovalMode = false; removeFiles = false
        if preferences.confirmRemove { removeID = id } else { command(id, "remove") }
    }
    func requestRemoveWithFiles(_ id: String) {
        guard !busy else { return }
        chooseRemovalMode = false; removeFiles = true; removeID = id
    }
    func requestRemovalChoice(_ id: String) {
        guard !busy, removeID == nil, visible.contains(where: { $0.id == id }) else { return }
        chooseRemovalMode = true; removeFiles = false; removeID = id
    }
    func confirmRemoval(withFiles requestedMode: Bool? = nil) {
        guard !busy, let id = removeID else { return }
        let withFiles = requestedMode ?? removeFiles
        removeID = nil
        if !withFiles { command(id, "remove"); return }
        busy = true
        Task {
            defer { busy = false }
            do {
                // Obtain a fresh full file list even when the inspector is closed.
                let all = try await engine.snapshot()
                guard let transfer = all.first(where: { $0.id == id && !$0.draft }) else {
                    throw EngineFailure(message: "Загрузка уже удалена")
                }
                let root = URL(fileURLWithPath: transfer.destination).standardizedFileURL.resolvingSymlinksInPath()
                guard root.path != "/", !transfer.destination.isEmpty else { throw EngineFailure(message: "Не удалось определить безопасную папку загрузки") }
                var candidates: [URL] = []
                for file in transfer.files where file.selectable && (file.priority > 0 || file.done > 0) {
                    let url = root.appendingPathComponent(file.path).standardizedFileURL
                    guard url.path.hasPrefix(root.path + "/") else { throw EngineFailure(message: "Небезопасный путь файла: " + file.path) }
                    guard FileManager.default.fileExists(atPath: url.path) else { continue }
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true,
                          url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
                        throw EngineFailure(message: "Файл находится за пределами папки загрузки или заменён ссылкой: " + file.path)
                    }
                    candidates.append(url)
                }
                // libtorrent names its exact part file using get_best() (v2 truncated to 20 bytes).
                let part = root.appendingPathComponent("." + String(transfer.hash.prefix(40)) + ".parts")
                if FileManager.default.fileExists(atPath: part.path) {
                    let values = try part.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if values.isRegularFile == true && values.isSymbolicLink != true { candidates.append(part) }
                }
                // Another torrent may intentionally reuse the same on-disk file. Never Trash it.
                let selectedPaths = Set(candidates.map { $0.resolvingSymlinksInPath().path })
                for other in all where !other.draft && other.id != id {
                    let otherRoot = URL(fileURLWithPath: other.destination).standardizedFileURL.resolvingSymlinksInPath()
                    for file in other.files where file.selectable && (file.priority > 0 || file.done > 0) {
                        let otherPath = otherRoot.appendingPathComponent(file.path).standardizedFileURL.resolvingSymlinksInPath().path
                        if selectedPaths.contains(otherPath) { throw EngineFailure(message: "Файл используется другой загрузкой: " + file.path + ". Сначала удалите её из списка или выберите удаление без файлов.") }
                    }
                }
                try await engine.command(id, "prepare-remove")
                let paths = candidates
                let failures = await Task.detached(priority: .utility) { () -> [String] in
                    var failed: [String] = []
                    for url in paths {
                        do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                        catch { failed.append(url.lastPathComponent + ": " + error.localizedDescription) }
                    }
                    return failed
                }.value
                if failures.isEmpty {
                    try await engine.command(id, "finalize-remove")
                    forgetCategory(id)
                    // Remove only now-empty directories derived from this torrent's file paths.
                    let destination = root
                    await Task.detached(priority: .utility) {
                        var parents: Set<URL> = []
                        for file in paths {
                            var folder=file.deletingLastPathComponent()
                            while folder.path.hasPrefix(destination.path + "/") { parents.insert(folder); folder.deleteLastPathComponent() }
                        }
                        for folder in parents.sorted(by: { $0.path.count > $1.path.count }) {
                            if let contents=try? FileManager.default.contentsOfDirectory(atPath: folder.path), contents.isEmpty {
                                try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
                            }
                        }
                    }.value
                    if selectedID == id { selectedID = nil }
                    await engine.note("Загрузка удалена; её файлы перемещены в Корзину: " + transfer.name)
                } else {
                    try await engine.command(id, "restore-remove")
                    let message = "Часть файлов не удалось переместить в Корзину. Загрузка восстановлена на паузе; оставшиеся файлы можно удалить повторно:\n" + failures.prefix(5).joined(separator: "\n")
                    await engine.note(message, level: "error"); self.error = L10n.message(message)
                }
                await refresh()
            } catch {
                try? await engine.command(id, "restore-remove")
                await engine.note("Ошибка удаления файлов: " + error.localizedDescription, level: "error")
                self.error = error.localizedDescription
                await refresh()
            }
        }
    }
    func chooseFolder(_ current: String, completion: (String) -> Void) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.title = L10n.text("Папка загрузки")
        panel.prompt = L10n.text("Выбрать")
        panel.directoryURL = URL(fileURLWithPath: current)
        if panel.runModal() == .OK, let url = panel.url { completion(url.path) }
    }
    func reveal(_ transfer: Transfer) {
        let urls = transfer.files.filter { $0.priority > 0 && $0.selectable }.map { URL(fileURLWithPath: transfer.destination).appendingPathComponent($0.path) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if urls.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: transfer.destination)) } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
    func stop() async {
        stopping = true
        pollTask?.cancel(); configTask?.cancel()
        sleepPrevention.stop()
        await engine.shutdown()
    }
}
