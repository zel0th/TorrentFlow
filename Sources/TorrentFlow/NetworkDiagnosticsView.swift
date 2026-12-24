import SwiftUI

/// Passive view into the active engine. Refreshing does not resolve hosts,
/// announce, send peers traffic, or change route/proxy settings.
struct NetworkDiagnosticsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject var store: AppStore
    @ViewState private var refreshedAt: Date?
    var body: some View {
        let _ = locale
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    PanelTitle(title: L10n.text("Диагностика сети"), subtitle: L10n.text("Наблюдения активного сеанса без новых сетевых запросов"))
                    Spacer()
                    Button { Task { await refresh() } } label: { Label(L10n.text("Обновить"), systemImage: "arrow.clockwise") }
                }
                GroupBox(L10n.text("Текущий маршрут")) {
                    VStack(alignment: .leading, spacing: 9) {
                        Label(store.networkStatus.label, systemImage: store.networkStatus.blocked ? "exclamationmark.shield" : "network")
                            .foregroundStyle(store.networkStatus.blocked ? Color.orange : Color.primary)
                        if store.engine.startupInterface.enabled {
                            let adapter = store.interfaceInventory.interfaces.first { $0.name == store.engine.startupInterface.name }
                            if let adapter {
                                Text(adapter.addresses.joined(separator: ", ")).font(.caption).textSelection(.enabled)
                            } else { Text(L10n.text("Выбранный интерфейс не обнаружен при последнем обновлении")).font(.caption).foregroundStyle(.secondary) }
                        }
                        if store.preferences.socks5Proxy.route != store.engine.startupProxy || store.preferences.interfaceProfile.route != store.engine.startupInterface {
                            Text(L10n.text("Изменения вступят в силу после перезапуска TorrentFlow.")).foregroundStyle(.orange).font(.caption)
                        }
                        Text(L10n.text("Название адаптера не подтверждает VPN. Привязка libtorrent не гарантирует маршрут всех подключений и DNS. Это не системный kill switch."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox(L10n.text("Поиск пиров и DNS")) {
                    VStack(alignment: .leading, spacing: 11) {
                        LabeledContent(L10n.text("DHT движка")) {
                            Text(store.networkStatus.dhtRunning.map { $0 ? L10n.text("Запущен") : L10n.text("Не запущен") } ?? L10n.text("Нет наблюдений"))
                        }
                        LabeledContent(L10n.text("Загрузки с наблюдаемыми ошибками DNS")) {
                            Text(store.downloads.filter { !($0.dnsFailedTrackers?.isEmpty ?? true) }.count.formatted())
                        }
                        LabeledContent(L10n.text("Загрузки с наблюдаемыми ошибками маршрута")) {
                            Text(store.downloads.filter { !($0.routeFailedTrackers?.isEmpty ?? true) }.count.formatted())
                        }
                        Text(L10n.text("DHT может быть запущен без доступных пиров. Ошибки DNS и маршрута взяты из последних ответов трекеров; отсутствие ошибки не доказывает доступность сети."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.padding(9)
                }
                GroupBox(L10n.text("Последние состояния трекеров выбранной загрузки")) {
                    if let transfer = store.selected {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(transfer.name).font(.headline).lineLimit(2)
                            LabeledContent(L10n.text("DHT для этой загрузки")) {
                                Text(transfer.dhtEligible.map { $0 ? L10n.text("Разрешён правилами раздачи") : L10n.text("Недоступен") } ?? L10n.text("Нет наблюдений"))
                            }
                            LabeledContent(L10n.text("Состояние загрузки")) { Text(transfer.status) }
                            if let observations = transfer.trackerObservations, !observations.isEmpty {
                                ForEach(Array(observations.enumerated()), id: \.offset) { _, tracker in
                                    HStack {
                                        Text(tracker.safeEndpoint).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                        Spacer()
                                        Text(title(tracker.state)).foregroundStyle(tracker.state == "responded" ? Color.green : tracker.state == "unknown" || tracker.state == "pending" ? .secondary : .orange)
                                    }.font(.callout)
                                    Divider()
                                }
                                if transfer.trackers.count > observations.count {
                                    Text(L10n.format("Показано %lld из %lld трекеров", Int64(observations.count), Int64(transfer.trackers.count))).font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                Text(L10n.text("Нет наблюдений трекеров. Это не подтверждает успешное подключение.")).foregroundStyle(.secondary).font(.caption)
                            }
                            Text(L10n.text("Пути и параметры URL не показаны: они могут содержать ключи доступа. Состояние относится к последнему обмену, не к отдельному активному тесту."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(L10n.text("Выберите загрузку в главном окне для просмотра её трекеров.")).padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let refreshedAt {
                    Text(L10n.format("Последний запрос обновления: %@", refreshedAt.formatted(.dateTime.hour().minute().second().locale(L10n.locale))))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(20)
        }.frame(minWidth: 620, minHeight: 450)
        .task { await refresh() }
        .preferredColorScheme(store.preferences.appearance == "light" ? .light : store.preferences.appearance == "dark" ? .dark : nil)
    }
    private func refresh() async {
        await store.refreshInterfaces()
        await store.refresh()
        refreshedAt = Date()
    }
    private func title(_ state: String) -> String {
        switch state {
        case "responded": L10n.text("Был успешный ответ")
        case "mixed": L10n.text("Смешанные результаты")
        case "dns": L10n.text("Ошибка DNS")
        case "route": L10n.text("Ошибка маршрута")
        case "error": L10n.text("Ошибка ответа или соединения")
        case "pending": L10n.text("Ожидание ответа")
        default: L10n.text("Нет наблюдений")
        }
    }
}
