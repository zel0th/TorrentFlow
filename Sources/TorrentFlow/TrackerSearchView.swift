import SwiftUI
import AppKit
import WebKit

struct TrackerSearchView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale
    @StateObject private var model: TrackerSearchController
    @State private var minimumMiB: Int64 = 0
    @State private var confirmForget = false

    init(store: AppStore) {
        _model = StateObject(wrappedValue: TrackerSearchController(store: store))
    }
    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            header
            if let text = model.notices {
                Label(text, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VSplitView {
                results.frame(minHeight: 180, idealHeight: 270)
                webPanel.frame(minHeight: 250, idealHeight: 420)
            }
        }
        .padding(16)
        .frame(minWidth: 850, minHeight: 640)
        .navigationTitle(L10n.text("Поиск RuTracker"))
        .onAppear { model.onImport = { openWindow(id: "main") } }
        .onDisappear { model.onImport = nil; model.close() }
        .confirmationDialog(L10n.text("Выйти и очистить данные RuTracker?"), isPresented: $confirmForget, titleVisibility: .visible) {
            Button(L10n.text("Очистить сеанс"), role: .destructive) { model.forgetSession() }
            Button(L10n.text("Отмена"), role: .cancel) {}
        } message: { Text(L10n.text("Удаляются только локальные данные входа в RuTracker для обоих маршрутов.")) }
        .alert(L10n.text("Добавить magnet в TorrentFlow?"), isPresented: Binding(
            get: { model.pendingMagnet != nil },
            set: { if !$0 { model.dismissMagnet() } }
        )) {
            Button(L10n.text("Добавить")) { model.confirmMagnet() }
            Button(L10n.text("Отмена"), role: .cancel) { model.dismissMagnet() }
        } message: { Text(L10n.text("Проверьте право на загрузку. Будет открыт обычный диалог TorrentFlow.")) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField(L10n.text("Название для поиска"), text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.search() }
                Button(L10n.text("Искать")) { model.search() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.downloading || model.clearingSession || model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(L10n.text("Войти на RuTracker")) { model.login() }.disabled(model.downloading || model.clearingSession)
                Button { model.downloading ? model.cancelDownload() : model.cancelNavigation() } label: {
                    Label(L10n.text("Остановить запрос"), systemImage: "stop.circle")
                }.disabled(!model.busy && !model.downloading)
                Picker(L10n.text("Маршрут RuTracker"), selection: Binding(
                    get: { model.route },
                    set: { model.chooseRoute($0) }
                )) {
                    Text(L10n.text("Прокси из расширения RuTracker")).tag(TrackerRoute.officialProxy)
                    Text(L10n.text("Маршрут macOS")).tag(TrackerRoute.systemRoute)
                }.labelsHidden().disabled(model.downloading || model.clearingSession)
            }
            HStack(spacing: 12) {
                Toggle(L10n.text("Запоминать вход"), isOn: Binding(
                    get: { model.rememberSession },
                    set: { model.setRememberSession($0) }
                )).disabled(model.downloading || model.clearingSession)
                Button(L10n.text("Выйти и очистить сеанс…")) { confirmForget = true }
                    .disabled(model.downloading || model.clearingSession)
                if model.clearingSession { ProgressView().controlSize(.small) }
                Spacer()
            }
            Text(L10n.text("Соединение только с RuTracker. У каждого маршрута свой сеанс; прокси не используется для пиров."))
                .font(.caption).foregroundStyle(.secondary)
            Text(L10n.text("Используйте только раздачи, на загрузку которых у вас есть право."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField(L10n.text("Фильтр названия на странице"), text: $model.filter.title).textFieldStyle(.roundedBorder)
                Text(L10n.text("Размер от, МиБ"))
                TextField("0", value: $minimumMiB, format: .number.grouping(.never)).frame(width: 82).textFieldStyle(.roundedBorder)
                    .onChange(of: minimumMiB) { _, value in
                        model.filter.minBytes = min(max(value, 0), 8_000_000_000) * 1_048_576
                    }
                Text(L10n.text("Сиды от"))
                TextField("0", value: $model.filter.minSeeds, format: .number.grouping(.never)).frame(width: 60).textFieldStyle(.roundedBorder)
                    .onChange(of: model.filter.minSeeds) { _, value in if value < 0 { model.filter.minSeeds = 0 } }
                Picker(L10n.text("Дата размещения"), selection: $model.filter.maxAgeDays) {
                    Text(L10n.text("Любая дата")).tag(0)
                    ForEach([7, 30, 365], id: \.self) { days in
                        Text(L10n.format("Последние %lld дн.", Int64(days))).tag(days)
                    }
                }.labelsHidden().frame(width: 150)
            }
            HStack {
                Text(L10n.format("На этой странице: %lld", Int64(model.results.count))).foregroundStyle(.secondary)
                if !model.results.isEmpty {
                    Text(L10n.text("Выберите строку, чтобы открыть описание внизу"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.text("Предыдущая страница")) { if let url = model.previous { model.paginate(url) } }
                    .disabled(model.previous == nil || model.busy || model.downloading)
                Button(L10n.text("Следующая страница")) { if let url = model.next { model.paginate(url) } }
                    .disabled(model.next == nil || model.busy || model.downloading)
            }.font(.caption)
            if model.results.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("Результаты RuTracker"), systemImage: "magnifyingglass")
                } description: {
                    Text(L10n.text("Введите запрос или воспользуйтесь страницей трекера ниже."))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let revision = model.resultSelection.revision
                Table(model.results, selection: Binding<TrackerResult.ID?>(
                    get: { model.resultSelection.id },
                    set: { model.selectResult($0, revision: revision) }
                ), sortOrder: $model.sortOrder) {
                    TableColumn(L10n.text("Название"), sortUsing: TrackerResultComparator(column: .title)) { row in
                        Text(row.title).fontWeight(.medium).lineLimit(1).help(row.title)
                    }.width(min: 200, ideal: 330)
                    TableColumn(L10n.text("Размер"), sortUsing: TrackerResultComparator(column: .size)) { row in
                        Text(row.sizeBytes.map(bytes) ?? "—").monospacedDigit()
                    }.width(min: 74, ideal: 94)
                    TableColumn(L10n.text("Сиды"), sortUsing: TrackerResultComparator(column: .seeds)) { row in
                        Text(row.seeds.map { String($0) } ?? "—").monospacedDigit()
                    }.width(min: 45, ideal: 60)
                    TableColumn(L10n.text("Личи"), sortUsing: TrackerResultComparator(column: .leeches)) { row in
                        Text(row.leeches.map { String($0) } ?? "—").monospacedDigit()
                    }.width(min: 45, ideal: 60)
                    TableColumn(L10n.text("Дата размещения"), sortUsing: TrackerResultComparator(column: .date)) { row in
                        Text(row.date.map { $0.formatted(date: .numeric, time: .omitted) } ?? "—").monospacedDigit()
                    }.width(min: 90, ideal: 120)
                }
                // Recreate only when the page/filter identity changes, not when
                // headers reorder the same rows. Ignore late selection callbacks.
                .id(revision)
                .disabled(model.busy || model.downloading || model.clearingSession)
                .accessibilityHint(L10n.text("Выберите строку, чтобы открыть описание внизу"))
            }
        }
    }
    private var webPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(L10n.text("Страница RuTracker")).font(.headline)
                Button(L10n.text("Назад")) { model.back() }.disabled(model.busy || model.downloading || model.webView?.canGoBack != true)
                Spacer()
                if model.busy || model.downloading { ProgressView().controlSize(.small) }
                // The system can offer AutoFill in its own supported field menu.
                // This is a hint, not an app reading Apple Passwords.
                // User-initiated fallback only; no external login/session transfer.
                Button(L10n.text("Открыть официальный сайт в браузере")) {
                    let url = TrackerSearchPolicy.searchURL(model.query) ?? TrackerSearchPolicy.forumBase
                    NSWorkspace.shared.open(url)
                }
            }
            Text(L10n.text("Автозаполнение: меню поля, если доступно в macOS; иначе введите данные из приложения «Пароли» вручную."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let browser = model.webView {
                let openingTopic = model.busy && model.resultSelection.id != nil
                ZStack {
                    // Keep the authenticated WKWebView itself mounted. Hide and
                    // disable its previous contents while the selected topic loads.
                    EmbeddedTrackerPage(webView: browser).id(ObjectIdentifier(browser))
                        .opacity(openingTopic ? 0 : 1)
                        .allowsHitTesting(!openingTopic)
                        .accessibilityHidden(openingTopic)
                    if openingTopic {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text(L10n.text("Открываем описание…")).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .windowBackgroundColor))
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ContentUnavailableView {
                    Label(L10n.text("Изолированный сеанс"), systemImage: "network")
                } description: {
                    Text(model.rememberSession
                         ? L10n.text("Войдите на странице. Сеанс сохраняется в отдельном профиле WebKit, пока его принимает сайт. Пароль приложение не хранит.")
                         : L10n.text("Вход выполняется вручную на странице. Пароль и cookies не сохраняются после закрытия окна."))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
private struct EmbeddedTrackerPage: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
