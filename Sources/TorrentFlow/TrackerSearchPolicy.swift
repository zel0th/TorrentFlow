import Foundation

/// Only independently confirmed public configuration from the AMO extension
/// 0.9.32 is used. This is not a general browser, tracker announce proxy, or VPN.
enum TrackerRoute: String, CaseIterable, Identifiable, Sendable {
    case officialProxy, systemRoute
    var id: Self { self }
}
enum TrackerSearchPolicy {
    static let forumHost = "rutracker.org"
    static let proxyHost = "ps1.blockme.site"
    static let proxyPort: UInt16 = 443
    static let webHosts = ["rutracker.org", "rutracker.wiki", "api.rutracker.cc", "rep.rutracker.cc", "static.rutracker.cc"]
    static let maximumTorrentBytes = 64 * 1024 * 1024
    static let forumBase = URL(string: "https://rutracker.org/forum/")!
    static let loginURL = URL(string: "https://rutracker.org/forum/login.php")!
    static func allowsWebResource(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              webHosts.contains(host),
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil else { return false }
        return true
    }
    static func allowsForumNavigation(_ url: URL) -> Bool {
        guard allowsWebResource(url), url.host?.lowercased() == forumHost,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        // Canonical forum endpoints only; don't navigate to a generic redirector.
        return ["/forum/", "/forum/index.php", "/forum/tracker.php", "/forum/viewtopic.php",
                "/forum/login.php", "/forum/dl.php", "/forum/captcha.php"].contains(parts.percentEncodedPath)
    }
    static func searchURL(_ value: String) -> URL? {
        let term = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        guard !term.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = "https"; c.host = forumHost; c.path = "/forum/tracker.php"
        c.queryItems = [URLQueryItem(name: "nm", value: term)]
        return c.url
    }
    static func topicID(_ url: URL, path: String) -> String? {
        guard allowsForumNavigation(url),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.percentEncodedPath == path, c.fragment == nil else { return nil }
        let items = c.queryItems ?? []
        let ids = items.filter { $0.name == "t" }
        guard ids.count == 1, let id = ids.first?.value,
              !id.isEmpty, id.count <= 12, id.utf8.allSatisfy({ (48...57).contains($0) }),
              Int64(id).map({ $0 > 0 }) == true else { return nil }
        return id
    }
    static func allowsTorrent(_ url: URL, forTopic id: String? = nil) -> Bool {
        guard let actual = topicID(url, path: "/forum/dl.php") else { return false }
        return id == nil || actual == id
    }
    static func allowsPagination(_ url: URL) -> Bool {
        guard allowsForumNavigation(url),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.percentEncodedPath == "/forum/tracker.php", c.fragment == nil else { return false }
        let offsets = (c.queryItems ?? []).filter { $0.name == "start" }.compactMap(\.value)
        guard offsets.count == 1, let offset = Int(offsets[0]), offset >= 0, offset <= 100_000 else { return false }
        return true
    }
    static func allowsMagnet(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "magnet", url.absoluteString.utf8.count <= 16_384,
              url.host == nil, url.user == nil, url.password == nil,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.path.isEmpty, c.fragment == nil else { return false }
        return (c.queryItems ?? []).filter { $0.name == "xt" }.compactMap(\.value).contains { value in
            let lower = value.lowercased()
            let hex = CharacterSet(charactersIn: "0123456789abcdef")
            if lower.hasPrefix("urn:btih:") {
                let hash = String(lower.dropFirst(9))
                let base32 = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz234567")
                return (hash.count == 40 && hash.unicodeScalars.allSatisfy(hex.contains)) ||
                    (hash.count == 32 && hash.unicodeScalars.allSatisfy(base32.contains))
            }
            if lower.hasPrefix("urn:btmh:1220") {
                let hash = String(lower.dropFirst(13))
                return hash.count == 64 && hash.unicodeScalars.allSatisfy(hex.contains)
            }
            return false
        }
    }
    static func validTorrentResponse(url: URL?, mime: String?, suggestedFilename: String?, length: Int64) -> Bool {
        guard let url, allowsTorrent(url),
              length <= Int64(maximumTorrentBytes), length != 0 else { return false }
        let type = mime?.lowercased() ?? ""
        return type == "application/x-bittorrent" ||
            (type == "application/octet-stream" && (suggestedFilename ?? "").lowercased().hasSuffix(".torrent"))
    }
    enum MetadataResponse: Equatable { case accepted, http(Int), html, rejected }
    static func metadataResponse(_ response: URLResponse, wanted: URL, filename: String) -> MetadataResponse {
        guard let id = topicID(wanted, path: "/forum/dl.php"), let url = response.url,
              allowsTorrent(url, forTopic: id), let http = response as? HTTPURLResponse else { return .rejected }
        guard (200...299).contains(http.statusCode) else { return .http(http.statusCode) }
        if response.mimeType?.lowercased() == "text/html" { return .html }
        return validTorrentResponse(url: url, mime: response.mimeType, suggestedFilename: filename,
                                    length: response.expectedContentLength) ? .accepted : .rejected
    }

