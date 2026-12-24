import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import SwiftUI

typealias ViewState<Value> = SwiftUI.State<Value>

enum FilePriority: Int, CaseIterable, Identifiable, Codable {
    case skip = 0, low = 1, normal = 4, high = 7
    var id: Int { rawValue }
    var title: String { switch self { case .skip: L10n.text("Не загружать"); case .low: L10n.text("Низкий"); case .normal: L10n.text("Обычный"); case .high: L10n.text("Высокий") } }
}
struct TorrentFile: Decodable, Identifiable, Sendable, Equatable {
    let index: Int
    let path: String
    let size: Int64
    let done: Int64
    let priority: Int
    let padding: Bool
    let symlink: Bool
    var id: Int { index }
    var selectable: Bool { !padding && !symlink }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
struct Transfer: Decodable, Identifiable, Sendable, Equatable {
    let id: String
    let draft: Bool
    let name: String
    let phase: String
    let hasMetadata: Bool
    let hasKnownPeers: Bool
    let size: Int64
    let wanted: Int64
    let done: Int64
    let downloadRate: Int64
    let uploadRate: Int64
    let downloaded: Int64
    let uploaded: Int64
    let peers: Int
    let seeds: Int
    let ratio: Double
    let destination: String
    let error: String
    let hash: String
    let files: [TorrentFile]
    let trackers: [String]
    var dnsFailedTrackers: [String]? = nil
    var dhtAvailable: Bool? = nil
    var routeFailedTrackers: [String]? = nil
    var networkPaused: Bool? = nil
    var autoManaged: Bool? = nil
    var queuePosition: Int? = nil
    var trackerObservations: [TrackerObservation]? = nil
    var dhtEligible: Bool? = nil
    var managed: Bool { autoManaged == true }
    var waitingInQueue: Bool { managed && phase == "paused" }
    var queueOrder: Int? { guard managed, let queuePosition, queuePosition >= 0 else { return nil }; return queuePosition }
    var hasTrackerRouteWarning: Bool {
        phase == "downloading" && networkPaused != true && downloadRate == 0 && peers == 0 &&
            !(routeFailedTrackers?.isEmpty ?? true)
    }
    var hasTrackerDNSWarning: Bool {
        phase == "downloading" && networkPaused != true && downloadRate == 0 && peers == 0 && !(dnsFailedTrackers?.isEmpty ?? true)
    }
    var displayName: String { draft && !hasMetadata && name == "Magnet · получение метаданных" ? L10n.text(name) : name }
    var progress: Double { wanted > 0 ? min(1, Double(done) / Double(wanted)) : 0 }
    var paused: Bool { phase == "paused" && !managed }
    var complete: Bool { wanted > 0 && done >= wanted }
    var status: String {
        if networkPaused == true && !paused && phase != "error" { return L10n.text("Ожидание сетевого интерфейса") }
        return phaseStatus
    }
    private var phaseStatus: String {
        switch phase {
        case "metadata": L10n.text("Получение списка файлов…")
        case "ready": L10n.text("Готово к добавлению")
        case "paused": managed ? L10n.text("Ожидает в очереди") : L10n.text("Приостановлено")
        case "checking": L10n.text("Проверка файлов…")
        case "seeding": L10n.text("Раздаётся")
        case "error": L10n.message(error)
        default:
            hasTrackerDNSWarning ? L10n.text("Ошибка DNS у трекеров")
                : hasTrackerRouteWarning ? L10n.text("Ошибка маршрута у трекеров")
                : downloadRate > 0 ? L10n.text("Загружается") : L10n.text("Поиск пиров…")
        }
    }
    var eta: String {
        guard downloadRate > 0 && wanted > done else { return "—" }
        let seconds = Int((wanted - done) / downloadRate)
        if seconds < 60 { return L10n.text("< 1 мин") }
        if seconds < 3600 { return L10n.format("%lld мин", Int64(seconds / 60)) }
        return L10n.format("%lld ч %lld мин", Int64(seconds / 3600), Int64(seconds % 3600 / 60))
    }
}
struct EngineResponse: Decodable, Sendable {
    let ok: Bool
    let error: String?
    let id: String?
    let items: [Transfer]?
    let peers: [PeerDetail]?
    let logs: [LogEntry]?
    let network: NetworkStatus?
    let inventory: InterfaceInventory?
}
struct InterfaceCandidate: Decodable, Identifiable, Equatable, Sendable {
    let name: String
    let signature: String
    let addresses: [String]
    var id: String { name }
}
struct InterfaceInventory: Decodable, Equatable, Sendable {
    let available: Bool
    let interfaces: [InterfaceCandidate]
    static let unknown = Self(available: false, interfaces: [])
}
struct InterfaceProfile: Codable, Equatable, Sendable {
    var enabled = false
    var name = ""
    var signature = ""
    var route: Self { enabled ? self : Self() }
}
struct NetworkStatus: Decodable, Equatable, Sendable {
    let state: String
    let interfaceName: String
    let blocked: Bool
    var dhtRunning: Bool? = nil
    static let starting = Self(state: "starting", interfaceName: "", blocked: false)
    var label: String {
        switch state {
        case "automatic": L10n.text("Маршрут macOS")
        case "proxy": L10n.text("SOCKS5")
        case "bound": L10n.format("Выбран интерфейс %@", interfaceName)
        case "missing": L10n.text("Интерфейс отключён")
        case "changed": L10n.text("Адрес интерфейса изменился")
        case "unavailable": L10n.text("Интерфейсы не удалось проверить")
        case "unconfirmed": L10n.text("Интерфейс не подтверждён")
        case "conflict": L10n.text("Конфликт сетевых настроек")
        default: L10n.text("Проверка сетевого режима…")
        }
    }
}
struct PeerDetail: Decodable, Identifiable, Sendable, Equatable {
    let id: String
    let address: String
    let client: String
    let countryCode: String
    let downloadRate: Int64
    let uploadRate: Int64
    let progress: Double
    let seed: Bool
    var displayClient: String { client.isEmpty ? L10n.text("Не сообщил") : client == "Определяется…" ? L10n.text(client) : client }
}
struct LogEntry: Decodable, Identifiable, Sendable, Equatable {
    let id: UInt64
    let timestamp: Double
    let level: String
    let message: String
    let torrentID: String
    let occurrences: Int?
    var displayMessage: String {
        let detail = L10n.message(message)
        guard let occurrences, occurrences > 1 else { return detail }
        return L10n.format("%@ · сообщений: %lld", detail, Int64(occurrences))
    }
}
struct EngineFailure: LocalizedError {
    let message: String
    var errorDescription: String? { L10n.message(message) }
}
enum TransferFilter: String, CaseIterable, Identifiable {
    case all, active, downloading, seeding, paused, error
    var id: Self { self }
    var title: String { switch self { case .all: L10n.text("Все"); case .active: L10n.text("Активные"); case .downloading: L10n.text("Скачиваю"); case .seeding: L10n.text("Раздаю"); case .paused: L10n.text("Приостановлены"); case .error: L10n.text("Ошибки") } }
    var symbol: String { switch self { case .all: "tray.full"; case .active: "waveform.path"; case .downloading: "arrow.down.circle"; case .seeding: "arrow.up.circle"; case .paused: "pause.circle"; case .error: "exclamationmark.circle" } }
    func matches(_ t: Transfer) -> Bool {
        switch self {
        case .all: true
        case .active: t.networkPaused != true && (t.downloadRate > 0 || t.uploadRate > 0 || t.phase == "checking")
        case .downloading: t.phase == "downloading" || t.phase == "metadata" || t.phase == "checking"
        case .seeding: t.phase == "seeding"
        case .paused: t.paused
        case .error: !t.error.isEmpty || t.hasTrackerDNSWarning || t.hasTrackerRouteWarning
        }
    }
}
/// Only an address is stored: SOCKS5 authentication is intentionally unsupported.
struct SOCKS5Proxy: Codable, Equatable, Sendable {
    var enabled = false
    var host = ""
    var port = 1080

