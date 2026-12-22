import SwiftUI
import AppKit
import WebKit

struct TrackerSearchView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale
    @StateObject private var model: TrackerSearchController
    @State private var minimumMiB: Int64 = 0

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
                    .disabled(model.downloading || model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(L10n.text("Войти на RuTracker")) { model.login() }.disabled(model.downloading)
                Button { model.downloading ? model.cancelDownload() : model.cancelNavigation() } label: {
                    Label(L10n.text("Остановить запрос"), systemImage: "stop.circle")
                }.disabled(!model.busy && !model.downloading)
                Picker(L10n.text("Маршрут RuTracker"), selection: Binding(
                    get: { model.route },
                    set: { model.chooseRoute($0) }
                )) {
                    Text(L10n.text("Прокси из расширения RuTracker")).tag(TrackerRoute.officialProxy)
                    Text(L10n.text("Маршрут macOS")).tag(TrackerRoute.systemRoute)
                }.labelsHidden().disabled(model.downloading)
            }
            Text(L10n.text("Соединение только с RuTracker. Смена маршрута закрывает вход; прокси не используется для пиров."))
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
                List(model.results) { row in
                    HStack(alignment: .center, spacing: 12) {
                        Text(row.title).fontWeight(.medium).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.sizeBytes.map(bytes) ?? "—").monospacedDigit().frame(width: 95)
                        Text(row.seeds.map { String($0) } ?? "—").monospacedDigit().frame(width: 50)
                        Text(row.date.map { $0.formatted(date: .numeric, time: .omitted) } ?? "—").monospacedDigit().frame(width: 90)
                        Button(L10n.text("Описание")) { model.describe(row) }.disabled(model.busy || model.downloading)
                        if row.downloadURL != nil {
                            Button(L10n.text("Добавить .torrent")) { model.requestTorrent(row) }.disabled(model.busy || model.downloading)
                        }
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .contain)
                }.listStyle(.inset)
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
                // User-initiated fallback only; no external login/session transfer.
                Button(L10n.text("Открыть официальный сайт в браузере")) {
                    let url = TrackerSearchPolicy.searchURL(model.query) ?? TrackerSearchPolicy.forumBase
                    NSWorkspace.shared.open(url)
                }
            }
            if let browser = model.webView {
                EmbeddedTrackerPage(webView: browser).id(ObjectIdentifier(browser))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ContentUnavailableView {
                    Label(L10n.text("Изолированный сеанс"), systemImage: "network")
                } description: {
                    Text(L10n.text("Вход выполняется вручную на странице. Пароль и cookies не сохраняются после закрытия окна."))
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
