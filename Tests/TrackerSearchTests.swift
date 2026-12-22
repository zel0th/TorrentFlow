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
        check(rows[0].sizeBytes == 4_294_967_296 && rows[0].seeds == 25 && rows[0].downloadURL != nil, "exact size, seeds, download link")
        check(rows[1].sizeBytes == 1_610_612_736 && rows[1].downloadURL == nil, "localized size and wrong-topic link")
        check(rows[2].date == nil && rows[2].seeds == nil, "unknown fields stay unknown")
        check(data.previous?.absoluteString.hasSuffix("start=0") == true && data.next?.absoluteString.hasSuffix("start=100") == true, "nearest pagination links")
        let filters = TrackerFilters(title: "Debian", minBytes: 2_000_000_000, minSeeds: 10, maxAgeDays: 7)
        check(filters.accepts(rows[0], now: Date(timeIntervalSince1970: 1797964800)) && !filters.accepts(rows[1]), "native filters")
        let signIn = try await parse("login")
        let captcha = try await parse("challenge")
        let empty = try await parse("empty")
        check(signIn.loginRequired && captcha.challenge && empty.explicitEmpty, "login, manual challenge and verified empty results distinct")
        print("ALL \(checks) TRACKER SEARCH CHECKS PASSED (offline)")
    }
}
