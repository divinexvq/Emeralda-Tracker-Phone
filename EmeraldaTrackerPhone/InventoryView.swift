import SwiftUI

/// The Collection tab: every lot you hold, filterable by collection, with swipe actions.
struct InventoryView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var historyStore = PriceHistoryStore.shared
    @State private var creatingCollection = false
    @State private var renamingCollection = false
    @State private var deletingCollection = false
    @State private var collectionName = ""
    @State private var selecting = false
    @State private var removingChosen = false
    @State private var bundleIDs: Set<UUID> = []
    @State private var sellingBundle = false

    private var removeTitle: String {
        let units = library.lots.filter { bundleIDs.contains($0.id) }.reduce(0) { $0 + $1.quantity }
        return "Remove \(units) \(units == 1 ? "card" : "cards") without selling?"
    }

    var body: some View {
        let rows = visibleLots
        let units = rows.reduce(0) { $0 + $1.quantity }
        let value = rows.reduce(0) { $0 + PortfolioMath.value($1, quote: session.price(for: $1)) }
        let selectedCollection = library.collections.first { $0.id.uuidString == session.collectionFilter }

        Group {
            if library.lots.isEmpty {
                ScrollView {
                    EmptyState(
                        title: "No cards yet",
                        message: "Search for a card or scan one, then add it here. Each purchase stays as its own lot, so a sale uses what that lot cost.",
                        button: "Search cards",
                        symbol: "rectangle.stack.badge.plus"
                    ) {
                        session.section = .research
                    }
                    .padding(16)
                }
            } else {
                List {
                    Section {
                        collectionChips
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        if let hint = modeHint {
                            Text(hint)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                    }
                    Section {
                        if rows.isEmpty {
                            Text("Nothing here matches.")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.muted)
                                .listRowBackground(Color.clear)
                        }
                        ForEach(rows) { lot in
                            row(lot)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if !session.tradeOpen && !selecting {
                                        Button {
                                            session.removeRequest = RemoveRequest(lotID: lot.id)
                                        } label: {
                                            Label("Remove", systemImage: "trash")
                                        }
                                        .tint(Theme.down)
                                        Button {
                                            SoundFX.shared.play(.press)
                                            session.sellRequest = SellRequest(lotID: lot.id)
                                        } label: {
                                            Label("Sell", systemImage: "dollarsign")
                                        }
                                        .tint(Theme.up)
                                    }
                                }
                                .contextMenu {
                                    Button("Sell…", systemImage: "dollarsign.circle") {
                                        session.sellRequest = SellRequest(lotID: lot.id)
                                    }
                                    Button("Print price label", systemImage: "printer") {
                                        LabelStore.shared.request = PriceLabelRequest(items: [PriceLabelItem(title: "\(lot.name) · \(lot.setName)", fields: LabelStore.fields(lot: lot, market: PortfolioMath.unitMarket(lot, quote: session.price(for: lot))), copies: lot.quantity)])
                                    }
                                    Button("List on eBay", systemImage: "bag") {
                                        ListingStore.shared.add(lot: lot, market: PortfolioMath.unitMarket(lot, quote: session.price(for: lot)))
                                        session.showBanner("Added \(lot.name) to the eBay list.", sound: .coin)
                                    }
                                    Button("Give in a trade", systemImage: "arrow.left.arrow.right") {
                                        if !session.tradeOpen { session.openTrade() }
                                        toggleOutgoing(lot)
                                    }
                                    Button("Remove without selling", systemImage: "trash", role: .destructive) {
                                        session.removeRequest = RemoveRequest(lotID: lot.id)
                                    }
                                }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await session.refreshAll(using: library) }
            }
        }
        .background(ScreenBackground())
        .navigationTitle("Collection")
        .navigationSubtitle("\(units) cards · \(Money.usd(value))")
        .searchable(text: Binding(
            get: { session.inventoryQuery },
            set: { session.inventoryQuery = $0 }
        ), placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filter your cards")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if selecting {
                    HStack {
                        Button("Cancel") {
                            withAnimation(Motion.snappy) {
                                selecting = false
                                bundleIDs.removeAll()
                            }
                        }
                        let visible = Set(visibleLots.map(\.id))
                        Button(visible.isSubset(of: bundleIDs) && !visible.isEmpty ? "Deselect all" : "Select all") {
                            if visible.isSubset(of: bundleIDs) { bundleIDs.subtract(visible) } else { bundleIDs.formUnion(visible) }
                        }
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                sortMenu
                moreMenu(selectedCollection)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 10) {
                    Button(role: .destructive) {
                        removingChosen = true
                    } label: {
                        Text("Remove")
                            .font(.system(size: 15, weight: .semibold))
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.glass)
                    .tint(Theme.down)
                    .disabled(bundleIDs.isEmpty)
                    Button {
                        sellingBundle = true
                    } label: {
                        Text(bundleIDs.count < 2 ? "Pick at least 2 to bundle" : "Sell \(bundleIDs.count) as a bundle")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.gold)
                    .disabled(bundleIDs.count < 2)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.smooth, value: selecting)
        .task(id: Set(library.lots.map(\.cardID)).sorted().joined(separator: ",")) {
            let ids = library.lots.filter(PortfolioHistory.traceable).map(\.cardID)
            await historyStore.loadMany(ids, .month, concurrency: 3)
        }
        .task(id: library.lots.map { "\($0.id.uuidString):\($0.condition ?? "NM")" }.joined(separator: "|")) {
            let pending = Set(library.lots.compactMap { lot -> String? in
                guard (lot.marketPrice ?? 0) <= 0 else { return nil }
                return lot.cardID
            })
            for id in pending {
                await session.ensureCard(id: id, using: library)
                try? await Task.sleep(for: .milliseconds(80))
            }
            if !pending.isEmpty {
                library.captureSnapshot()
            }
        }
        .alert("New collection", isPresented: $creatingCollection) {
            TextField("Name", text: $collectionName)
            Button("Create") {
                if let id = library.createCollection(name: collectionName) {
                    session.collectionFilter = id.uuidString
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename collection", isPresented: $renamingCollection) {
            TextField("Name", text: $collectionName)
            Button("Rename") {
                if let selectedCollection {
                    library.renameCollection(id: selectedCollection.id, name: collectionName)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Lots in this collection keep their place.")
        }
        .confirmationDialog(
            "Delete \(selectedCollection?.name ?? "this collection")?",
            isPresented: $deletingCollection,
            titleVisibility: .visible
        ) {
            Button("Delete collection", role: .destructive) {
                if let selectedCollection {
                    library.deleteCollection(id: selectedCollection.id)
                    session.collectionFilter = "all"
                    if let selected = session.selectedLotID, !library.lots.contains(where: { $0.id == selected }) {
                        session.selectedLotID = nil
                    }
                    bundleIDs.formIntersection(Set(library.lots.map(\.id)))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cards in this collection are removed from inventory. This is not a sale. Sales history stays as it is.")
        }
        .alert(removeTitle, isPresented: $removingChosen) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                if let message = library.removeLots(ids: bundleIDs) {
                    SoundFX.shared.play(.whoosh)
                    session.showBanner(message)
                }
                bundleIDs.removeAll()
                selecting = false
            }
        } message: {
            Text("They’ll be taken out of your collection. No sales are recorded, so they won’t count towards revenue or profit. Use this for cards that were lost, given away or added by mistake.")
        }
        .sheet(isPresented: $sellingBundle) {
            SellBundleSheet(lotIDs: Array(bundleIDs), lots: library.lots) {
                bundleIDs.removeAll()
                selecting = false
            }
        }
    }

    // MARK: Pieces

    private var modeHint: String? {
        if session.tradeOpen { return "Tap the cards you’re giving. Find the cards you’re taking in Search." }
        if selecting { return "Tap cards to remove them, or to sell them together as a bundle (each one’s price is its share of the bundle’s market value)." }
        return nil
    }

    private var collectionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    chip("All", id: "all", count: library.lots.reduce(0) { $0 + $1.quantity })
                    ForEach(library.collections) { collection in
                        chip(collection.name, id: collection.id.uuidString, count: library.lots.filter { $0.collectionID == collection.id }.reduce(0) { $0 + $1.quantity })
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func chip(_ title: String, id: String, count: Int) -> some View {
        let on = session.collectionFilter == id
        return Button {
            SoundFX.shared.play(.select)
            withAnimation(Motion.snappy) { session.collectionFilter = id }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .opacity(0.7)
            }
            .foregroundStyle(on ? Theme.ink : Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(Theme.gold).interactive() : .regular.interactive(), in: Capsule())
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: Binding(
                get: { session.inventorySort },
                set: { session.inventorySort = $0; SoundFX.shared.play(.select) }
            )) {
                ForEach(InventorySort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
    }

    private func moreMenu(_ selectedCollection: CardCollection?) -> some View {
        Menu {
            Section {
                Button("Select cards…", systemImage: "checklist") {
                    withAnimation(Motion.snappy) { selecting = true }
                }
                .disabled(session.tradeOpen)
                Button(session.tradeOpen ? "Trade is open" : "Take a trade", systemImage: "arrow.left.arrow.right") {
                    session.openTrade()
                }
                .disabled(session.tradeOpen)
            }
            Section {
                Button("Label maker", systemImage: "tag") { LabelStore.shared.showDesigner = true }
                Button("eBay list (\(ListingStore.shared.drafts.count))", systemImage: "bag") { ListingStore.shared.showList = true }
                Button("Price labels for these cards…", systemImage: "printer") {
                    LabelStore.shared.request = PriceLabelRequest(items: visibleLots.map { lot in
                        PriceLabelItem(title: "\(lot.name) · \(lot.setName)", fields: LabelStore.fields(lot: lot, market: PortfolioMath.unitMarket(lot, quote: session.price(for: lot))))
                    })
                }
                .disabled(visibleLots.isEmpty)
            }
            Section("Collections") {
                Button("New collection…", systemImage: "folder.badge.plus") {
                    collectionName = ""
                    creatingCollection = true
                }
                if let selectedCollection {
                    Button("Rename \(selectedCollection.name)…", systemImage: "pencil") {
                        collectionName = selectedCollection.name
                        renamingCollection = true
                    }
                    if library.collections.count > 1 {
                        Button("Delete \(selectedCollection.name)", systemImage: "trash", role: .destructive) {
                            deletingCollection = true
                        }
                    }
                }
            }
            Section {
                Button("Prices & settings", systemImage: "gearshape") {
                    session.settingsOpen = true
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
    }

    @ViewBuilder
    private func row(_ lot: Lot) -> some View {
        Button {
            if session.tradeOpen {
                SoundFX.shared.play(.select)
                toggleOutgoing(lot)
            } else if selecting {
                SoundFX.shared.play(.select)
                if bundleIDs.contains(lot.id) { bundleIDs.remove(lot.id) } else { bundleIDs.insert(lot.id) }
            } else {
                SoundFX.shared.play(.select)
                session.selectedLotID = lot.id
            }
        } label: {
            lotRow(lot)
        }
        .buttonStyle(.plain)
    }

    private func lotRow(_ lot: Lot) -> some View {
        let quote = session.price(for: lot)
        let value = PortfolioMath.value(lot, quote: quote)
        let gain = PortfolioMath.gainAmount(lot, quote: quote)
        let ratio = PortfolioMath.gainRatio(lot, quote: quote)
        let marked = session.tradeOpen
            ? session.tradeOffers.contains { $0.id == lot.id }
            : (selecting && bundleIDs.contains(lot.id))
        return HStack(spacing: 12) {
            if session.tradeOpen || selecting {
                Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(marked ? Theme.gold : Theme.faint)
                    .symbolEffect(.bounce, value: marked)
                    .transition(.scale.combined(with: .opacity))
            }
            ZStack(alignment: .topTrailing) {
                CardThumb(urlString: lot.imageSmall, width: 42, grade: lot.grade)
                if lot.quantity > 1 {
                    CountBadge(count: lot.quantity)
                        .scaleEffect(0.85)
                        .offset(x: 8, y: -6)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(lot.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(subtitle(for: lot))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Money.usd(value))
                    .figure(15, weight: .semibold)
                    .foregroundStyle(Theme.text)
                if let gain {
                    Text(ratio.map(Money.signedPercent) ?? Money.signedUSD(gain))
                        .figure(11, weight: .semibold)
                        .foregroundStyle(Theme.tone(gain))
                }
            }
            Sparkline(values: PortfolioHistory.sparkline(for: lot, history: historyStore.cached(lot.cardID, .month), japanese: nil))
                .frame(width: 40, height: 22)
                .opacity(PortfolioHistory.traceable(lot) ? 1 : 0.25)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(marked ? Theme.goldDim : Theme.surface.opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(marked ? Theme.gold.opacity(0.6) : Theme.line, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .animation(Motion.snappy, value: marked)
    }

    // MARK: Data

    private var visibleLots: [Lot] {
        let query = session.inventoryQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var rows = library.lots
        if let id = UUID(uuidString: session.collectionFilter) {
            rows = rows.filter { $0.collectionID == id }
        }
        if !query.isEmpty {
            rows = rows.filter { lot in
                lot.name.lowercased().contains(query)
                    || lot.setName.lowercased().contains(query)
                    || lot.number.lowercased().contains(query)
                    || VariantName.display(lot.variant).lowercased().contains(query)
                    || library.collectionName(for: lot.collectionID).lowercased().contains(query)
            }
        }
        return PortfolioMath.sorted(rows, by: session.inventorySort, quote: session.price(for:))
    }

    private func toggleOutgoing(_ lot: Lot) {
        if session.tradeOffers.contains(where: { $0.id == lot.id }) {
            session.tradeOffers.removeAll { $0.id == lot.id }
        } else {
            session.addTradeOffer(lot.id, available: lot.quantity)
        }
    }

    private func subtitle(for lot: Lot) -> String {
        var parts = [lot.setName, lot.numberLabel]
        if let grade = lot.grade, !grade.isEmpty {
            parts.append(grade)
        } else {
            let condition = CardCondition.resolve(lot.condition)
            if condition != .nearMint { parts.append(condition.shortName) }
        }
        return parts.joined(separator: " · ")
    }
}
