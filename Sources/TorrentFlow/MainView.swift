import SwiftUI
import AppKit

struct MainView: View {
    @Environment(\.locale) private var locale
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var store: AppStore
    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            TransferFilterBar(store: store)
            if store.inspector {
                VSplitView {
                    downloadList.frame(minHeight: 220, idealHeight: 380, maxHeight: .infinity)
                    InspectorView(store: store)
                        .frame(minHeight: 210, idealHeight: 280, maxHeight: .infinity)
                }
            } else {
                downloadList.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if store.networkStatus.blocked {
                Label(L10n.format("Сеанс приостановлен: %@", store.networkStatus.label), systemImage: "exclamationmark.shield")
                    .font(.callout).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 6)
            }
            statusBar
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle("TorrentFlow")
        .navigationSubtitle(store.filter.title)
        .toolbar {
            // Keep tracker search separate from the crowded primary transfer group,
            // and visibly distinct from the download-name search field.
            ToolbarItemGroup(placement: .navigation) {
                Button { openWindow(id: "network-diagnostics") } label: { Label(L10n.text("Диагностика сети"), systemImage: "network.badge.shield.half.filled") }
                    .help(L10n.text("Диагностика сети"))
                Button { openWindow(id: "rutracker-search") } label: {
                    Label(L10n.text("Поиск RuTracker"), systemImage: "globe")
                        .labelStyle(.titleAndIcon)
                }.help(L10n.text("Поиск RuTracker…"))
                    .accessibilityIdentifier("rutracker-search-toolbar")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: store.openFiles) { Label(L10n.text("Открыть торрент"), systemImage: "plus") }.help(L10n.text("Открыть торрент · ⌘O"))
                Button { store.showMagnet = true } label: { Label(L10n.text("Magnet-ссылка"), systemImage: "link") }.help(L10n.text("Открыть magnet-ссылку · ⌘L"))
                Divider()
                Button { if let t = store.selected { store.command(t.id, t.paused ? "resume" : "pause") } } label: { Label(store.selected?.paused == true ? L10n.text("Возобновить") : L10n.text("Пауза"), systemImage: store.selected?.paused == true ? "play.fill" : "pause.fill") }.disabled(store.selected == nil)
                Menu {
                    if let transfer = store.selected {
                        Button(L10n.text("Удалить из списка…"), role: .destructive) { store.remove(transfer.id) }.disabled(store.busy)
                        Button(L10n.text("Удалить вместе с файлами…"), role: .destructive) { store.requestRemoveWithFiles(transfer.id) }.disabled(store.busy)
                    }
                } label: { Label(L10n.text("Удалить"), systemImage: "trash") }.disabled(store.selected == nil || store.busy)
                Button { store.inspector.toggle() } label: { Label(L10n.text("Инспектор"), systemImage: "rectangle.bottomthird.inset.filled") }.help(L10n.text("Показать инспектор · ⌥⌘I"))
            }
        }
        .searchable(text: $store.search, placement: .toolbar, prompt: L10n.text("Имя загрузки"))
        .frame(minWidth: 1060, minHeight: 650)
        .preferredColorScheme(store.preferences.appearance == "light" ? .light : store.preferences.appearance == "dark" ? .dark : nil)
        .sheet(isPresented: Binding(get: { store.editingCategoryID != nil }, set: { if !$0 { store.editingCategoryID = nil } })) {
            categoryEditor
        }
        .sheet(isPresented: $store.showMagnet) { MagnetView(store: store) }
        .sheet(isPresented: Binding(get: { store.draftID != nil }, set: { if !$0 { store.finishDraft(cancel: true) } })) { AddTransferView(store: store).id(store.draftID) }
        .alert(L10n.text("Не удалось выполнить операцию"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button(L10n.text("Понятно"), role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .confirmationDialog(store.chooseRemovalMode ? L10n.text("Удалить") : store.removeFiles ? L10n.text("Удалить загрузку вместе с файлами?") : L10n.text("Удалить загрузку из списка?"), isPresented: Binding(get: { store.removeID != nil }, set: { if !$0 { store.removeID = nil } }), titleVisibility: .visible) {
            if store.chooseRemovalMode {
                Button(L10n.text("Удалить из списка")) { store.confirmRemoval(withFiles: false) }.disabled(store.busy)
                Button(L10n.text("Переместить файлы в Корзину"), role: .destructive) { store.confirmRemoval(withFiles: true) }.disabled(store.busy)
            } else {
                Button(store.removeFiles ? L10n.text("Переместить файлы в Корзину") : L10n.text("Удалить из списка"), role: .destructive) { store.confirmRemoval() }.disabled(store.busy)
            }
            Button(L10n.text("Отмена"), role: .cancel) { store.removeID = nil }
        } message: { if !store.chooseRemovalMode { Text(store.removeFiles ? L10n.text("Файлы этой загрузки будут перемещены в Корзину, а задача исчезнет из списка. Файлы можно восстановить из Корзины.") : L10n.text("Загруженные файлы останутся на диске.")) } }
        .dropDestination(for: URL.self) { urls, _ in
            let accepted = urls.filter { $0.scheme == "magnet" || $0.pathExtension.lowercased() == "torrent" }
            store.importSources(accepted.map { $0.isFileURL ? $0.path : $0.absoluteString }); return !accepted.isEmpty
        }
        .onOpenURL { url in store.importSources([url.isFileURL ? url.path : url.absoluteString]) }
    }
    private var downloadList: some View {
        let queueRanks = store.queueRanks
        return Group {
            if store.downloads.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("Готов к загрузкам"), systemImage: "arrow.down.circle")
                } description: {
                    Text(L10n.text("Откройте .torrent или вставьте magnet-ссылку.\nВыберите папку, файлы и приоритеты перед стартом."))
                } actions: {
                    HStack {
                        Button(L10n.text("Открыть торрент…"), action: store.openFiles).buttonStyle(.glassProminent)
                        Button(L10n.text("Magnet-ссылка…")) { store.showMagnet = true }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $store.selectedID) {
                    ForEach(store.visible) { transfer in
                        TransferRow(transfer: transfer, category: store.categories.label(for: transfer.id), queueRank: queueRanks[transfer.id]).tag(transfer.id)
                            .contextMenu { transferActions(transfer) }
                    }
                }
                .onKeyPress(keys: [.delete, .deleteForward], phases: .down) { press in
                    guard press.modifiers.isEmpty,
                          !(NSApp.keyWindow?.firstResponder is NSTextView),
                          !(NSApp.keyWindow?.firstResponder is NSTextField),
                          let id = store.selectedID, store.visible.contains(where: { $0.id == id })
                    else { return .ignored }
                    store.requestRemovalChoice(id)
                    return .handled
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .overlay {
                    if store.visible.isEmpty {
                        ContentUnavailableView(L10n.text("Ничего не найдено"), systemImage: "line.3.horizontal.decrease", description: Text(L10n.text("Измените фильтр или поисковый запрос.")))
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
    @ViewBuilder private func transferActions(_ transfer: Transfer) -> some View {
        Button(transfer.paused ? L10n.text("Возобновить") : L10n.text("Приостановить")) { store.command(transfer.id, transfer.paused ? "resume" : "pause") }
        Button(L10n.text("Показать в Finder")) { store.reveal(transfer) }
        Button(L10n.text("Проверить файлы")) { store.command(transfer.id, "verify") }
        Button(L10n.text("Изменить категорию…")) { store.editCategory(transfer.id) }
        Menu(L10n.text("Очередь")) {
            Button(L10n.text("Поставить в очередь")) { store.command(transfer.id, "enqueue") }.disabled(transfer.managed)
            if transfer.managed {
                Button(L10n.text("Запустить вне очереди")) { store.command(transfer.id, "resume") }
                Button(L10n.text("Убрать из очереди и приостановить")) { store.command(transfer.id, "pause") }
                Divider()
                Button(L10n.text("В начало очереди")) { store.command(transfer.id, "queue-top") }.disabled(transfer.queueOrder == nil)
                Button(L10n.text("Выше в очереди")) { store.command(transfer.id, "queue-up") }.disabled(transfer.queueOrder == nil)
                Button(L10n.text("Ниже в очереди")) { store.command(transfer.id, "queue-down") }.disabled(transfer.queueOrder == nil)
                Button(L10n.text("В конец очереди")) { store.command(transfer.id, "queue-bottom") }.disabled(transfer.queueOrder == nil)
            }
        }
        Divider()
        Button(L10n.text("Удалить из списка…"), role: .destructive) { store.remove(transfer.id) }.disabled(store.busy)
        Button(L10n.text("Удалить вместе с файлами…"), role: .destructive) { store.requestRemoveWithFiles(transfer.id) }.disabled(store.busy)
    }
    private var categoryEditor: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(L10n.text("Изменить категорию…")).font(.headline)
            TextField(L10n.text("Категория"), text: $store.categoryText).textFieldStyle(.roundedBorder)
            if !store.categories.names.isEmpty {
                Menu(L10n.text("Выбрать существующую")) {
                    ForEach(store.categories.names, id: \.self) { name in Button(name) { store.categoryText = name } }
                }
            }
            Text(L10n.text("Пустое название убирает категорию. Файлы не перемещаются.")).font(.caption).foregroundStyle(.secondary)
            if let error = store.categoryError { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.text("Отмена")) { store.editingCategoryID = nil }.keyboardShortcut(.cancelAction)
                Button(L10n.text("Сохранить")) { store.saveCategory() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 440)
    }
    private var statusBar: some View {
        HStack(spacing: 18) {
            Text(L10n.format("%lld из %lld загрузок", Int64(store.visible.count), Int64(store.downloads.count)))
                .foregroundStyle(.secondary)
            Divider().frame(height: 14)
            Label(rate(store.downloadRate), systemImage: "arrow.down").foregroundStyle(FlowStyle.accent)
            Label(rate(store.uploadRate), systemImage: "arrow.up").foregroundStyle(.green)
            Spacer(minLength: 8)
            if store.engine.startupInterface.enabled || store.engine.startupProxy.enabled {
                Label(store.networkStatus.label, systemImage: "network")
                    .foregroundStyle(store.networkStatus.blocked ? Color.orange : Color.secondary).lineLimit(1)
            }
            Text("libtorrent \(TorrentEngine.version)").foregroundStyle(.secondary)
            Button { store.preferences.alternate.toggle() } label: {
                Label(store.scheduledQuiet ? L10n.text("Тихий режим по расписанию") : store.preferences.alternate ? L10n.text("Тихий режим включён") : L10n.text("Тихий режим"), systemImage: "tortoise")
            }
            .buttonStyle(.borderless)
            .tint(store.effectiveQuiet ? .orange : .secondary)
            .help(store.scheduledQuiet ? L10n.text("Расписание продолжит действовать независимо от ручного переключателя.") : L10n.text("Ограничить скорость до значений тихого режима"))
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.horizontal, 18)
        .frame(height: 38)
        .background(.bar)
    }
}

struct TransferFilterBar: View {
    @Environment(\.locale) private var locale
    @ObservedObject var store: AppStore
    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 7) {
            FilterBarFlowLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                ForEach(TransferFilter.allCases) { item in filterButton(item) }
            }
            FilterBarFlowLayout(horizontalSpacing: 16, verticalSpacing: 6) {
                Picker(L10n.text("Категория"), selection: $store.categoryFilter) {
                    Text(L10n.text("Все категории")).tag(CategoryFilter.all)
                    Text(L10n.text("Без категории")).tag(CategoryFilter.unassigned)
                    ForEach(store.categories.names, id: \.self) { name in Text(name).tag(CategoryFilter.label(name)) }
                }.frame(maxWidth: 330)
                Toggle(L10n.text("Только очередь"), isOn: $store.showQueuedOnly).toggleStyle(.checkbox)
                Toggle(L10n.text("По порядку очереди"), isOn: $store.sortByQueue).toggleStyle(.checkbox)
                Text(L10n.format("В очереди: %lld · ожидают: %lld", Int64(store.downloads.filter(\.managed).count), Int64(store.downloads.filter(\.waitingInQueue).count))).foregroundStyle(.secondary).font(.caption)
            }.controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Фильтры загрузок"))
        .accessibilityIdentifier("transfer.filters")
    }
    private func filterButton(_ item: TransferFilter) -> some View {
        let count = store.downloads.filter { item.matches($0) }.count
        let selected = item == store.filter
        return Button { store.filter = item } label: {
            HStack(spacing: 7) {
                Text(item.title)
                    .font(.system(size: store.preferences.filterFont, weight: selected ? .semibold : .regular))
                Text("\(count)")
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color(nsColor: .labelColor) : Color(nsColor: .secondaryLabelColor))
            }
            .padding(.horizontal, 13)
            .frame(height: 37)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(Color(nsColor: .labelColor))
        .background {
            if selected {
                Capsule().fill(FlowStyle.accent.opacity(0.14))
            }
        }
        .accessibilityLabel(L10n.format("%@, %lld загрузок", item.title, Int64(count)))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}

/// Keep each filter's natural hit target intact. At the normal window size
/// this is a single row; long translated titles or larger fonts wrap instead
/// of truncating the controls or expanding the entire window.
struct FilterBarFlowLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    struct Packing {
        var frames: [CGRect]
        var height: CGFloat
    }
    static func pack(sizes: [CGSize], width: CGFloat, horizontalSpacing: CGFloat, verticalSpacing: CGFloat) -> Packing {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        let width = max(0, width)
        for size in sizes {
            let itemWidth = min(size.width, width)
            if x > 0 && x + itemWidth > width {
                x = 0; y += rowHeight + verticalSpacing; rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: itemWidth, height: size.height))
            x += itemWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return Packing(frames: frames, height: y + rowHeight)
    }

    private func packing(width: CGFloat, subviews: Subviews) -> Packing {
        let sizes = subviews.map { subview -> CGSize in
            let ideal = subview.sizeThatFits(.unspecified)
            return ideal.width > width ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
        }
        return Self.pack(sizes: sizes, width: width, horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let naturalWidth = max(0, subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width } + CGFloat(max(0, subviews.count - 1)) * horizontalSpacing)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? naturalWidth
        return CGSize(width: width, height: packing(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let packed = packing(width: bounds.width, subviews: subviews)
        for (index, frame) in packed.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

struct TransferRow: View {
    @Environment(\.locale) private var locale
    let transfer: Transfer
    var category: String? = nil
    var queueRank: Int? = nil
    private var color: Color { transfer.phase == "error" ? .orange : transfer.paused ? .secondary : transfer.complete ? .green : FlowStyle.accent }
    var body: some View {
        let _ = locale
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: transfer.complete ? "checkmark.circle.fill" : transfer.paused ? "pause.circle.fill" : "arrow.down.circle.fill")
                .font(.system(size: 32, weight: .light)).symbolRenderingMode(.hierarchical).foregroundStyle(color).frame(width: 38).padding(.top, 3)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(transfer.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if let category { Label(category, systemImage: "tag").font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 150) }
                    if transfer.managed {
                        Text(queueRank.map { L10n.format("Очередь №%lld", Int64($0)) } ?? L10n.text("Очередь")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    Text(transfer.progress, format: .percent.precision(.fractionLength(1))).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: transfer.progress).tint(color)
                HStack(spacing: 6) {
                    Text(L10n.format("%@ из %@", bytes(transfer.done), bytes(transfer.wanted)))
                    Text("·")
                    Text(transfer.status).lineLimit(1)
                    Spacer()
                    if transfer.phase == "downloading" && transfer.downloadRate > 0 { Text(L10n.format("Осталось %@", transfer.eta)) }
                }.font(.system(size: 12)).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Label(rate(transfer.downloadRate), systemImage: "arrow.down").foregroundStyle(color)
                    Label(rate(transfer.uploadRate), systemImage: "arrow.up").foregroundStyle(transfer.uploadRate > 0 ? Color.green : .secondary)
                    Spacer()
                    Text(L10n.format("Пиры: %lld · Сиды: %lld", Int64(transfer.peers), Int64(transfer.seeds)))
                }.font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            }
        }.padding(.vertical, 9).padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}
