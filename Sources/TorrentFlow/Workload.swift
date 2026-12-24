import Foundation

/// A recurring local wall-clock interval, half-open [start, end). Equal times
/// are intentionally inactive, not an undocumented 24-hour limit.
struct BandwidthSchedule: Codable, Equatable, Sendable {
    var enabled = false
    var startMinute = 22 * 60
    var endMinute = 7 * 60

    var isValid: Bool { (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute) && startMinute != endMinute }
    func isActive(minute: Int) -> Bool {
        guard enabled, isValid, (0..<1440).contains(minute) else { return false }
        if startMinute < endMinute { return minute >= startMinute && minute < endMinute }
        return minute >= startMinute || minute < endMinute
    }
    func isActive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else { return false }
        return isActive(minute: hour * 60 + minute)
    }
}

/// The stored values are labels only. They are never used as filesystem paths.
struct TransferCategories: Codable, Equatable, Sendable {
    private(set) var assigned: [String: String] = [:]
    static let maximum = 10_000
    static let maximumRecordBytes = 2 * 1024 * 1024
    var names: [String] { Array(Set(assigned.values)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    func label(for id: String) -> String? { assigned[id] }
    static func canonical(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard text.utf8.count <= 120, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return text
    }
    private static func folded(_ value: String) -> String {
        value.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    @discardableResult mutating func assign(_ name: String, to id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128, let name = Self.canonical(name), assigned[id] != nil || assigned.count < Self.maximum else { return false }
        if name.isEmpty { assigned.removeValue(forKey: id); return true }
        let folded = Self.folded(name)
        assigned[id] = assigned.values.first { Self.folded($0) == folded } ?? name
        return true
    }
    mutating func remove(_ id: String) { assigned.removeValue(forKey: id) }
    static func restore(_ data: Data?) -> Self? {
        guard let data else { return Self() }
        guard data.count <= maximumRecordBytes, let old = try? JSONDecoder().decode(Self.self, from: data), old.assigned.count <= maximum else { return nil }
        var result = Self(), canonicalNames: [String: String] = [:]
        for (id, label) in old.assigned.sorted(by: { $0.key < $1.key }) {
            guard !id.isEmpty, id.utf8.count <= 128, let name = Self.canonical(label) else { return nil }
            guard !name.isEmpty else { continue }
            let key = Self.folded(name)
            if canonicalNames[key] == nil { canonicalNames[key] = name }
            result.assigned[id] = canonicalNames[key]
        }
        return result
    }
}

enum CategoryFilter: Hashable, Sendable {
    case all, unassigned, label(String)
    func matches(_ name: String?) -> Bool {
        switch self { case .all: true; case .unassigned: name == nil; case .label(let value): name == value }
    }
}

struct TrackerObservation: Decodable, Equatable, Sendable, Identifiable {
    let url: String
    let state: String
    var id: String { url }
    /// Tracker paths and query strings can contain credentials. Do not copy or
    /// display them in this shared diagnostics screen.
    var safeEndpoint: String {
        guard let parts = URLComponents(string: url), let host = parts.host, let scheme = parts.scheme else { return "—" }
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return scheme + "://" + formattedHost + (parts.port.map { ":\($0)" } ?? "")
    }
}