    enum NetworkFailure: Equatable { case dns, tls, timeout, connection, other }
    static func networkFailure(_ error: NSError) -> NetworkFailure {
        guard error.domain == NSURLErrorDomain else { return .other }
        switch error.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return .dns
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired: return .tls
        case NSURLErrorTimedOut: return .timeout
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
             NSURLErrorNotConnectedToInternet: return .connection
        default: return .other
        }
    }
    static func isNavigationCancellation(_ error: NSError) -> Bool {
        (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) ||
            (error.domain == "WebKitErrorDomain" && error.code == 102)
    }
    static func validTorrentBytes(_ data: Data) -> Bool {
        // Full bencode and torrent validation stays with the existing libtorrent stage path.
        data.count > 16 && data.count <= maximumTorrentBytes &&
            data.first == 100 && data.last == 101 &&
            data.range(of: Data("4:info".utf8)) != nil
    }
    static func ownsTemporaryMetadata(_ url: URL, temporaryRoot: URL = FileManager.default.temporaryDirectory) -> Bool {
        let folder = url.deletingLastPathComponent()
        let prefix = "TorrentFlowTracker-"
        guard url.isFileURL, url.lastPathComponent == "metadata.torrent",
              folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                temporaryRoot.resolvingSymlinksInPath().standardizedFileURL.path,
              folder.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(folder.lastPathComponent.dropFirst(prefix.count))) != nil
        else { return false }
        let folderValues = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let fileValues = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return folderValues?.isDirectory == true && folderValues?.isSymbolicLink != true &&
            fileValues?.isRegularFile == true && fileValues?.isSymbolicLink != true &&
            (fileValues?.fileSize ?? Int.max) <= maximumTorrentBytes
    }
    /// Reject third-party and cleartext network loads even when the system proxy is selected.
    /// No allow rule exists for another port, a suffix look-alike, user-info, or HTTP.
    static var contentRulesJSON: String {
        var rules: [[String: [String: String]]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]]
        ]
        for host in webHosts {
            let exact = host.replacingOccurrences(of: ".", with: "\\.")
            for suffix in ["/", ":443/"] {
                rules.append(["trigger": ["url-filter": "^https://" + exact + suffix],
                              "action": ["type": "ignore-previous-rules"]])
            }
        }
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
struct TrackerResult: Codable, Equatable, Identifiable, Sendable {
    let title: String
    let topicURL: URL
    let downloadURL: URL?
    let sizeBytes: Int64?
    let seeds: Int?
    let leeches: Int?
    let dateEpoch: Double?
    var id: URL { topicURL }
    var date: Date? { dateEpoch.map(Date.init(timeIntervalSince1970:)) }

