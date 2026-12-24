import Foundation
import TorrentBridge

final class TorrentEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.zel0th.TorrentFlow.engine", qos: .utility)
    private var handle: TFEngine?
    private var networkTimer: DispatchSourceTimer?
    let startupProxy: SOCKS5Proxy
    let startupInterface: InterfaceProfile
    private let startupError: String
    static let version: String = { let v = String(cString: tf_version()); return v.hasSuffix(".0") ? String(v.dropLast(2)) : v }()
    init(root: URL, proxy: SOCKS5Proxy = SOCKS5Proxy(), interface: InterfaceProfile = InterfaceProfile(), port: Int = 51413, startupPreferences: Preferences = Preferences()) {
        startupProxy = proxy.route
        startupInterface = interface.route
        startupError = proxy.enabled && interface.enabled
            ? "Нельзя объединить SOCKS5 и привязку к интерфейсу."
            : proxy.enabled && !proxy.isUsable
            ? "Некорректный адрес SOCKS5. Исправьте его в настройках сети и перезапустите приложение."
            : "Не удалось запустить движок libtorrent"
        let state = root.appendingPathComponent("Resume", isDirectory: true).path
        let drafts = root.appendingPathComponent("Drafts", isDirectory: true).path
        handle = queue.sync {
            guard !(proxy.enabled && interface.enabled) else { return nil }
            guard !proxy.enabled || proxy.isUsable else { return nil }
            return tf_create_with_workload(state, drafts, proxy.enabled ? (proxy.validatedHost ?? "") : "",
                proxy.enabled ? Int32(proxy.port) : 0, interface.name, interface.signature, interface.enabled ? 1 : 0,
                Int32(clamping: port), Int32(clamping: startupPreferences.startupDownLimit),
                Int32(clamping: startupPreferences.startupUpLimit), Int32(clamping: startupPreferences.queueDownloads),
                Int32(clamping: startupPreferences.queueSeeds), startupPreferences.dht ? 1 : 0,
                startupPreferences.lsd ? 1 : 0, startupPreferences.portMapping ? 1 : 0, startupPreferences.requireEncryption ? 1 : 0)
        }
        if interface.enabled && handle != nil {
            // Independent of the SwiftUI poll and modal panels. Bridge access stays serialized.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500), leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in
                guard let handle = self?.handle else { return }
                tf_poll_network(handle)
            }
            networkTimer = timer
            timer.resume()
        }
    }
    deinit { networkTimer?.cancel() }
    func request(_ operation: @escaping @Sendable (TFEngine?) -> UnsafeMutablePointer<CChar>?) async throws -> EngineResponse {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let handle, let string = operation(handle) else {
                    continuation.resume(throwing: EngineFailure(message: startupError)); return
                }
                let data = Data(String(cString: string).utf8)
                tf_free(string)
                continuation.resume(returning: data)
            }
        }
        let result = try JSONDecoder().decode(EngineResponse.self, from: data)
        guard result.ok else { throw EngineFailure(message: result.error ?? "Ошибка libtorrent") }
        return result
    }
    func snapshot() async throws -> [Transfer] { try await request { tf_snapshot($0) }.items ?? [] }
    func summary(selectedID: String?) async throws -> EngineResponse {
        let id = selectedID ?? ""
        return try await request { h in id.withCString { tf_snapshot_scoped(h, $0) } }
    }
    // This works even when invalid startup settings prevented engine creation.
    func interfaceInventory() async throws -> InterfaceInventory {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    guard let string = tf_network_interfaces() else { throw EngineFailure(message: "Интерфейсы не удалось проверить") }
                    defer { tf_free(string) }
                    let response = try JSONDecoder().decode(EngineResponse.self, from: Data(String(cString: string).utf8))
                    guard response.ok, let inventory = response.inventory else {
                        throw EngineFailure(message: response.error ?? "Интерфейсы не удалось проверить")
                    }
                    continuation.resume(returning: inventory)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    func details(_ identifier: String?, includePeers: Bool = true, includeLogs: Bool = true) async throws -> EngineResponse {
        let id = identifier ?? ""
        return try await request { h in id.withCString { tf_details_filtered(h, $0, includePeers ? 1 : 0, includeLogs ? 1 : 0) } }
    }
    func clearLogs(_ identifier: String?) async throws {
        let id = identifier ?? ""
        _ = try await request { h in id.withCString { tf_clear_logs(h, $0) } }
    }
    func note(_ message: String, level: String = "info") async {
        _ = try? await request { h in message.withCString { message in level.withCString { tf_note(h, message, $0) } } }
    }
    func stage(_ source: String) async throws -> String {
        let r = try await request { h in source.withCString { tf_stage(h, $0) } }
        guard let id = r.id else { throw EngineFailure(message: "Не получен идентификатор задачи") }; return id
    }
    func commit(_ id: String, path: String, priorities: [Int32], start: Bool, names: [Int: String] = [:], queued: Bool = false) async throws {
        let values = Dictionary(uniqueKeysWithValues: names.map { (String($0.key), $0.value) })
        let json = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
        _ = try await request { h in id.withCString { identifier in path.withCString { path in priorities.withUnsafeBufferPointer { priorities in json.withCString { tf_commit_with_names(h, identifier, path, priorities.baseAddress, Int32(priorities.count), queued ? 2 : start ? 1 : 0, $0) } } } } }
    }
    func command(_ id: String, _ command: String) async throws {
        _ = try await request { h in id.withCString { id in command.withCString { tf_command(h, id, $0) } } }
    }
    func priorities(_ id: String, _ priorities: [Int32]) async throws {
        _ = try await request { h in id.withCString { id in priorities.withUnsafeBufferPointer { tf_priorities(h, id, $0.baseAddress, Int32($0.count)) } } }
    }
    func filePriority(_ id: String, index: Int, priority: Int) async throws {
        guard let index = Int32(exactly: index), let priority = Int32(exactly: priority) else {
            throw EngineFailure(message: "Некорректный файл или приоритет")
        }
        _ = try await request { h in id.withCString { tf_set_file_priority(h, $0, index, priority) } }
    }
    func addTrackers(_ id: String, urls: [String]) async throws {
        let json = String(decoding: try JSONEncoder().encode(urls), as: UTF8.self)
        _ = try await request { h in id.withCString { id in json.withCString { tf_add_trackers(h, id, $0) } } }
    }
    func configure(_ preferences: Preferences) async throws {
        let json = String(decoding: try JSONEncoder().encode(preferences), as: UTF8.self)
        _ = try await request { h in json.withCString { tf_configure(h, $0) } }
    }
    func save() async throws { _ = try await request { tf_save($0) } }
    func shutdown() async {
        await withCheckedContinuation { continuation in queue.async { [self] in
            networkTimer?.cancel(); networkTimer = nil
            if let handle { tf_destroy(handle); self.handle = nil }; continuation.resume()
        } }
    }
}
