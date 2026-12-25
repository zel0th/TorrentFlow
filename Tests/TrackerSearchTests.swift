import Foundation
import WebKit
import Network
import AppKit

@MainActor final class FixtureNavigation: NSObject, WKNavigationDelegate {
    var finish: CheckedContinuation<Void, Error>?
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        finish?.resume(); finish = nil
    }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish?.resume(throwing: error); finish = nil
    }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish?.resume(throwing: error); finish = nil
    }
}

/// Verifies WebKit's actual download API, including its existing session cookie,
/// without external traffic, tracker credentials or media payloads.
@MainActor final class FixtureDownload: NSObject, WKDownloadDelegate {
    let target: URL
    var result: Result<Data, Error>?
    init(target: URL) { self.target = target }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.mimeType == "application/x-bittorrent", suggestedFilename == "fixture.torrent" else {
            result = .failure(NSError(domain: "FixtureDownload", code: 1))
            completionHandler(nil)
            return
        }
        completionHandler(target)
    }
    func downloadDidFinish(_ download: WKDownload) {
        result = Result { try Data(contentsOf: target) }
    }
    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        if result == nil { result = .failure(error) }
    }
}

@MainActor @main struct TrackerSearchTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ title: String) {
        guard condition() else { fatalError("FAIL: \(title)") }
        checks += 1
        print("PASS \(title)")
    }
    static func main() async throws {
        _ = NSApplication.shared
        let policy = TrackerSearchPolicy.self
        func url(_ value: String) -> URL { URL(string: value)! }
        let query = policy.searchURL("Debian + Linux & тест")!
        check(URLComponents(url: query, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "Debian + Linux & тест", "UTF-8 query encoded once")
        check(policy.searchURL(" \n ") == nil, "empty query does not navigate")
        check(policy.allowsForumNavigation(query), "canonical search permitted")
        check(policy.allowsForumNavigation(url("https://rutracker.org:443/forum/login.php")), "HTTPS login permitted")
        for attack in [
            "http://rutracker.org/forum/tracker.php", "https://rutracker.org.evil.invalid/forum/tracker.php",
            "https://rutracker.org@evil.invalid/forum/tracker.php", "https://evil@rutracker.org/forum/tracker.php",
            "https://rutracker.org:444/forum/tracker.php", "https://rutracker.org/forum/redirect.php",
            "https://rutracker.org./forum/tracker.php", "https://static.rutracker.cc/forum/tracker.php"
        ] { check(!policy.allowsForumNavigation(url(attack)), "navigation/redirect denied: \(attack)") }
        check(policy.allowsWebResource(url("https://static.rutracker.cc/image.png")), "verified static host allowed for resources only")
        check(policy.allowsTorrent(url("https://rutracker.org/forum/dl.php?t=42"), forTopic: "42"), "matching metadata link accepted")
        check(!policy.allowsTorrent(url("https://rutracker.org/forum/dl.php?t=42&t=99")), "ambiguous topic rejected")
        check(!policy.allowsTorrent(url("https://rutracker.org/forum/dl.php?t=42&t")), "ambiguous missing value rejected")
        check(!policy.allowsTorrent(url("https://rutracker.org/forum/dl.php?t=99"), forTopic: "42"), "wrong-topic metadata rejected")
        check(policy.allowsPagination(url("https://rutracker.org/forum/tracker.php?start=50")), "pagination offset accepted")
        check(!policy.allowsPagination(url("https://rutracker.org/forum/tracker.php?start=-1")), "negative pagination denied")
        let downloadURL = url("https://rutracker.org/forum/dl.php?t=42")
        check(policy.validTorrentResponse(url: downloadURL, mime: "application/x-bittorrent", suggestedFilename: "file.torrent", length: 1024), "torrent response accepted")
        check(!policy.validTorrentResponse(url: downloadURL, mime: "text/html", suggestedFilename: "file.torrent", length: 100), "HTML login response is not a torrent")
        check(!policy.validTorrentResponse(url: downloadURL, mime: "application/x-bittorrent", suggestedFilename: nil, length: 100_000_000), "oversized metadata rejected")
        check(!policy.validTorrentResponse(url: url("https://evil.invalid/dl.php?t=42"), mime: "application/x-bittorrent", suggestedFilename: nil, length: 100), "foreign redirect cannot import")
        func response(_ url: URL, _ code: Int, _ mime: String, _ length: Int = 1024) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                            headerFields: ["Content-Type": mime, "Content-Length": String(length)])!
        }
        check(policy.metadataResponse(response(downloadURL, 200, "application/x-bittorrent"), wanted: downloadURL, filename: "file.torrent") == .accepted, "successful explicit metadata response")
        check(policy.metadataResponse(response(downloadURL, 403, "application/x-bittorrent"), wanted: downloadURL, filename: "file.torrent") == .http(403), "HTTP rejection cannot stage even with torrent MIME")
        check(policy.metadataResponse(response(downloadURL, 200, "text/html"), wanted: downloadURL, filename: "file.torrent") == .html, "login HTML has distinct error")
        check(policy.metadataResponse(response(url("https://rutracker.org/forum/dl.php?t=99"), 200, "application/x-bittorrent"), wanted: downloadURL, filename: "file.torrent") == .rejected, "wrong-topic response rejected")
        check(policy.metadataResponse(response(downloadURL, 200, "application/octet-stream"), wanted: downloadURL, filename: "file.torrent") == .accepted, "octet-stream with torrent extension accepted")
        check(policy.metadataResponse(response(downloadURL, 200, "application/x-bittorrent", 100_000_000), wanted: downloadURL, filename: "file.torrent") == .rejected, "oversize response blocked")
        check(policy.networkFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorDNSLookupFailed)) == .dns, "actual DNS failure classified")
        check(policy.networkFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)) == .tls, "actual TLS failure classified")
        check(policy.networkFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)) == .connection, "connection failure is not DNS")
        check(policy.networkFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)) == .timeout, "timeout distinct from DNS")
        check(policy.isNavigationCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) &&
              policy.isNavigationCancellation(NSError(domain: "WebKitErrorDomain", code: 102)), "navigation cancellation is not a DNS failure")
        check(!policy.validTorrentBytes(Data("<html>sign in</html>".utf8)), "HTML never staged as metadata")
        check(policy.validTorrentBytes(Data("d4:infod4:name7:Fixtureee".utf8)), "bencode pre-check only; libtorrent performs full validation")
        check(policy.allowsMagnet(url("magnet:?xt=urn:btih:" + String(repeating: "a", count: 40))), "valid magnet accepted")
        check(!policy.allowsMagnet(url("magnet:?xt=urn:btih:invalid")), "invalid magnet rejected")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("TorrentFlowTrackerTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let importFolder = tmp.appendingPathComponent("TorrentFlowTracker-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: importFolder, withIntermediateDirectories: false)
        let importFile = importFolder.appendingPathComponent("metadata.torrent")
        try Data("d4:infod4:name7:Fixtureee".utf8).write(to: importFile)
        check(policy.ownsTemporaryMetadata(importFile, temporaryRoot: tmp), "app-owned temporary metadata reaches existing stage path")
        check(!policy.ownsTemporaryMetadata(importFile.deletingLastPathComponent().appendingPathComponent("unrelated.zip"), temporaryRoot: tmp), "unrelated file rejected")
        let foreign = tmp.appendingPathComponent("not-owned.torrent")
        try Data("d4:infod4:name7:Fixtureee".utf8).write(to: foreign)
        check(!policy.ownsTemporaryMetadata(foreign, temporaryRoot: tmp), "foreign file cannot be deleted by import cleanup")
        // Mocked configuration comparison: construct data stores only, never connect.
        let originalDefault = WKWebsiteDataStore.default().proxyConfigurations.count
        let first = TrackerWebConfiguration.dataStore(route: .officialProxy)
        let second = TrackerWebConfiguration.dataStore(route: .systemRoute)
        check(!first.isPersistent && !second.isPersistent && first !== second, "isolated ephemeral stores")
        check(first.proxyConfigurations.count == 1, "one configured HTTPS CONNECT proxy")
        if let configured = first.proxyConfigurations.first {
            check(!configured.allowFailover && Set(configured.matchDomains) == Set(policy.webHosts), "exact allowlist and no direct failover")
        }
        check(second.proxyConfigurations.isEmpty, "system route only on explicit selection")
        check(WKWebsiteDataStore.default().proxyConfigurations.count == originalDefault, "default system store unchanged")
        // A random test profile, never a production identifier or a real login.
        let profileA = UUID(), profileB = UUID()
        let remembered = TrackerWebConfiguration.dataStore(route: .officialProxy, rememberSession: true, profileIdentifier: profileA)
        let rememberedAgain = TrackerWebConfiguration.dataStore(route: .officialProxy, rememberSession: true, profileIdentifier: profileA)
        let otherRoute = TrackerWebConfiguration.dataStore(route: .systemRoute, rememberSession: true, profileIdentifier: profileB)
        check(remembered.isPersistent && remembered.identifier == profileA && remembered === rememberedAgain,
              "remembered profile reused when window reopens")
        check(otherRoute.isPersistent && otherRoute.identifier != remembered.identifier && otherRoute !== remembered &&
              remembered.proxyConfigurations.count == 1 && otherRoute.proxyConfigurations.isEmpty, "route profiles and proxy settings stay separate")
        check(TrackerSessionPreferences.profileID(for: .officialProxy) != TrackerSessionPreferences.profileID(for: .systemRoute),
              "production routes have distinct profile IDs")
        let fixtureCookie = HTTPCookie(properties: [
            .name: "fixture_session", .value: "test-only", .domain: "fixture.invalid",
            .path: "/", .secure: "TRUE", .expires: Date().addingTimeInterval(3600)
        ])!
        await remembered.httpCookieStore.setCookie(fixtureCookie)
        let savedCookies = await rememberedAgain.httpCookieStore.allCookies()
        let foreignCookies = await otherRoute.httpCookieStore.allCookies()
        let temporaryCookies = await first.httpCookieStore.allCookies()
        check(savedCookies.contains { $0.name == "fixture_session" }, "synthetic cookie survives repeated profile access")
        check(foreignCookies.isEmpty && temporaryCookies.isEmpty, "cookie does not cross route or private mode")
        await TrackerWebConfiguration.clearProfile(profileA)
        let afterClear = TrackerWebConfiguration.dataStore(route: .officialProxy, rememberSession: true, profileIdentifier: profileA)
        let clearedCookies = await afterClear.httpCookieStore.allCookies()
        check(clearedCookies.isEmpty, "clearing dedicated profile removes synthetic session cookie")
        await TrackerWebConfiguration.clearProfile(profileA)
        await TrackerWebConfiguration.clearProfile(profileB)
        let testDefaultsName = "TorrentFlowTrackerTests." + UUID().uuidString
        let testDefaults = UserDefaults(suiteName: testDefaultsName)!
        defer { testDefaults.removePersistentDomain(forName: testDefaultsName) }
        check(TrackerSessionPreferences.remembers(in: testDefaults) && TrackerSessionPreferences.savedRoute(in: testDefaults) == .officialProxy,
              "remember by default; official proxy default")
        testDefaults.set(false, forKey: TrackerSessionPreferences.rememberKey)
        testDefaults.set(TrackerRoute.systemRoute.rawValue, forKey: TrackerSessionPreferences.routeKey)
        check(!TrackerSessionPreferences.remembers(in: testDefaults) && TrackerSessionPreferences.savedRoute(in: testDefaults) == .systemRoute,
              "remember toggle and explicit route are persisted preferences")
        testDefaults.set("bad-route", forKey: TrackerSessionPreferences.routeKey)
        check(TrackerSessionPreferences.savedRoute(in: testDefaults) == .officialProxy, "invalid saved route restores explicit default")
        let oldIDs = Set(TrackerRoute.allCases.map { TrackerSessionPreferences.profileID(for: $0, in: testDefaults) })
        TrackerSessionPreferences.retireProfiles(in: testDefaults)
        let newIDs = Set(TrackerRoute.allCases.map { TrackerSessionPreferences.profileID(for: $0, in: testDefaults) })
        check(oldIDs.count == 2 && newIDs.count == 2 && oldIDs.isDisjoint(with: newIDs),
              "logout rotates both profiles before asynchronous cleanup")
        check(Set(TrackerSessionPreferences.pendingProfiles(in: testDefaults)) == oldIDs, "cleanup queue durable across reopening")
        for id in oldIDs { TrackerSessionPreferences.finishedCleaning(id, in: testDefaults) }
        check(TrackerSessionPreferences.pendingProfiles(in: testDefaults).isEmpty &&
              Set(TrackerRoute.allCases.map { TrackerSessionPreferences.profileID(for: $0, in: testDefaults) }) == newIDs,
              "cleanup completion does not change active new profile IDs")
        // Model interruption after recording retirement but before replacing IDs.
        testDefaults.set(newIDs.map(\.uuidString), forKey: TrackerSessionPreferences.cleanupKey)
        for id in newIDs { TrackerSessionPreferences.finishedCleaning(id, in: testDefaults) }
        check(Set(TrackerRoute.allCases.map { TrackerSessionPreferences.profileID(for: $0, in: testDefaults) }).isDisjoint(with: newIDs) &&
              TrackerSessionPreferences.pendingProfiles(in: testDefaults).isEmpty, "interrupted retirement fails closed")

        let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "TorrentFlow.RuTracker.tests", encodedContentRuleList: policy.contentRulesJSON)
        check(rules != nil, "WebKit accepts exact-host blocker")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        // Fixture has no external resources. Parser is app-owned/client isolated.
        let view = WKWebView(frame: .zero, configuration: config)
        let delegate = FixtureNavigation()
        view.navigationDelegate = delegate
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let source = try String(contentsOf: root.appendingPathComponent("Resources/TrackerSearch.js"), encoding: .utf8)
        func parse(_ name: String) async throws -> TrackerPage {
            let html = try String(contentsOf: root.appendingPathComponent("Tests/TrackerFixtures/\(name).html"), encoding: .utf8)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.finish = continuation
                _ = view.loadHTMLString(html, baseURL: url("https://rutracker.org/forum/tracker.php?start=50"))
            }
            guard let result = try await view.evaluateJavaScript(source, in: nil, contentWorld: .defaultClient) as? String else {
                fatalError("fixture parser returned no JSON")
            }
            return try JSONDecoder().decode(TrackerPage.self, from: Data(result.utf8))
        }
        let data = try await parse("results")
        let rows = data.sanitizedRows
        check(rows.count == 3 && rows.first?.title == "Debian Linux A", "DOM parser rejects foreign and duplicate IDs")
        check(rows[0].sizeBytes == 4_294_967_296 && rows[0].seeds == 25 && rows[0].leeches == 3 && rows[0].downloadURL != nil, "exact size, seeds, download link")
        check(rows[1].sizeBytes == 1_610_612_736 && rows[1].downloadURL == nil, "localized size and wrong-topic link")
        check(rows[2].date == nil && rows[2].seeds == nil && rows[2].leeches == nil, "unknown fields stay unknown")
        check(data.previous?.absoluteString.hasSuffix("start=0") == true && data.next?.absoluteString.hasSuffix("start=100") == true, "nearest pagination links")
        let filters = TrackerFilters(title: "Debian", minBytes: 2_000_000_000, minSeeds: 10, maxAgeDays: 7)
        check(filters.accepts(rows[0], now: Date(timeIntervalSince1970: 1797964800)) && !filters.accepts(rows[1]), "native filters")
        typealias Comparator = TrackerResultComparator
        func order(_ column: Comparator.Column, _ direction: SortOrder) -> [URL] {
            Comparator.sorted(rows, by: [.init(column: column, order: direction)]).map(\.id)
        }
        check(order(.size, .forward) == [rows[2].id, rows[1].id, rows[0].id], "size ascending compares bytes")
        check(order(.size, .reverse) == rows.map(\.id), "size descending compares bytes")
        for column in [Comparator.Column.seeds, .leeches, .date] {
            check(order(column, .forward).last == rows[2].id && order(column, .reverse).last == rows[2].id,
                  "missing numeric field stays last both directions")
        }
        check(order(.leeches, .reverse) == [rows[1].id, rows[0].id, rows[2].id], "leechers sort numerically")
        check(order(.title, .forward) == rows.map(\.id) && order(.title, .reverse) == Array(rows.reversed()).map(\.id), "title sorting uses standard localized comparison in both directions")
        let tied = [rows[2], rows[0], rows[1]]
        let identical = Comparator.sorted(tied, by: [])
        check(identical == tied, "cleared sort returns original page order")
        let fixtureRows = [
            TrackerResult(title: "Item 10", topicURL: rows[0].topicURL, downloadURL: nil, sizeBytes: nil, seeds: 2, leeches: nil, dateEpoch: nil),
            TrackerResult(title: "Item 2", topicURL: rows[1].topicURL, downloadURL: nil, sizeBytes: 7, seeds: 2, leeches: nil, dateEpoch: nil),
            TrackerResult(title: "Item 2", topicURL: rows[2].topicURL, downloadURL: nil, sizeBytes: 7, seeds: 3, leeches: nil, dateEpoch: nil)
        ]
        check(Comparator.sorted(fixtureRows, by: [.init(column: .title)]).map(\.id) == [rows[1].id, rows[2].id, rows[0].id],
              "natural titles and stable equal-title ordering")
        check(Comparator.sorted(fixtureRows, by: [.init(column: .title), .init(column: .seeds, order: .reverse)]).map(\.id) == [rows[2].id, rows[1].id, rows[0].id],
              "secondary sort breaks ties")
        check(Comparator.sorted(fixtureRows, by: [.init(column: .size, order: .reverse)]).map(\.id) == [rows[1].id, rows[2].id, rows[0].id] &&
              Comparator.sorted(fixtureRows, by: [.init(column: .size, order: .forward)]).map(\.id) == [rows[1].id, rows[2].id, rows[0].id],
              "missing size last in both directions, equal bytes remain stable")
        let filtered = rows.filter { filters.accepts($0, now: Date(timeIntervalSince1970: 1797964800)) }
        check(Comparator.sorted(filtered, by: [.init(column: .size)]) == [rows[0]], "sorting does not reintroduce filtered rows")
        // A native row selection opens the canonical topic, never dl.php. The
        // same visible identity survives sorting; old callback revisions do not.
        var selection = TrackerResultSelection()
        let revision = selection.revision
        let requested = selection.select(rows[0].id, revision: revision, visible: rows, blocked: false)
        check(requested?.path == "/forum/viewtopic.php" && requested.flatMap { policy.topicID($0, path: "/forum/viewtopic.php") } == policy.topicID(rows[0].id, path: "/forum/viewtopic.php") &&
              requested.map { !policy.allowsTorrent($0) } == true && selection.id == rows[0].id,
              "single selection opens the exact canonical topic, not metadata")
        let reversed = Comparator.sorted(rows, by: [.init(column: .size, order: .forward)])
        check(selection.select(rows[0].id, revision: revision, visible: reversed, blocked: false) == nil && selection.id == rows[0].id,
              "sorting preserves selection without a second navigation")
        let secondTopic = selection.select(rows[1].id, revision: revision, visible: reversed, blocked: false)
        check(secondTopic?.path == "/forum/viewtopic.php" && secondTopic.flatMap { policy.topicID($0, path: "/forum/viewtopic.php") } == policy.topicID(rows[1].id, path: "/forum/viewtopic.php") && selection.id == rows[1].id,
              "select by identity after sorting even when no download link exists")
        check(selection.select(rows[2].id, revision: revision, visible: rows, blocked: true) == nil && selection.id == rows[1].id,
              "pending navigation, download or cleanup cannot change selection")
        selection.refresh(keeping: filtered)
        check(selection.id == nil && selection.revision != revision &&
              selection.select(rows[0].id, revision: revision, visible: filtered, blocked: false) == nil,
              "filter hides selection; delayed callback cannot open a different row")
        let filterRevision = selection.revision
        check(selection.select(rows[1].id, revision: filterRevision, visible: filtered, blocked: false) == nil && selection.id == nil,
              "filtered-out row cannot open")
        check(selection.select(rows[0].id, revision: filterRevision, visible: filtered, blocked: false) != nil,
              "current still-visible row remains selectable")
        selection.refresh(keeping: rows)
        check(selection.id == rows[0].id && selection.revision != filterRevision,
              "filter retaining row keeps only its highlight without loading")
        let visibleRevision = selection.revision
        selection.refresh() // result page replaced, route changed or request cancelled
        check(selection.id == nil && selection.select(rows[0].id, revision: visibleRevision, visible: rows, blocked: false) == nil,
              "new page or cancellation invalidates late callbacks even with recurring ID")
        let pageRevision = selection.revision
        check(selection.select(url("https://rutracker.org/forum/dl.php?t=42"), revision: pageRevision, visible: rows, blocked: false) == nil,
              "metadata link cannot be treated as a selectable topic")
        check(selection.select(nil, revision: pageRevision, visible: rows, blocked: false) == nil && selection.id == nil,
              "deselecting never navigates")
        let foreignResult = TrackerResult(title: "Fake", topicURL: url("https://evil.invalid/forum/viewtopic.php?t=42"), downloadURL: nil, sizeBytes: nil, seeds: nil, leeches: nil, dateEpoch: nil)
        check(selection.select(foreignResult.id, revision: pageRevision, visible: [foreignResult], blocked: false) == nil && selection.id == nil,
              "row selection rejects foreign result even if given by incorrect UI state")
        let signIn = try await parse("login")
        let captcha = try await parse("challenge")
        let empty = try await parse("empty")
        check(signIn.loginRequired && captcha.challenge && empty.explicitEmpty, "login, manual challenge and verified empty results distinct")
        let hintSource = try String(contentsOf: root.appendingPathComponent("Resources/TrackerLoginHints.js"), encoding: .utf8)
        let hintConfig = TrackerWebConfiguration.make(route: .systemRoute, rules: rules!, rememberSession: false, loginHints: hintSource)
        check(!hintConfig.defaultWebpagePreferences.allowsContentJavaScript && hintConfig.userContentController.userScripts.count == 1 &&
              hintConfig.userContentController.userScripts[0].isForMainFrameOnly, "login metadata script is main-frame-only, page scripts stay disabled")
        let hintView = WKWebView(frame: .zero, configuration: hintConfig)
        let hintDelegate = FixtureNavigation()
        hintView.navigationDelegate = hintDelegate
        let loginHTML = try String(contentsOf: root.appendingPathComponent("Tests/TrackerFixtures/login.html"), encoding: .utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            hintDelegate.finish = continuation
            _ = hintView.loadHTMLString(loginHTML, baseURL: url("https://rutracker.org/forum/login.php"))
        }
        let hintResult = try await hintView.evaluateJavaScript(
            #"JSON.stringify(Array.from(document.querySelectorAll("form input")).map(e => e.getAttribute("autocomplete")))"#,
            in: nil, contentWorld: .defaultClient) as? String
        check(hintResult == #"["username","current-password",null,null,null,null]"#, "only the exact HTTPS POST login form gets AutoFill metadata")
        let port = CommandLine.arguments[2]
        let origin = "http://127.0.0.1:" + port
        let fixtureConfig = WKWebViewConfiguration()
        fixtureConfig.websiteDataStore = .nonPersistent()
        fixtureConfig.defaultWebpagePreferences.allowsContentJavaScript = false
        let downloadView = WKWebView(frame: .zero, configuration: fixtureConfig)
        let downloadNavigation = FixtureNavigation()
        downloadView.navigationDelegate = downloadNavigation
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            downloadNavigation.finish = continuation
            _ = downloadView.load(URLRequest(url: url(origin + "/fixture")))
        }
        let receiver = FixtureDownload(target: tmp.appendingPathComponent("fixture-download.torrent"))
        let download: WKDownload = await withCheckedContinuation { continuation in
            downloadView.startDownload(using: URLRequest(url: url(origin + "/fixture.torrent"))) { started in
                started.delegate = receiver
                continuation.resume(returning: started)
            }
        }
        let deadline = Date().addingTimeInterval(15)
        while receiver.result == nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let result = receiver.result else {
            download.cancel { _ in }
            fatalError("fixture metadata download timed out")
        }
        let received = try result.get()
        check(policy.validTorrentBytes(received) && received.range(of: Data("fixture.txt".utf8)) != nil,
              "native WebKit download keeps the page's synthetic session cookie and receives loopback metadata")
        check(downloadView.url == url(origin + "/fixture"), "native explicit download does not navigate away from the original page")
        print("ALL \(checks) TRACKER SEARCH CHECKS PASSED (offline)")
    }
}