    func sanitized() -> Self? {
        let cleaned = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        guard !cleaned.isEmpty, let id = TrackerSearchPolicy.topicID(topicURL, path: "/forum/viewtopic.php") else { return nil }
        let download = downloadURL.flatMap { TrackerSearchPolicy.allowsTorrent($0, forTopic: id) ? $0 : nil }
        return Self(title: cleaned, topicURL: topicURL, downloadURL: download,
                    sizeBytes: sizeBytes.flatMap { $0 >= 0 ? $0 : nil },
                    seeds: seeds.flatMap { $0 >= 0 ? $0 : nil },
                    leeches: leeches.flatMap { $0 >= 0 ? $0 : nil },
                    dateEpoch: dateEpoch.flatMap { $0.isFinite && $0 >= 0 && $0 <= 8_000_000_000 ? $0 : nil })
    }
}
struct TrackerPage: Decodable, Sendable {
    let rows: [TrackerResult]
    let previous: URL?
    let next: URL?
    let loginRequired: Bool
    let recognised: Bool
    let explicitEmpty: Bool
    let challenge: Bool
    var sanitizedRows: [TrackerResult] {
        var seen = Set<String>()
        return rows.prefix(250).compactMap { $0.sanitized() }.filter {
            guard let id = TrackerSearchPolicy.topicID($0.topicURL, path: "/forum/viewtopic.php") else { return false }
            return seen.insert(id).inserted
        }
    }
}
/// Selection is anchored to a visible result's URL, not a row number. Replacing
/// a page or filter invalidates callbacks from the old table. This value never
/// initiates a metadata download; its only possible output is a topic page URL.
struct TrackerResultSelection: Equatable, Sendable {
    private(set) var id: TrackerResult.ID?
    private(set) var revision = UUID()

    mutating func refresh(keeping rows: [TrackerResult] = []) {
        revision = UUID()
        if let id, !rows.contains(where: { $0.id == id }) { self.id = nil }
    }

    mutating func select(_ candidate: TrackerResult.ID?, revision expected: UUID,
                         visible rows: [TrackerResult], blocked: Bool) -> URL? {
        guard expected == revision, !blocked else { return nil }
        guard let candidate else { id = nil; return nil }
        guard candidate != id, let row = rows.first(where: { $0.id == candidate })?.sanitized(),
              let topic = TrackerSearchPolicy.topicID(row.topicURL, path: "/forum/viewtopic.php") else { return nil }
        var canonical = URLComponents()
        canonical.scheme = "https"
        canonical.host = TrackerSearchPolicy.forumHost
        canonical.path = "/forum/viewtopic.php"
        canonical.queryItems = [URLQueryItem(name: "t", value: topic)]
        guard let url = canonical.url else { return nil }
        id = candidate
        return url
    }
}

struct TrackerFilters: Sendable {
    var title = ""
    var minBytes: Int64 = 0
    var minSeeds = 0
    var maxAgeDays = 0
    func accepts(_ r: TrackerResult, now: Date = Date()) -> Bool {
        if !title.isEmpty && !r.title.localizedCaseInsensitiveContains(title) { return false }
        if minBytes > 0 && (r.sizeBytes ?? -1) < minBytes { return false }
        if minSeeds > 0 && (r.seeds ?? -1) < minSeeds { return false }
        if maxAgeDays > 0 {
            guard let date = r.date, date <= now, now.timeIntervalSince(date) <= Double(maxAgeDays) * 86400 else { return false }
        }
        return true
    }
}

/// Compare real numeric fields (not display strings), keeping missing values last
/// in either direction. Native Table updates this comparator when a header is clicked.
struct TrackerResultComparator: SortComparator, Sendable {
    enum Column: Hashable, Sendable { case title, size, seeds, leeches, date }
    let column: Column
    var order: SortOrder = .forward

    private func directed(_ result: ComparisonResult) -> ComparisonResult {
        guard order == .reverse else { return result }
        switch result {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        @unknown default: return .orderedSame
        }
    }

