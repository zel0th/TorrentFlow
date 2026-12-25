import SwiftUI

/// Sizes in macOS points. The scene and its content share these constraints.
enum SettingsWindowLayout {
    static let defaultWidth: CGFloat = 1060
    static let defaultHeight: CGFloat = 780
    static let minimumWidth: CGFloat = 720
    static let minimumHeight: CGFloat = 480
    static let networkColumnsWidth: CGFloat = 940 // viewport, before page padding
}

struct SettingsView: View {
    @ObservedObject var store: AppStore
    @ViewState private var selectedTab: Int
    init(store: AppStore, initialTab: Int = 0) {
        self.store = store
        _selectedTab = ViewState(initialValue: initialTab)
    }
    var body: some View {
        VStack(spacing: 8) {
            Picker(L10n.text("Настройки"), selection: $selectedTab) {
                Text(L10n.text("Основные")).tag(0)
                Text(L10n.text("Загрузки")).tag(1)
                Text(L10n.text("Скорость")).tag(2)
                Text(L10n.text("Сеть")).tag(3)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 620).padding(.top, 8)
            GeometryReader { viewport in
                // A single, stable viewport keeps tabs and controls accessible at
                // smaller sizes. No scrolling is needed when the page fits.
                ScrollView(.vertical) {
                    page(wideNetwork: viewport.size.width >= SettingsWindowLayout.networkColumnsWidth)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .frame(minHeight: viewport.size.height, alignment: .topLeading)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }.padding(16)
            .frame(minWidth: SettingsWindowLayout.minimumWidth,
                   idealWidth: SettingsWindowLayout.defaultWidth, maxWidth: .infinity,
                   minHeight: SettingsWindowLayout.minimumHeight,
                   idealHeight: SettingsWindowLayout.defaultHeight, maxHeight: .infinity)
            .environment(\.locale, L10n.locale)
            .preferredColorScheme(store.preferences.appearance == "light" ? .light : store.preferences.appearance == "dark" ? .dark : nil)
    }
    @ViewBuilder private func page(wideNetwork: Bool) -> some View {
        switch selectedTab {
        case 1: downloads
        case 2: speed
        case 3: network(wide: wideNetwork)
        default: general
        }
    }
    private var general: some View {
        VStack(alignment: .leading, spacing: 20) {
            PanelTitle(title: L10n.text("Основные"), subtitle: L10n.text("Внешний вид и поведение приложения"))
            GroupBox {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 18) {
                    GridRow {
                        Text(L10n.text("Язык"))
                        Picker(L10n.text("Язык приложения"), selection: $store.preferences.language) {
                            Text(L10n.text("Автоматически (язык macOS)")).tag("system")
                            Text("Русский").tag("ru")
                            Text("English").tag("en")
                        }.labelsHidden().frame(width: 310)
                    }
                    GridRow { Text(L10n.text("Оформление")); Picker(L10n.text("Оформление"), selection: $store.preferences.appearance) { Text(L10n.text("Системное")).tag("system"); Text(L10n.text("Светлое")).tag("light"); Text(L10n.text("Тёмное")).tag("dark") }.labelsHidden().frame(width: 260) }
                    GridRow { Text(L10n.text("Шрифт фильтров")); Picker(L10n.text("Размер шрифта"), selection: $store.preferences.filterFont) { Text(L10n.text("Крупный · 17 пт")).tag(17.0); Text(L10n.text("Ещё крупнее · 19 пт")).tag(19.0) }.labelsHidden().frame(width: 260) }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle(L10n.text("Подтверждать удаление загрузки из списка"), isOn: $store.preferences.confirmRemove)
            Text(L10n.text("Liquid Glass следует системным настройкам прозрачности и контрастности.")).font(.callout).foregroundStyle(.secondary)
            Link(L10n.text("Открыть выпуски на GitHub"), destination: URL(string: "https://github.com/zel0th/TorrentFlow/releases")!)
            Text(L10n.text("Обновления проверяются вручную на странице выпусков. Приложение не загружает и не устанавливает их самостоятельно."))
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack { Text("TorrentFlow \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.10")"); Spacer(); Text("libtorrent \(TorrentEngine.version)") }.font(.caption).foregroundStyle(.secondary)
        }.padding(18)
    }
    private var downloads: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: L10n.text("Загрузки"), subtitle: L10n.text("Место сохранения и запуск новых задач"))
            GroupBox(L10n.text("Папка по умолчанию")) {
                HStack { Image(systemName: "folder.fill").foregroundStyle(FlowStyle.accent); Text(store.preferences.downloadPath).lineLimit(2).truncationMode(.middle).help(store.preferences.downloadPath); Spacer(); Button(L10n.text("Выбрать…")) { store.chooseFolder(store.preferences.downloadPath) { store.preferences.downloadPath = $0 } } }.padding(12)
            }
            Toggle(L10n.text("Начинать загрузку сразу после подтверждения"), isOn: $store.preferences.startImmediately)
            VStack(alignment: .leading, spacing: 5) {
                Toggle(L10n.text("Не переводить Mac в сон во время загрузки"), isOn: $store.preferences.preventSleepWhileDownloading)
                Text(L10n.text("Экран может погаснуть. После паузы или завершения загрузок обычный режим сна восстановится."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.text("Выбор файлов перед каждым добавлением"), systemImage: "checklist").font(.headline)
                    Text(L10n.text("Для .torrent и magnet всегда открывается окно с папкой, файлами и приоритетами. В magnet сначала загружаются только метаданные.")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox(L10n.text("Очередь")) {
                VStack(alignment: .leading, spacing: 9) {
                    Stepper(L10n.format("Активные загрузки очереди: %lld", Int64(store.preferences.queueDownloads)), value: $store.preferences.queueDownloads, in: 1...50)
                    Stepper(L10n.format("Активные раздачи очереди: %lld", Int64(store.preferences.queueSeeds)), value: $store.preferences.queueSeeds, in: 1...50)
                    Text(L10n.text("Лимиты действуют на задачи, явно переданные в очередь. Ручной запуск и пауза выводят задачу из неё; проверки файлов и внутренний планировщик могут влиять на момент запуска."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(12)
            }
            Text(L10n.text("Задачи и их прогресс сохраняются автоматически. Удаление из списка сохраняет файлы на диске.")).font(.callout).foregroundStyle(.secondary)
        }.padding(18)
    }
    private var speed: some View {
        VStack(alignment: .leading, spacing: 16) {
            PanelTitle(title: L10n.text("Скорость"), subtitle: L10n.text("Лимиты в КиБ/с · 0 — без ограничения"))
            GroupBox(L10n.text("Обычный режим")) {
                HStack(spacing: 30) { number(L10n.text("Загрузка"), value: $store.preferences.downLimit); number(L10n.text("Отдача"), value: $store.preferences.upLimit) }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox(L10n.text("Тихий режим")) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 30) { number(L10n.text("Загрузка"), value: $store.preferences.altDown); number(L10n.text("Отдача"), value: $store.preferences.altUp) }
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle(L10n.text("Включить тихий режим"), isOn: $store.preferences.alternate)
                        Text(L10n.text("Использует отдельные лимиты загрузки и отдачи, чтобы оставить больше скорости другим приложениям. Быстро переключается кнопкой с черепахой внизу окна."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox(L10n.text("Ежедневное расписание тихого режима")) {
                VStack(alignment: .leading, spacing: 11) {
                    Toggle(L10n.text("Включить по времени"), isOn: $store.preferences.bandwidthSchedule.enabled)
                    HStack(spacing: 24) {
                        scheduleTime(L10n.text("С"), minute: $store.preferences.bandwidthSchedule.startMinute)
                        scheduleTime(L10n.text("До"), minute: $store.preferences.bandwidthSchedule.endMinute)
                    }.disabled(!store.preferences.bandwidthSchedule.enabled)
                    if store.preferences.bandwidthSchedule.enabled && !store.preferences.bandwidthSchedule.isValid {
                        Text(L10n.text("Укажите разное время начала и окончания.")).font(.caption).foregroundStyle(.orange)
                    }
                    Text(L10n.text("Расписание повторяется каждый день по местному времени, в том числе через полночь. Ручное включение тихого режима действует независимо от расписания."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if store.scheduledQuiet { Label(L10n.text("Тихий режим по расписанию"), systemImage: "clock.fill").foregroundStyle(.orange) }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text(L10n.text("Остановить раздачу при рейтинге"))
                TextField("0", value: Binding(get: { store.preferences.ratioLimit }, set: { store.preferences.ratioLimit = min(1000, max(0, $0)) }), format: .number).frame(width: 70).textFieldStyle(.roundedBorder)
                Text(L10n.text("0 — без ограничения")).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18)
    }
    private func scheduleTime(_ title: String, minute: Binding<Int>) -> some View {
        let safeValue = min(1439, max(0, minute.wrappedValue))
        let hour = Binding(get: { min(1439, max(0, minute.wrappedValue)) / 60 }, set: { minute.wrappedValue = $0 * 60 + min(1439, max(0, minute.wrappedValue)) % 60 })
        let remainder = Binding(get: { min(1439, max(0, minute.wrappedValue)) % 60 }, set: { minute.wrappedValue = min(1439, max(0, minute.wrappedValue)) / 60 * 60 + $0 })
        return HStack(spacing: 6) {
            Text(title)
            Picker(L10n.text("Часы"), selection: hour) { ForEach(0..<24) { Text(String(format: "%02d", $0)).tag($0) } }.labelsHidden().frame(width: 65).accessibilityLabel(L10n.text("Часы"))
            Text(":")
            Picker(L10n.text("Минуты"), selection: remainder) { ForEach(0..<60) { Text(String(format: "%02d", $0)).tag($0) } }.labelsHidden().frame(width: 65).accessibilityLabel(L10n.text("Минуты"))
        }.accessibilityElement(children: .contain).accessibilityLabel(title + " " + String(format: "%02d:%02d", safeValue / 60, safeValue % 60))
    }
    private func network(wide: Bool) -> some View {
        // AnyLayout preserves the two existing cards and their editing state
        // while the window crosses the two-column threshold.
        let profiles = wide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 13))
        return VStack(alignment: .leading, spacing: 13) {
            PanelTitle(title: L10n.text("Сеть"), subtitle: L10n.text("Подключения к пирам и входящий порт"))
            GroupBox {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 14) {
                    GridRow { Text(L10n.text("Входящий порт")); TextField("51413", value: bounded($store.preferences.port, 1024...65535), format: .number.grouping(.never)).frame(width: 100).textFieldStyle(.roundedBorder).disabled(store.engine.startupProxy.enabled) }
                    GridRow { Text(L10n.text("Максимум соединений")); TextField("400", value: bounded($store.preferences.connections, 20...5000), format: .number.grouping(.never)).frame(width: 100).textFieldStyle(.roundedBorder) }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 9) {
                Toggle(L10n.text("Автоматическая переадресация порта · UPnP / NAT-PMP"), isOn: $store.preferences.portMapping)
                    .disabled(store.engine.startupProxy.enabled || store.engine.startupInterface.enabled)
                HStack(spacing: 35) {
                    Toggle(L10n.text("Поиск пиров через DHT"), isOn: $store.preferences.dht)
                        .disabled(store.engine.startupProxy.enabled || store.networkStatus.blocked)
                    Toggle(L10n.text("Локальные пиры · LSD"), isOn: $store.preferences.lsd)
                        .disabled(store.engine.startupProxy.enabled || store.engine.startupInterface.enabled)
                }
            }
            Toggle(L10n.text("Требовать шифрование соединений с пирами"), isOn: $store.preferences.requireEncryption)
            Text(L10n.text("По умолчанию шифрование предпочтительно. Требование шифрования может уменьшить число доступных пиров. Обмен пирами PEX включён.")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            profiles {
                interfaceSettings.frame(maxWidth: .infinity, alignment: .topLeading)
                socks5Settings.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }.padding(18)
        .task { await store.refreshInterfaces() }
    }
    private var interfaceSettings: some View {
        let saved = store.preferences.interfaceProfile
        let active = store.engine.startupInterface
        return GroupBox(L10n.text("Профиль сетевого интерфейса")) {
            VStack(alignment: .leading, spacing: 10) {
                Label(store.networkStatus.label, systemImage: store.networkStatus.blocked ? "exclamationmark.shield" : "network")
                    .foregroundStyle(store.networkStatus.blocked ? Color.orange : Color.primary)
                HStack {
                    Picker(L10n.text("Использовать интерфейс"), selection: Binding(
                        get: { saved.enabled ? saved.name : "" },
                        set: { store.confirmInterface($0) }
                    )) {
                        Text(L10n.text("Автоматически (маршрут macOS)")).tag("")
                        if saved.enabled && !saved.name.isEmpty &&
                            !store.interfaceInventory.interfaces.contains(where: { $0.name == saved.name }) {
                            Text(L10n.format("%@ (не обнаружен)", saved.name)).tag(saved.name)
                        }
                        ForEach(store.interfaceInventory.interfaces) { adapter in
                            Text(adapter.name + " · " + adapter.addresses.joined(separator: ", ")).tag(adapter.name)
                        }
                    }.labelsHidden()
                    Button { Task { await store.refreshInterfaces() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.help(L10n.text("Обновить список интерфейсов"))
                }
                if !store.interfaceInventory.available {
                    Text(L10n.text("Интерфейсы не удалось проверить")).font(.caption).foregroundStyle(.secondary)
                }
                if saved.enabled {
                    // Full labels remain readable even when this card shares a row.
                    VStack(alignment: .leading, spacing: 6) {
                        Button(L10n.text("Подтвердить текущий адрес интерфейса")) {
                            let name = saved.name
                            Task {
                                await store.refreshInterfaces()
                                store.confirmInterface(name)
                            }
                        }.disabled(!store.interfaceInventory.interfaces.contains(where: { $0.name == saved.name }))
                        Button(L10n.text("Сбросить профиль")) { store.confirmInterface("") }
                    }
                }
                if saved.route != active || (store.networkStatus.blocked && saved.enabled) {
                    Text(L10n.text("Проверьте выбранный интерфейс и перезапустите TorrentFlow."))
                        .font(.callout).foregroundStyle(Color.orange)
                }
                Text(L10n.text("Выбирайте интерфейс своего VPN вручную. При отключении или смене его адреса весь сеанс ставится на паузу до перезапуска. SOCKS5, локальный поиск пиров и переадресация портов несовместимы с этим режимом."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(L10n.text("Название адаптера не подтверждает VPN. Привязка libtorrent не гарантирует маршрут всех подключений и DNS. Это не системный kill switch."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var socks5Settings: some View {
        let saved = store.preferences.socks5Proxy
        let current = store.engine.startupProxy
        return GroupBox(L10n.text("Прокси TorrentFlow")) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.text("Использовать SOCKS5"), isOn: $store.preferences.socks5Proxy.enabled)
                    .disabled(store.preferences.interfaceProfile.enabled)
                if saved.enabled {
                    HStack {
                        TextField(L10n.text("Хост прокси"), text: $store.preferences.socks5Proxy.host)
                            .textFieldStyle(.roundedBorder)
                        TextField(L10n.text("Порт прокси"), value: bounded($store.preferences.socks5Proxy.port, 1...65535), format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder).frame(width: 100)
                    }
                    if !saved.isUsable {
                        Label(L10n.text("Укажите имя хоста или IP-адрес прокси и порт."), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(Color.orange)
                    }
                }
                if saved.route != current {
                    Text(L10n.text("Изменения вступят в силу после перезапуска TorrentFlow.")).font(.callout).foregroundStyle(.secondary)
                }
                Text(L10n.text("Укажи доверенный SOCKS5 без имени и пароля. Если прокси недоступен, прямого подключения не будет. Системные DNS и VPN не меняются."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if saved.enabled || current.enabled {
                    Text(L10n.text("В режиме SOCKS5 отключены DHT, локальный поиск пиров, входящие подключения и переадресация портов. Для UDP-трекеров сервер должен поддерживать UDP ASSOCIATE."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func number(_ title: String, value: Binding<Int>) -> some View {
        HStack { Text(title); TextField("0", value: bounded(value, 0...1_000_000), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 100) }
    }
    private func bounded(_ b: Binding<Int>, _ range: ClosedRange<Int>) -> Binding<Int> { Binding(get: { b.wrappedValue }, set: { b.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }) }
}
