import Foundation
import Network
import WebKit

/// One route per isolated, in-memory data store. No default/global store writes.
@MainActor enum TrackerWebConfiguration {
    static func dataStore(route: TrackerRoute) -> WKWebsiteDataStore {
        let dataStore = WKWebsiteDataStore.nonPersistent()
        if route == .officialProxy {
            // HTTP/1.1 CONNECT over TLS, with DNS and trust handling by system Network/WebKit.
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(TrackerSearchPolicy.proxyHost),
                                               port: NWEndpoint.Port(rawValue: TrackerSearchPolicy.proxyPort)!)
            var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: NWProtocolTLS.Options())
            proxy.matchDomains = TrackerSearchPolicy.webHosts
            proxy.allowFailover = false
            dataStore.proxyConfigurations = [proxy]
        }
        return dataStore
    }
    static func make(route: TrackerRoute, rules: WKContentRuleList) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(route: route)
        // Avoid unreviewed web scripts and browser-side dynamic requests. The app's
        // read-only parser runs in the isolated client content world, not the page.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.userContentController.add(rules)
        return config
    }
}