    var validatedHost: String? {
        var address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasPrefix("["), address.hasSuffix("]") { address = String(address.dropFirst().dropLast()) }
        guard !address.isEmpty, address.utf8.count <= 253 else { return nil }
        if address.contains(":") {
            var parsed = in6_addr()
            return address.withCString { inet_pton(AF_INET6, $0, &parsed) } == 1 ? address : nil
        }
        let name = address.hasSuffix(".") ? address.dropLast() : address[...]
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty, labels.allSatisfy({ label in
            let ascii = label.utf8
            return !ascii.isEmpty && ascii.count <= 63 && ascii.first != 45 && ascii.last != 45 &&
                ascii.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }) else { return nil }
        return address
    }
    var isUsable: Bool { validatedHost != nil && (1...65535).contains(port) }
    var route: Self {
        guard enabled else { return Self() }
        var canonical = self
        canonical.host = validatedHost ?? host
        return canonical
    }
}

struct Preferences: Codable, Equatable, Sendable {
    var downloadPath = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!.path
    var startImmediately = true
    var appearance = "system"
    var language = "system"
    var filterFont = 17.0
    var confirmRemove = true
    var downLimit = 0
    var upLimit = 0
    var alternate = false
    var altDown = 1024
    var altUp = 128
    var ratioLimit = 0.0
    var bandwidthSchedule = BandwidthSchedule()
    var queueDownloads = 3
    var queueSeeds = 5
    var connections = 400
    var socks5Proxy = SOCKS5Proxy()
    var interfaceProfile = InterfaceProfile()
    var dht = true
    var lsd = true
    var portMapping = true
    var port = 51413
    var requireEncryption = false
    var preventSleepWhileDownloading = true

