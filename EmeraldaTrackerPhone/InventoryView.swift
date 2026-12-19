import SwiftUI

struct InventoryView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var historyStore = PriceHistoryStore.shared
    @State private var creatingCollection = false
    @State private var renamingCollection = false
    @State private var deletingCollection = false
    @State private var collectionName = ""
    @State private var selectingBundle = false
    @State private var bundleIDs: Set<UUID> = []
    @State private var sellingBundle = false

    var body: some View {
        @Bindable var session = session
        let rows = visibleLots
        let units = rows.reduce(0) { $0 + $1.quantity }
        let visibleIDs = Set(rows.map(\.id))
        let allVisibleSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: bundleIDs)
        let selectedCollection = library.collections.first { $0.id.uuidString == session.collectionFilter }

        VStack(alignment: .leading, spacing: 0) {
            inventoryChrome(units: units, rowCount: rows.count, allVisibleSelected: allVisibleSelected, visibleIDs: visibleIDs, selectedCollection: selectedCollection)
            if library.lots.isEmpty {
                EmptyState(
                    title: "No cards yet",
                    message: "Research a card and add it to a collection. Each purchase stays as its own lot, so a sale uses the cost of that lot.",
                    button: "Research cards"
                ) {
                    session.section = .research
                }
                .padding(16)
                Spacer()
            } else if rows.isEmpty {
                Text("Nothing in inventory matches this filter.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(16)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { lot in
                            inventoryRow(lot)
                                .padding(.horizontal, 20)
                        }
                    }
                    .padding(.bottom, 88)
                }
                .scrollIndicators(.hidden)
                .modifier(RetractIslandOnScroll())
            }
        }
        .background(ScreenBackground())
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
        .sheet(isPresented: $sellingBundle) {
            SellBundleSheet(lotIDs: Array(bundleIDs), lots: library.lots) {
                bundleIDs.removeAll()
                selectingBundle = false
            }
        }
    }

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

    @ViewBuilder
    private func inventoryChrome(
        units: Int,
        rowCount: Int,
        allVisibleSelected: Bool,
        visibleIDs: Set<UUID>,
        selectedCollection: CardCollection?
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Inventory")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("\(units) on hand · \(rowCount) \(rowCount == 1 ? "lot" : "lots")")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if session.tradeOpen {
                            Button("View trade") { session.showTradeSheet() }
                                .buttonStyle(GoldButtonStyle())
                            Button("Choose cards to take") { session.section = .research }
                                .buttonStyle(QuietButtonStyle())
                        } else if selectingBundle {
                            Text("\(bundleIDs.count) selected")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                            Button(allVisibleSelected ? "Deselect" : "Select all") {
                                if allVisibleSelected {
                                    bundleIDs.subtract(visibleIDs)
                                } else {
                                    bundleIDs.formUnion(visibleIDs)
                                }
                            }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(rowCount == 0)
                            Button("Cancel") {
                                selectingBundle = false
                                bundleIDs.removeAll()
                            }
                            .buttonStyle(QuietButtonStyle())
                            Button("Sell as bundle") { sellingBundle = true }
                                .buttonStyle(GoldButtonStyle(enabled: bundleIDs.count >= 2))
                                .disabled(bundleIDs.count < 2)
                        } else {
                            Button("Select") { selectingBundle = true }
                                .buttonStyle(QuietButtonStyle())
                            Button("Take trade") {
                                selectingBundle = false
                                bundleIDs.removeAll()
                                session.openTrade()
                            }
                            .buttonStyle(QuietButtonStyle())
                            Button("Add cards") { session.section = .research }
                                .buttonStyle(GoldButtonStyle())
                        }
                    }
                }
                .font(.system(size: 12))
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.faint)
                    TextField("Filter inventory", text: Binding(
                        get: { session.inventoryQuery },
                        set: { session.inventoryQuery = $0 }
                    ))
                        .textFieldStyle(.plain)
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 8) {
                    Picker("Collection", selection: Binding(
                        get: { session.collectionFilter },
                        set: { session.collectionFilter = $0 }
                    )) {
                        Text("All collections").tag("all")
                        ForEach(library.collections) { collection in
                            Text(collection.name).tag(collection.id.uuidString)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Picker("Sort", selection: Binding(
                        get: { session.inventorySort },
                        set: { session.inventorySort = $0 }
                    )) {
                        ForEach(InventorySort.allCases) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 8) {
                    Stepper(value: Binding(
                        get: { ListSettings.shared.markupPercent },
                        set: { ListSettings.shared.setMarkup($0) }
                    ), in: 0...100, step: 5) {
                        Text("List +\(Int(ListSettings.shared.markupPercent.rounded()))%")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("New collection…") {
                            collectionName = ""
                            creatingCollection = true
                        }
                        if let selectedCollection {
                            Button("Rename \(selectedCollection.name)…") {
                                collectionName = selectedCollection.name
                                renamingCollection = true
                            }
                            if library.collections.count > 1 {
                                Button("Delete \(selectedCollection.name)", role: .destructive) {
                                    deletingCollection = true
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .frame(width: 28, height: 28)
                    }
                }
            }
            if session.tradeOpen {
                Text("Click a card to give it in this trade. Click it again to take it off. Switch to Research and choose Take this for the cards you are receiving.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if selectingBundle {
                Text("Select the cards in the bundle. Each card’s sale price is its share of the TCGPlayer market value, multiplied by what you sold the bundle for.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private func inventoryRow(_ lot: Lot) -> some View {
        if session.tradeOpen {
            Button {
                toggleOutgoing(lot)
            } label: {
                lotRow(lot)
            }
            .buttonStyle(.plain)
        } else if selectingBundle {
            Button {
                if bundleIDs.contains(lot.id) {
                    bundleIDs.remove(lot.id)
                } else {
                    bundleIDs.insert(lot.id)
                }
            } label: {
                lotRow(lot)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                session.selectedLotID = lot.id
            } label: {
                lotRow(lot)
            }
            .buttonStyle(.plain)
        }
    }

    private func toggleOutgoing(_ lot: Lot) {
        if session.tradeOffers.contains(where: { $0.id == lot.id }) {
            session.tradeOffers.removeAll { $0.id == lot.id }
        } else {
            session.addTradeOffer(lot.id, available: lot.quantity)
        }
    }

    private func lotRow(_ lot: Lot) -> some View {
        let selected = session.selectedLotID == lot.id
        let quote = session.price(for: lot)
        let market = PortfolioMath.unitMarket(lot, quote: quote)
        let chosen = bundleIDs.contains(lot.id)
        let giving = session.tradeOffers.contains { $0.id == lot.id }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if session.tradeOpen {
                    Image(systemName: giving ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(giving ? Theme.gold : Theme.faint)
                } else if selectingBundle {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(chosen ? Theme.gold : Theme.faint)
                }
                CardThumb(urlString: lot.imageSmall, width: 40, grade: lot.grade)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lot.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(subtitle(for: lot))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    Sparkline(values: PortfolioHistory.sparkline(for: lot, history: historyStore.cached(lot.cardID, .month), japanese: nil))
                        .frame(width: 54, height: 20)
                        .opacity(PortfolioHistory.traceable(lot) ? 1 : 0.3)
                    if lot.quantity > 1 {
                        CountBadge(count: lot.quantity)
                    }
                }
            }
            HStack {
                metric("Paid", Money.usd(lot.averageCost))
                metric("Market", market.map(Money.usd) ?? "—")
                metric("List", listLabel(lot, market: market))
                metric("Value", Money.usd(PortfolioMath.value(lot, quote: quote)))
            }
            HStack {
                GainText(amount: PortfolioMath.gainAmount(lot, quote: quote), ratio: PortfolioMath.gainRatio(lot, quote: quote))
                    .figure(12)
                Spacer()
                if session.tradeOpen {
                    Text(giving ? "Giving" : "Give this")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.gold)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Button {
                        SoundFX.shared.play(.press)
                        session.sellRequest = SellRequest(lotID: lot.id)
                    } label: {
                        Text("Sell")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Theme.accentGradient, in: Capsule())
                    }
                    .buttonStyle(TapButtonStyle(sound: nil))
                    Button("Remove") { session.removeRequest = RemoveRequest(lotID: lot.id) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((session.tradeOpen ? giving : (chosen || selected)) ? Theme.goldDim : Theme.surface.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((session.tradeOpen ? giving : selected) ? Theme.gold.opacity(0.6) : Theme.line, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.faint)
            Text(value)
                .figure(12, weight: .semibold)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func listLabel(_ lot: Lot, market: Double?) -> String {
        guard let display = ListPrice.displayAmount(
            listPriceUSD: lot.listPrice,
            marketUSD: market,
            markupPercent: ListSettings.shared.markupPercent
        ) else { return "—" }
        return ListPrice.format(display)
    }

    private func subtitle(for lot: Lot) -> String {
        var parts = [lot.setName, lot.numberLabel, VariantName.display(lot.variant)]
        if library.collections.count > 1 {
            parts.insert(library.collectionName(for: lot.collectionID), at: 0)
        }
        if let grade = lot.grade, !grade.isEmpty {
            parts.append(grade)
        } else if lot.priceOverride != nil {
            parts.append("Manual price")
        }
        let condition = CardCondition.resolve(lot.condition)
        if SlabGrade.resolve(lot.grade) == .raw, condition != .nearMint {
            parts.append(condition.shortName)
        }
        return parts.joined(separator: " · ")
    }
}