    private func compareOptional<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (a?, b?):
            return directed(a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame))
        }
    }

    func compare(_ lhs: TrackerResult, _ rhs: TrackerResult) -> ComparisonResult {
        switch column {
        case .title: return directed(lhs.title.localizedStandardCompare(rhs.title))
        case .size: return compareOptional(lhs.sizeBytes, rhs.sizeBytes)
        case .seeds: return compareOptional(lhs.seeds, rhs.seeds)
        case .leeches: return compareOptional(lhs.leeches, rhs.leeches)
        case .date: return compareOptional(lhs.dateEpoch, rhs.dateEpoch)
        }
    }

    static func sorted(_ rows: [TrackerResult], by comparators: [Self]) -> [TrackerResult] {
        guard !comparators.isEmpty else { return rows }
        // Explicit position tie-breaker keeps tracker ordering across identical values.
        return rows.enumerated().sorted { lhs, rhs in
            for comparator in comparators {
                let result = comparator.compare(lhs.element, rhs.element)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

/// Persist only user choices and profile identifiers, never credentials/cookies.
/// Separate profile identifiers ensure the system route never inherits the proxy session.
enum TrackerSessionPreferences {
    static let rememberKey = "TorrentFlow.RuTracker.rememberSession.v1"
    static let routeKey = "TorrentFlow.RuTracker.route.v1"
    static let cleanupKey = "TorrentFlow.RuTracker.retiredProfiles.v1"
    private static let profilePrefix = "TorrentFlow.RuTracker.profile.v1."
    static func remembers(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: rememberKey) as? Bool ?? true
    }
    static func savedRoute(in defaults: UserDefaults = .standard) -> TrackerRoute {
        defaults.string(forKey: routeKey).flatMap(TrackerRoute.init(rawValue:)) ?? .officialProxy
    }
    static func profileID(for route: TrackerRoute, in defaults: UserDefaults = .standard) -> UUID {
        if let saved = defaults.string(forKey: profilePrefix + route.rawValue), let id = UUID(uuidString: saved) {
            return id
        }
        // First-run profiles are distinct; a logout always retires them.
        switch route {
        case .officialProxy: return UUID(uuidString: "0758EB2D-2AA3-40BF-8741-8C3124CFEDD5")!
        case .systemRoute: return UUID(uuidString: "EB6322C4-84FE-433C-BFE8-2747D5EFA9B9")!
        }
    }

    static func pendingProfiles(in defaults: UserDefaults = .standard) -> [UUID] {
        (defaults.stringArray(forKey: cleanupKey) ?? []).compactMap(UUID.init(uuidString:))
    }

    static func retireProfiles(in defaults: UserDefaults = .standard) {
        let retired = TrackerRoute.allCases.map { profileID(for: $0, in: defaults) }
        let pending = pendingProfiles(in: defaults)
        // Persist cleanup work before replacing the identifiers. An interruption
        // cannot cause a previously retired profile to be reused before cleanup.
        defaults.set(Array(Set(pending + retired)).map(\.uuidString), forKey: cleanupKey)
        for route in TrackerRoute.allCases {
            defaults.set(UUID().uuidString, forKey: profilePrefix + route.rawValue)
        }
    }

    static func finishedCleaning(_ id: UUID, in defaults: UserDefaults = .standard) {
        // If a quit interrupted retirement before identifier replacement, retire
        // that profile now while still holding the cleanup barrier.
        for route in TrackerRoute.allCases where profileID(for: route, in: defaults) == id {
            defaults.set(UUID().uuidString, forKey: profilePrefix + route.rawValue)
        }
        let remaining = pendingProfiles(in: defaults).filter { $0 != id }
        if remaining.isEmpty { defaults.removeObject(forKey: cleanupKey) }
        else { defaults.set(remaining.map(\.uuidString), forKey: cleanupKey) }
    }
}
