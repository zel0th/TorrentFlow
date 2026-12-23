import Foundation
import Combine
import WebKit

/// The tracker window uses only its route's dedicated WebKit profile or a temporary
/// store. Neither libtorrent nor Safari's cookies, system DNS, proxy or VPN preferences are touched.
@MainActor final class TrackerSearchController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    @Published private(set) var webView: WKWebView?
    @Published private(set) var page: TrackerPage?
    @Published private(set) var busy = false
    @Published private(set) var downloading = false
    @Published private(set) var notices: String?
    @Published private(set) var pendingMagnet: URL?
    @Published var query = ""
    @Published var filter = TrackerFilters()
    @Published private(set) var route = TrackerSessionPreferences.savedRoute()
    @Published private(set) var rememberSession = TrackerSessionPreferences.remembers()
    @Published private(set) var clearingSession = false
    @Published var sortOrder: [TrackerResultComparator] = []
    private var generation = UUID()
    private var timeoutTask: Task<Void, Never>?
    private var parserTask: Task<Void, Never>?
    private var downloadWatchdog: Task<Void, Never>?
    var onImport: (() -> Void)?
    private var requestedFile: URL?
    private var download: WKDownload?
    private var downloadFile: URL?
    private var pendingRequest: URL?
    private var navigation: WKNavigation?
    private let store: AppStore
    private var activeParser = false
    private var preparing = false

    init(store: AppStore) { self.store = store }

    var results: [TrackerResult] {
        TrackerResultComparator.sorted(page?.sanitizedRows.filter { filter.accepts($0) } ?? [], by: sortOrder)
    }
    var previous: URL? { page?.previous.flatMap { TrackerSearchPolicy.allowsPagination($0) ? $0 : nil } }
    var next: URL? { page?.next.flatMap { TrackerSearchPolicy.allowsPagination($0) ? $0 : nil } }

    func chooseRoute(_ new: TrackerRoute) {
        guard new != route, !downloading, !clearingSession else { return }
        close()
        route = new
        UserDefaults.standard.set(new.rawValue, forKey: TrackerSessionPreferences.routeKey)
        notices = L10n.text("Маршрут изменён. У каждого маршрута свой сеанс входа.")
    }

    func setRememberSession(_ value: Bool) {
        guard value != rememberSession, !downloading, !clearingSession else { return }
        rememberSession = value
        UserDefaults.standard.set(value, forKey: TrackerSessionPreferences.rememberKey)
        if value {
            close()
            notices = L10n.text("Сохранение сеанса включено. Войдите на RuTracker при необходимости.")
        } else {
            forgetSession()
        }
    }

    func forgetSession() {
        guard !downloading, !clearingSession else { return }
        close()
        clearingSession = true
        TrackerWebConfiguration.clearSavedSessions()
        Task { [weak self] in
            await TrackerWebConfiguration.waitForCleanup()
            guard let self else { return }
            clearingSession = false
            notices = L10n.text("Локальные данные входа RuTracker удалены.")
        }
    }

    /// Starts no networking until the user presses Search, Login, Previous, Next or opens a topic.
    private func prepare(_ url: URL) {
        guard !clearingSession else { return }
        guard TrackerSearchPolicy.allowsForumNavigation(url) else {
            notices = L10n.text("Переход за пределы RuTracker заблокирован.")
            return
        }
        pendingRequest = url
        if let webView { pendingRequest = nil; load(url, in: webView); return }
        guard !preparing else { return }
        preparing = true; busy = true
        let token = generation
        Task { [weak self] in
            guard let self else { return }
            do {
                await TrackerWebConfiguration.waitForCleanup()
                guard generation == token else { return }
                guard let ruleStore = WKContentRuleListStore.default(),
                      let rules = try await ruleStore.compileContentRuleList(
                        forIdentifier: "TorrentFlow.RuTracker.exactHosts.v1",
                        encodedContentRuleList: TrackerSearchPolicy.contentRulesJSON
                      ) else { throw EngineFailure(message: "Не удалось создать правила изоляции RuTracker.") }
                guard generation == token else { return }
                let hints = Bundle.main.url(forResource: "TrackerLoginHints", withExtension: "js")
                    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                let config = TrackerWebConfiguration.make(route: route, rules: rules,
                    rememberSession: rememberSession, loginHints: hints)
                // No page JS, extensions, injected account credentials, or remote script messages.
                let view = WKWebView(frame: .zero, configuration: config)
                view.navigationDelegate = self
                view.uiDelegate = self
                webView = view
                preparing = false; busy = false
                if let pendingRequest { self.pendingRequest = nil; load(pendingRequest, in: view) }
            } catch {
                guard generation == token else { return }
                preparing = false; busy = false; pendingRequest = nil
                notices = L10n.text("Не удалось создать правила изоляции RuTracker.")
            }
        }
    }

    func search() {
        guard !downloading, !clearingSession, let url = TrackerSearchPolicy.searchURL(query) else { return }
        requestedFile = nil
        page = nil
        prepare(url)
    }
    func login() {
        guard !downloading, !clearingSession else { return }
        requestedFile = nil
        page = nil
        prepare(TrackerSearchPolicy.loginURL)
    }
    func paginate(_ url: URL) {
        guard !downloading, TrackerSearchPolicy.allowsPagination(url) else { return }
        requestedFile = nil
        page = nil
        prepare(url)
    }
    func describe(_ row: TrackerResult) {
        guard !downloading, let row = row.sanitized() else { return }
        requestedFile = nil
        prepare(row.topicURL)
    }
    func requestTorrent(_ row: TrackerResult) {
        guard !downloading, let url = row.sanitized()?.downloadURL else { return }
        requestedFile = url
        prepare(url)
    }
    func cancelNavigation() {
        guard !downloading else { return }
        generation = UUID()
        pendingRequest = nil; preparing = false
        webView?.stopLoading(); navigation = nil
        timeoutTask?.cancel(); parserTask?.cancel()
        busy = false; activeParser = false; requestedFile = nil
        notices = L10n.text("Запрос отменён.")
    }
    func back() {
        guard !busy, !downloading, let view = webView, view.canGoBack else { return }
        requestedFile = nil
        navigation = view.goBack()
        startTimeout()
    }

    private func load(_ url: URL, in view: WKWebView) {
        view.stopLoading(); parserTask?.cancel()
        notices = nil; activeParser = false
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "GET"
        navigation = view.load(request)
        startTimeout()
    }
    private func startTimeout() {
        timeoutTask?.cancel()
        busy = true
        let token = generation
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, generation == token, busy, !downloading else { return }
            webView?.stopLoading(); navigation = nil; parserTask?.cancel()
            busy = false; activeParser = false; requestedFile = nil
            notices = L10n.text("RuTracker не ответил вовремя. Проверьте выбранный маршрут.")
        }
    }
    private func failure(_ error: Error) {
        timeoutTask?.cancel(); parserTask?.cancel(); navigation = nil
        busy = false; activeParser = false; requestedFile = nil
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        // Never dump query strings, cookies, credentials, or proxy responses into logs.
        notices = L10n.text("RuTracker недоступен. Проверьте DNS, TLS и выбранный маршрут; прямого переключения не было.")
    }

    func webView(_ view: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Standard server certificate validation; never provide stored or invented credentials.
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard view === webView, let url = action.request.url else { decisionHandler(.cancel); return }
        let fromForum = view.url.map(TrackerSearchPolicy.allowsForumNavigation) ?? false
        if action.navigationType == .linkActivated, fromForum, TrackerSearchPolicy.allowsMagnet(url) {
            decisionHandler(.cancel); pendingMagnet = url; return
        }
        guard TrackerSearchPolicy.allowsForumNavigation(url) else {
            decisionHandler(.cancel)
            if action.targetFrame?.isMainFrame ?? true { notices = L10n.text("Переход за пределы RuTracker заблокирован.") }
            return
        }
        guard action.targetFrame?.isMainFrame ?? true else { decisionHandler(.cancel); return }
        let method = action.request.httpMethod?.uppercased() ?? "GET"
        guard method == "GET" || method == "HEAD" ||
            (method == "POST" && ["/forum/login.php", "/forum/tracker.php"].contains(url.path)) else {
            decisionHandler(.cancel); return
        }
        if action.navigationType == .linkActivated {
            requestedFile = fromForum && TrackerSearchPolicy.allowsTorrent(url) ? url : nil
        }
        if TrackerSearchPolicy.allowsTorrent(url) {
            // Only a deliberate native button or a link clicked on the canonical forum.
            guard let wanted = requestedFile,
                  TrackerSearchPolicy.topicID(wanted, path: "/forum/dl.php") ==
                    TrackerSearchPolicy.topicID(url, path: "/forum/dl.php") else {
                decisionHandler(.cancel)
                notices = L10n.text("Сначала выберите конкретный торрент.")
                return
            }
        }
        if action.targetFrame == nil {
            // A controlled same-window navigation instead of a new arbitrary browser.
            decisionHandler(.cancel)
            prepare(url)
            return
        }
        if action.shouldPerformDownload && requestedFile != nil && TrackerSearchPolicy.allowsTorrent(url) {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        guard view === webView, response.isForMainFrame, let url = response.response.url,
              TrackerSearchPolicy.allowsForumNavigation(url) else { decisionHandler(.cancel); return }
        if let wanted = requestedFile,
           TrackerSearchPolicy.topicID(url, path: "/forum/dl.php") ==
            TrackerSearchPolicy.topicID(wanted, path: "/forum/dl.php"),
           TrackerSearchPolicy.validTorrentResponse(url: url, mime: response.response.mimeType,
               suggestedFilename: response.response.suggestedFilename, length: response.response.expectedContentLength) {
            decisionHandler(.download); return
        }
        guard response.canShowMIMEType else {
            decisionHandler(.cancel); requestedFile = nil
            notices = L10n.text("Получен неподдерживаемый тип файла; ничего не добавлено.")
            busy = false
            return
        }
        // A login/verification HTML response remains visible; no automatic authentication.
        decisionHandler(.allow)
        if let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            notices = L10n.format("Ответ сервера: %lld", Int64(http.statusCode))
        }
    }
    func webView(_ view: WKWebView, didStartProvisionalNavigation n: WKNavigation!) {
        guard view === webView else { return }
        navigation = n
        startTimeout()
    }
    func webView(_ view: WKWebView, didFinish n: WKNavigation!) {
        guard view === webView, navigation == nil || navigation === n else { return }
        timeoutTask?.cancel(); navigation = nil; busy = false
        requestedFile = nil
        guard let url = view.url, TrackerSearchPolicy.allowsForumNavigation(url) else { return }
        guard url.path == "/forum/tracker.php" || url.path == "/forum/login.php" else { return }
        guard let parser = Bundle.main.url(forResource: "TrackerSearch", withExtension: "js"),
              let source = try? String(contentsOf: parser, encoding: .utf8) else {
            notices = L10n.text("Компонент чтения результатов недоступен."); return
        }
        parserTask?.cancel()
        activeParser = true
        let token = generation
        parserTask = Task { [weak self, weak view] in
            guard let self, let view else { return }
            do {
                let value = try await view.evaluateJavaScript(source, in: nil, contentWorld: .defaultClient)
                guard !Task.isCancelled, generation == token, view === webView, view.url == url else { return }
                activeParser = false
                guard let string = value as? String,
                      let parsed = try? JSONDecoder().decode(TrackerPage.self, from: Data(string.utf8)) else {
                    notices = L10n.text("Не удалось прочитать результаты. Используйте страницу трекера."); return
                }
                if parsed.challenge {
                    page = nil
                    notices = L10n.text("Трекер запросил проверку. Выполните её вручную или откройте официальный сайт в браузере.")
                } else if parsed.loginRequired || url.path == "/forum/login.php" {
                    page = nil
                    notices = L10n.text("Войдите вручную на странице RuTracker, затем повторите поиск.")
                } else if parsed.recognised || parsed.explicitEmpty {
                    page = parsed
                    if parsed.sanitizedRows.isEmpty && !parsed.explicitEmpty {
                        notices = L10n.text("Формат результатов не распознан. Используйте страницу трекера.")
                    } else if parsed.explicitEmpty {
                        notices = L10n.text("По запросу ничего не найдено.")
                    }
                } else {
                    notices = L10n.text("Формат результатов не распознан. Используйте страницу трекера.")
                }
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                activeParser = false
                notices = L10n.text("Не удалось прочитать результаты. Используйте страницу трекера.")
            }
        }
    }
    func webView(_ view: WKWebView, didFail n: WKNavigation!, withError error: Error) {
        if view === webView, navigation == nil || navigation === n { failure(error) }
    }
    func webView(_ view: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: Error) {
        if view === webView, navigation == nil || navigation === n { failure(error) }
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        if view === webView { cancelNavigation(); notices = L10n.text("Страница RuTracker завершилась; повторите поиск.") }
    }
    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ view: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { begin(download, view: view) }
    func webView(_ view: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { begin(download, view: view) }
    private func begin(_ dl: WKDownload, view: WKWebView) {
        timeoutTask?.cancel(); busy = false; navigation = nil
        guard view === webView, !downloading, requestedFile != nil else { dl.cancel { _ in }; return }
        download = dl; downloading = true; dl.delegate = self
        downloadWatchdog?.cancel()
        downloadWatchdog = Task { [weak self, weak dl] in
            let deadline = Date().addingTimeInterval(40)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, let dl, download === dl else { return }
                if Date() >= deadline || dl.progress.completedUnitCount > Int64(TrackerSearchPolicy.maximumTorrentBytes) {
                    cancelDownload()
                    return
                }
            }
        }
    }
    func download(_ dl: WKDownload, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func download(_ dl: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        guard dl === download, let url = request.url, let wanted = requestedFile,
              TrackerSearchPolicy.allowsTorrent(url),
              TrackerSearchPolicy.topicID(url, path: "/forum/dl.php") ==
                TrackerSearchPolicy.topicID(wanted, path: "/forum/dl.php") else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func download(_ dl: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard dl === download, let wanted = requestedFile, let responseURL = response.url,
              TrackerSearchPolicy.topicID(responseURL, path: "/forum/dl.php") ==
                TrackerSearchPolicy.topicID(wanted, path: "/forum/dl.php"),
              TrackerSearchPolicy.validTorrentResponse(url: responseURL, mime: response.mimeType,
                  suggestedFilename: suggestedFilename, length: response.expectedContentLength) else {
            completionHandler(nil); resetDownload(removeFile: true)
            notices = L10n.text("Получен неподдерживаемый тип файла; ничего не добавлено."); return
        }
        do {
            // Ignore every server-suggested filename and use a private random directory.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TorrentFlowTracker-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let target = folder.appendingPathComponent("metadata.torrent")
            downloadFile = target
            completionHandler(target)
        } catch { completionHandler(nil); resetDownload(removeFile: true) }
    }
    func downloadDidFinish(_ dl: WKDownload) {
        guard dl === download, let file = downloadFile else { return }
        guard requestedFile != nil else { resetDownload(removeFile: true); return }
        do {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let count = values.fileSize, count <= TrackerSearchPolicy.maximumTorrentBytes,
                  TrackerSearchPolicy.validTorrentBytes(try Data(contentsOf: file, options: .mappedIfSafe)) else {
                throw EngineFailure(message: "Получен неподдерживаемый тип файла; ничего не добавлено.")
            }
            guard store.importTrackerTorrent(file) else {
                throw EngineFailure(message: "Не удалось получить метаданные торрента.")
            }
            resetDownload(removeFile: false)
            onImport?()
            notices = L10n.text("Метаданные переданы в обычный диалог добавления.")
        } catch {
            resetDownload(removeFile: true)
            notices = L10n.text("Получен неподдерживаемый тип файла; ничего не добавлено.")
        }
    }
    func download(_ dl: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard dl === download else { return }
        resetDownload(removeFile: true)
        notices = L10n.text("Не удалось получить метаданные торрента.")
    }
    private func resetDownload(removeFile: Bool) {
        if removeFile, let file = downloadFile { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        downloadWatchdog?.cancel(); downloadWatchdog = nil
        download = nil; downloadFile = nil; requestedFile = nil; downloading = false
    }
    func cancelDownload() {
        guard let dl = download else { return }
        // Invalidate authorisation before asynchronous cancellation completes.
        requestedFile = nil
        downloadWatchdog?.cancel(); downloadWatchdog = nil
        let folder = downloadFile?.deletingLastPathComponent()
        dl.cancel { [weak self, weak dl] _ in
            // Only our random metadata directory; clean it even if the window closes.
            if let folder { try? FileManager.default.removeItem(at: folder) }
            guard let self, let dl, download === dl else { return }
            resetDownload(removeFile: false)
            notices = L10n.text("Запрос отменён.")
        }
    }
    func confirmMagnet() {
        guard let magnet = pendingMagnet, TrackerSearchPolicy.allowsMagnet(magnet) else { pendingMagnet = nil; return }
        pendingMagnet = nil
        store.importSources([magnet.absoluteString])
        onImport?()
    }
    func dismissMagnet() { pendingMagnet = nil }
    func close() {
        generation = UUID(); timeoutTask?.cancel(); parserTask?.cancel()
        navigation = nil; pendingRequest = nil; pendingMagnet = nil; preparing = false; activeParser = false
        webView?.stopLoading()
        webView?.navigationDelegate = nil; webView?.uiDelegate = nil
        webView = nil; page = nil; busy = false; notices = nil
        if download != nil { cancelDownload() } else { resetDownload(removeFile: true) }
    }
}