    var startupDownLimit: Int { min(1_000_000, max(0, alternate || bandwidthSchedule.isActive() ? altDown : downLimit)) }
    var startupUpLimit: Int { min(1_000_000, max(0, alternate || bandwidthSchedule.isActive() ? altUp : upLimit)) }

    init() {}
    private enum CodingKeys: String, CodingKey {
        case downloadPath, startImmediately, appearance, language, filterFont, confirmRemove
        case downLimit, upLimit, alternate, altDown, altUp, ratioLimit, connections
        case bandwidthSchedule, queueDownloads, queueSeeds
        case dht, lsd, portMapping, port, requireEncryption, preventSleepWhileDownloading, socks5Proxy, interfaceProfile
    }
    // New settings must not reset existing preferences.v1 records when their key is absent.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        downloadPath = try c.decodeIfPresent(String.self, forKey: .downloadPath) ?? downloadPath
        startImmediately = try c.decodeIfPresent(Bool.self, forKey: .startImmediately) ?? startImmediately
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? appearance
        language = L10n.normalizedSelection(try c.decodeIfPresent(String.self, forKey: .language) ?? language)
        filterFont = try c.decodeIfPresent(Double.self, forKey: .filterFont) ?? filterFont
        confirmRemove = try c.decodeIfPresent(Bool.self, forKey: .confirmRemove) ?? confirmRemove
        downLimit = try c.decodeIfPresent(Int.self, forKey: .downLimit) ?? downLimit
        upLimit = try c.decodeIfPresent(Int.self, forKey: .upLimit) ?? upLimit
        alternate = try c.decodeIfPresent(Bool.self, forKey: .alternate) ?? alternate
        altDown = try c.decodeIfPresent(Int.self, forKey: .altDown) ?? altDown
        altUp = try c.decodeIfPresent(Int.self, forKey: .altUp) ?? altUp
        ratioLimit = try c.decodeIfPresent(Double.self, forKey: .ratioLimit) ?? ratioLimit
        bandwidthSchedule = (try? c.decodeIfPresent(BandwidthSchedule.self, forKey: .bandwidthSchedule)) ?? bandwidthSchedule
        queueDownloads = min(50, max(1, (try? c.decodeIfPresent(Int.self, forKey: .queueDownloads)) ?? queueDownloads))
        queueSeeds = min(50, max(1, (try? c.decodeIfPresent(Int.self, forKey: .queueSeeds)) ?? queueSeeds))
        connections = try c.decodeIfPresent(Int.self, forKey: .connections) ?? connections
        if c.contains(.socks5Proxy) {
            // A corrupted saved proxy record must not silently switch to a direct session.
            socks5Proxy = (try? c.decode(SOCKS5Proxy.self, forKey: .socks5Proxy)) ?? SOCKS5Proxy(enabled: true)
        }
        if c.contains(.interfaceProfile) {
            // Corrupt selected-interface data must never silently start in automatic mode.
            interfaceProfile = (try? c.decode(InterfaceProfile.self, forKey: .interfaceProfile)) ?? InterfaceProfile(enabled: true)
        }
        dht = try c.decodeIfPresent(Bool.self, forKey: .dht) ?? dht
        lsd = try c.decodeIfPresent(Bool.self, forKey: .lsd) ?? lsd
        portMapping = try c.decodeIfPresent(Bool.self, forKey: .portMapping) ?? portMapping
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? port
        requireEncryption = try c.decodeIfPresent(Bool.self, forKey: .requireEncryption) ?? requireEncryption
        preventSleepWhileDownloading = try c.decodeIfPresent(Bool.self, forKey: .preventSleepWhileDownloading) ?? preventSleepWhileDownloading
    }
}
struct FileNode: Identifiable {
    var id: String
    var name: String
    var indices: [Int]
    var size: Int64
    var children: [FileNode]?
    static func tree(_ files: [TorrentFile]) -> [FileNode] {
        func level(_ entries: [(TorrentFile, [String])], prefix: String) -> [FileNode] {
            let groups = Dictionary(grouping: entries, by: { $0.1.first ?? $0.0.name })
            return groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { key in
                let members = groups[key]!
                let folder = members.contains { $0.1.count > 1 }
                let path = prefix + "/" + key
                return FileNode(id: path, name: key, indices: members.map { $0.0.index }, size: members.reduce(0) { $0 + $1.0.size }, children: folder ? level(members.map { ($0.0, Array($0.1.dropFirst())) }, prefix: path) : nil)
            }
        }
        return level(files.filter(\.selectable).map { ($0, $0.path.split(separator: "/").map(String.init)) }, prefix: "")
    }
}
func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file, spellsOutZero: false).locale(L10n.locale)) }
func rate(_ n: Int64) -> String { L10n.format("%@/с", bytes(n)) }
