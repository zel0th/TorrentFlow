import Foundation
import Network
import WebKit

/// One isolated profile per route, or a fresh ephemeral store when remembering is off.
/// No default/global store writes or direct cookie/credential inspection.
@MainActor enum TrackerWebConfiguration {
    // Retaining remembered stores also preserves a site-issued in-memory session
    // while the application is open but the separate search window has closed.
    private static var rememberedStores: [UUID: WKWebsiteDataStore] = [:]
    private static var cleanupTask: Task<Void, Never>?

    static func dataStore(route: TrackerRoute, rememberSession: Bool = false,
                          profileIdentifier: UUID? = nil) -> WKWebsiteDataStore {
        let dataStore: WKWebsiteDataStore
        if rememberSession {
            let id = profileIdentifier ?? TrackerSessionPreferences.profileID(for: route)
            if let existing = rememberedStores[id] { dataStore = existing }
            else {
                dataStore = WKWebsiteDataStore(forIdentifier: id)
                rememberedStores[id] = dataStore
            }
        } else {
            dataStore = .nonPersistent()
        }
        if route == .officialProxy {
            // HTTP/1.1 CONNECT over TLS, with DNS and trust handling by system Network/WebKit.
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(TrackerSearchPolicy.proxyHost),
                                               port: NWEndpoint.Port(rawValue: TrackerSearchPolicy.proxyPort)!)
            var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: NWProtocolTLS.Options())
            proxy.matchDomains = TrackerSearchPolicy.webHosts
            proxy.allowFailover = false
            dataStore.proxyConfigurations = [proxy]
        } else {
            dataStore.proxyConfigurations = []
        }
        return dataStore
    }
    /// Clear only the specified dedicated profile. Never clear Safari or the default store.
    static func clearProfile(_ id: UUID) async {
        let backing = rememberedStores.removeValue(forKey: id) ?? WKWebsiteDataStore(forIdentifier: id)
        await backing.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// Immediately rotate profile IDs and persist a cleanup queue, so even
    /// a delayed cookie write from a dismissed WebView cannot revive a cleared login.
    static func clearSavedSessions() {
        TrackerSessionPreferences.retireProfiles()
        startPendingCleanup()
    }

    private static func startPendingCleanup() {
        guard cleanupTask == nil, !TrackerSessionPreferences.pendingProfiles().isEmpty else { return }
        cleanupTask = Task {
            while let id = TrackerSessionPreferences.pendingProfiles().first {
                await clearProfile(id)
                // WebKit requires releasing views before deleting a store. SwiftUI
                // may briefly retain the dismissed view; all data was already
                // removed, and its retired identifier can never be reused.
                try? await WKWebsiteDataStore.remove(forIdentifier: id)
                TrackerSessionPreferences.finishedCleaning(id)
            }
            cleanupTask = nil
        }
    }

    static func waitForCleanup() async {
        startPendingCleanup()
        await cleanupTask?.value
    }

    static func make(route: TrackerRoute, rules: WKContentRuleList, rememberSession: Bool,
                     loginHints: String? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(route: route, rememberSession: rememberSession)
        // Avoid unreviewed web scripts and browser-side dynamic requests. The app's
        // read-only parser runs in the isolated client content world, not the page.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.userContentController.add(rules)
        if let loginHints {
            // Field metadata only. Site scripts remain disabled and password values
            // never cross into the app. System AutoFill remains an OS capability.
            config.userContentController.addUserScript(WKUserScript(
                source: loginHints, injectionTime: .atDocumentEnd,
                forMainFrameOnly: true, in: .defaultClient))
        }
        return config
    }
}
