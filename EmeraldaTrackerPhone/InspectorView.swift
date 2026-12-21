import UIKit
import SwiftUI

struct InspectorView: View {
    var floating = false
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    var body: some View {
        Group {
            if session.section == .inventory, let id = session.selectedLotID, library.lots.contains(where: { $0.id == id }) {
                LotInspector(lotID: id)
                    .id(id)
            } else if session.section == .research, let card = session.selectedCard {
                CardInspector(card: card)
                    .id(card.id)
            } else if session.section == .sold, let id = session.selectedSaleID, let sale = library.sales.first(where: { $0.id == id }) {
                SaleInspector(sale: sale)
                    .id(sale.id)
            } else {
                Text("Select a card")
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(floating ? Color.clear : Theme.sidebar)
    }
}

private struct LotInspector: View {
    var lotID: UUID
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var notes = ""
    @State private var notesTask: Task<Void, Never>?
    @State private var addQuantity = 1
    @State private var addCost = 0.0
    @State private var showAddCopies = false
    @State private var priceMessage: String?

    var body: some View {
        if let lot = library.lots.first(where: { $0.id == lotID }) {
            lotBody(lot)
        }
    }

    @ViewBuilder
    private func lotBody(_ lot: Lot) -> some View {
        let quote = session.price(for: lot)
        let market = PortfolioMath.unitMarket(lot, quote: quote)
        let remote = session.detailCache[lot.cardID]
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(Motion.smooth) { session.selectedLotID = nil }
                    } label: {
                        CloseGlyph()
                    }
                    .buttonStyle(TapButtonStyle())
                    .keyboardShortcut(.cancelAction)
                }
                InspectorArt(
                    urlString: lot.imageLarge.isEmpty ? lot.imageSmall : lot.imageLarge,
                    grade: lot.grade
                )
                VStack(alignment: .leading, spacing: 6) {
                    Text(lot.name)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.text)
                    Text("\(lot.setName) · \(lot.numberLabel) · \(lot.rarity.isEmpty ? VariantName.display(lot.variant) : lot.rarity)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                    HStack(spacing: 8) {
                        RollingMoney(value: PortfolioMath.value(lot, quote: quote), size: 20, weight: .bold)
                        if let gain = PortfolioMath.gainAmount(lot, quote: quote) {
                            ChangeBadge(amount: gain, ratio: PortfolioMath.gainRatio(lot, quote: quote), compact: true)
                        }
                        Spacer()
                        if lot.quantity > 1 { CountBadge(count: lot.quantity) }
                    }
                    .padding(.top, 2)
                }

                if Int(lot.cardID) != nil {
                    PriceHistoryPanel(
                        cardID: lot.cardID,
                        variantKey: lot.variant,
                        condition: CardCondition.resolve(lot.condition),
                        japanese: nil,
                        currentPrice: SlabGrade.resolve(lot.grade) == .raw && lot.priceOverride == nil ? market : nil
                    )
                }

                Picker("Collection", selection: Binding(
                    get: { lot.collectionID },
                    set: { library.move(id: lot.id, to: $0) }
                )) {
                    ForEach(library.collections) { collection in
                        Text(collection.name).tag(collection.id)
                    }
                }
                .pickerStyle(.menu)

                Picker("Grade", selection: Binding(
                    get: { SlabGrade.resolve(lot.grade) },
                    set: { library.setGrade(id: lot.id, grade: $0) }
                )) {
                    ForEach(SlabGrade.allCases) { grade in
                        Text(grade.rawValue).tag(grade)
                    }
                }
                if SlabGrade.resolve(lot.grade) == .raw {
                    ConditionChooser(value: CardCondition.resolve(lot.condition)) { newCondition in
                        library.setCondition(id: lot.id, condition: newCondition)
                        Task {
                            await session.ensureConditions(
                                cardID: lot.cardID,
                                language: session.listingLanguage(cardID: lot.cardID)
                            )
                        }
                    }
                }

                statLine("On hand", "\(lot.quantity)")
                HStack {
                    Text("Paid each")
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    CurrencyAmountField(
                        title: "Paid each",
                        usd: Binding(
                            get: { lot.averageCost },
                            set: { library.setCost(id: lot.id, cost: $0) }
                        ),
                        alignment: .trailing
                    )
                    .frame(width: 110)
                }
                .font(.system(size: 13))
                if SlabGrade.resolve(lot.grade) == .raw {
                    statLine(marketLabel(lot), market.map(Money.usd) ?? "Not loaded")
                    if CardCondition.resolve(lot.condition) != .nearMint {
                        Text(conditionNote(lot))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack {
                        Text(marketLabel(lot))
                            .foregroundStyle(Theme.muted)
                        Spacer()
                        CurrencyAmountField(
                            title: "Current market",
                            usd: Binding(
                                get: { lot.priceOverride ?? lot.marketPrice ?? 0 },
                                set: { library.setManualMarket(id: lot.id, price: $0) }
                            ),
                            alignment: .trailing
                        )
                        .frame(width: 110)
                    }
                    .font(.system(size: 13))
                    Text("Type the current market for this slab. TCGPlayer does not price PSA grades, so this stays until you change it.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                listingRow(lot, market: market)
                statLine("Lot value", Money.usd(PortfolioMath.value(lot, quote: quote)))
                HStack {
                    Text("Gain")
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    GainText(amount: PortfolioMath.gainAmount(lot, quote: quote), ratio: PortfolioMath.gainRatio(lot, quote: quote))
                }
                .font(.system(size: 13))
                if remote == nil, SlabGrade.resolve(lot.grade) == .raw {
                    Text("Market price loads from TCGPlayer when this card is fetched. It is not kept in the library.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }

                Button("Mark sold") {
                    session.sellRequest = SellRequest(lotID: lot.id)
                }
                .buttonStyle(GoldButtonStyle())

                HStack(spacing: 8) {
                    Button {
                        LabelStore.shared.request = PriceLabelRequest(items: [PriceLabelItem(title: "\(lot.name) · \(lot.setName)", fields: LabelStore.fields(lot: lot, market: PortfolioMath.unitMarket(lot, quote: session.price(for: lot))), copies: lot.quantity)])
                    } label: { Label("Price label", systemImage: "printer") }
                        .buttonStyle(QuietButtonStyle())
                    Button {
                        ListingStore.shared.add(lot: lot, market: PortfolioMath.unitMarket(lot, quote: session.price(for: lot)))
                        session.showBanner("Added \(lot.name) to the eBay list.", sound: .coin)
                    } label: { Label("List on eBay", systemImage: "bag") }
                        .buttonStyle(QuietButtonStyle())
                }

                Button("Remove without selling") {
                    session.removeRequest = RemoveRequest(lotID: lot.id)
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.down)

                if SlabGrade.resolve(lot.grade) == .raw {
                    Button(session.isRefreshing ? "Refreshing…" : "Refresh this price") {
                        Task { await session.refreshCard(id: lot.cardID, using: library) }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(session.isRefreshing)

                    Toggle("Use my price instead of market", isOn: Binding(
                        get: { lot.priceOverride != nil },
                        set: { enabled in
                            if enabled {
                                library.setOverride(id: lot.id, price: quote?.best ?? lot.averageCost)
                            } else {
                                library.setOverride(id: lot.id, price: nil)
                            }
                        }
                    ))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .tint(Theme.gold)
                }

                if SlabGrade.resolve(lot.grade) == .raw, lot.priceOverride != nil {
                    CurrencyAmountField(
                        title: "Your price",
                        usd: Binding(
                            get: { lot.priceOverride ?? 0 },
                            set: { library.setOverride(id: lot.id, price: $0) }
                        )
                    )
                }

                DisclosureGroup("Add copies to this lot", isExpanded: $showAddCopies) {
                    Stepper(value: $addQuantity, in: 1...500) {
                        Text("Quantity \(addQuantity)")
                            .foregroundStyle(Theme.text)
                    }
                    CurrencyAmountField(title: "Price paid each", usd: $addCost)
                    Button("Add copies") {
                        if let message = library.addCopies(id: lot.id, quantity: addQuantity, unitCost: addCost) {
                            session.showBanner(message, sound: .coin)
                            showAddCopies = false
                        }
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)

                if let remote {
                    if remote.priceMap.isEmpty {
                        Text("No TCGPlayer price is published for this card.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Eyebrow(text: "TCGPlayer")
                            if let updated = remote.tcgplayer?.updatedAt {
                                Text("TCGPlayer updated \(updated)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.faint)
                            }
                            PriceTable(prices: remote.priceMap, highlight: lot.variant)
                            if let trend = remote.cardmarket?.prices?.trendPrice {
                                Text("Cardmarket trend \(Money.eur(trend))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                } else if SlabGrade.resolve(lot.grade) != .raw {
                    EmptyView()
                } else if let priceMessage {
                    Text(priceMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                } else {
                    Text("Fetching the current TCGPlayer price…")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow(text: "Notes")
                    TextField("Condition, grade, where you bought it", text: $notes, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(3...6)
                        .padding(8)
                        .background(Theme.surface2)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .onChange(of: notes) { _, newValue in
                            notesTask?.cancel()
                            notesTask = Task {
                                try? await Task.sleep(for: .milliseconds(400))
                                guard !Task.isCancelled else { return }
                                library.updateNotes(id: lot.id, notes: newValue)
                            }
                        }
                }

                if let raw = remote?.tcgplayer?.url ?? lot.tcgplayerURL, let url = URL(string: raw) {
                    Button("Open TCGPlayer") { UIApplication.shared.open(url) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.gold)
                }

                CardPreviewSection(
                    query: PreviewQuery(
                        productID: lot.cardID,
                        name: lot.name,
                        setName: lot.setName,
                        number: lot.number,
                        language: session.detailCache[lot.cardID]?.set.series == "Japan" ? "Japanese" : "English"
                    ),
                    selectedCondition: CardCondition.resolve(lot.condition)
                )

                Text("Held since \(lot.acquiredAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
            }
            .padding(18)
        }
        .onAppear {
            notes = lot.notes
            addCost = lot.averageCost
        }
        .task(id: "\(lot.cardID)|\(lot.condition ?? "NM")|\(lot.grade ?? "Raw")|\(lot.marketPrice == nil)") {
            priceMessage = nil
            guard SlabGrade.resolve(lot.grade) == .raw else { return }
            guard (lot.marketPrice ?? 0) <= 0 else { return }
            await session.ensureCard(id: lot.cardID, using: library)
            let stored = library.lots.first { $0.id == lot.id }?.marketPrice ?? 0
            if stored <= 0 && session.detailCache[lot.cardID] == nil {
                priceMessage = "The price could not be loaded. Use Refresh this price to try again."
            }
        }
    }

    private func marketLabel(_ lot: Lot) -> String {
        let grade = SlabGrade.resolve(lot.grade)
        if grade != .raw { return "Market · \(grade.rawValue)" }
        let condition = CardCondition.resolve(lot.condition)
        return condition == .nearMint ? "Market" : "Market · \(condition.shortName)"
    }

    private func conditionNote(_ lot: Lot) -> String {
        let condition = CardCondition.resolve(lot.condition)
        if session.conditionListing(cardID: lot.cardID, condition: condition) != nil || (lot.marketPrice ?? 0) > 0 {
            return "\(condition.shortName) market is the lowest TCGPlayer listing for that condition. Shipping is separate."
        }
        return "Loading the \(condition.shortName) price from TCGPlayer."
    }

    private func listingRow(_ lot: Lot, market: Double?) -> some View {
        let markup = ListSettings.shared.markupPercent
        let suggested = ListPrice.displayAmount(listPriceUSD: nil, marketUSD: market, markupPercent: markup)
        let asking = ListPrice.storedUSD(listPriceUSD: lot.listPrice, marketUSD: market, markupPercent: markup) ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Listing price")
                    .foregroundStyle(Theme.muted)
                Spacer()
                CurrencyAmountField(
                    title: "Listing price",
                    usd: Binding(
                        get: { asking },
                        set: { newValue in
                            let shown = ListPrice.roundList(CurrencyStore.shared.fromUSD(newValue))
                            if let suggested, abs(shown - suggested) < 0.5 {
                                library.setListPrice(id: lot.id, price: nil)
                            } else if shown > 0 {
                                library.setListPrice(id: lot.id, price: CurrencyStore.shared.toUSD(shown))
                            }
                        }
                    ),
                    plain: true,
                    alignment: .trailing
                )
                .frame(width: 110)
            }
            .font(.system(size: 13))
            if lot.listPrice != nil {
                Button("Use market + \(Self.markupLabel(markup))") {
                    library.setListPrice(id: lot.id, price: nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.gold)
            } else if suggested != nil {
                Text("Asking market + \(Self.markupLabel(markup)). At $5 and under that steps up to $1, $1.50, $2.50, $3.50, $4.50, or $5. Up to $50 it rounds to the nearest dollar, and past $50 to the nearest $5. Type a price to set this card on its own. Portfolio value stays on the market price.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No TCGPlayer market yet. Type the price you want to ask.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func markupLabel(_ markup: Double) -> String {
        if abs(markup.rounded() - markup) < 0.05 {
            return "\(Int(markup.rounded()))%"
        }
        return "\(markup.formatted(.number.precision(.fractionLength(1))))%"
    }

    private func statLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value)
                .figure(13, weight: .semibold)
                .foregroundStyle(Theme.text)
        }
        .font(.system(size: 13))
    }
}

private struct CardInspector: View {
    var card: RemoteCard
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL

    var body: some View {
        let owned = library.lots.filter { $0.cardID == card.id }
        let copies = owned.reduce(0) { $0 + $1.quantity }
        let variant = VariantName.preferred(in: card.priceMap, rarity: card.rarity)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(Motion.smooth) { session.selectedCardID = nil }
                    } label: {
                        CloseGlyph()
                    }
                    .buttonStyle(TapButtonStyle())
                    .keyboardShortcut(.cancelAction)
                }
                InspectorArt(urlString: card.images?.large ?? card.images?.small, grade: nil)
                Text(card.name)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
                Text(card.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                if Int(card.id) != nil {
                    PriceHistoryPanel(
                        cardID: card.id,
                        variantKey: variant,
                        condition: .nearMint,
                        japanese: card.set.series == "Japan",
                        currentPrice: variant.flatMap { card.priceMap[$0]?.market ?? card.priceMap[$0]?.best }
                    )
                }
                if copies > 0 {
                    Text("\(copies) already in inventory across \(owned.count) \(owned.count == 1 ? "lot" : "lots"). Adding makes a new lot.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.gold)
                }
                HStack(spacing: 8) {
                    Button {
                        session.beginAdd(card)
                    } label: {
                        Label("Add to collection", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GoldButtonStyle())
                    Button {
                        SoundFX.shared.play(.coin)
                        session.addToBundle(card)
                    } label: {
                        Label("Bundle", systemImage: "square.stack.3d.up")
                    }
                    .buttonStyle(QuietButtonStyle())
                }

                if card.priceMap.isEmpty {
                    Text("No TCGPlayer price is published for this card yet. You can still add it and type what you paid.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: "TCGPlayer")
                        if let updated = card.tcgplayer?.updatedAt {
                            Text("Updated \(updated)")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.faint)
                        }
                        PriceTable(prices: card.priceMap, highlight: variant)
                    }
                }

                if let prices = card.cardmarket?.prices, let trend = prices.trendPrice {
                    VStack(alignment: .leading, spacing: 6) {
                        Eyebrow(text: "Cardmarket")
                        HStack {
                            Text("Trend").foregroundStyle(Theme.muted)
                            Spacer()
                            Text(Money.eur(trend)).foregroundStyle(Theme.text)
                        }
                        if let week = prices.avg7 {
                            HStack {
                                Text("7-day average").foregroundStyle(Theme.muted)
                                Spacer()
                                Text(Money.eur(week)).foregroundStyle(Theme.text)
                            }
                        }
                    }
                    .font(.system(size: 13))
                }

                if let raw = card.tcgplayer?.url, let url = URL(string: raw) {
                    Button("Open TCGPlayer") { openURL(url) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.gold)
                }

                CardPreviewSection(query: PreviewQuery(
                    productID: card.id,
                    name: card.name,
                    setName: card.set.name,
                    number: card.number ?? "",
                    language: card.set.series == "Japan" ? "Japanese" : "English"
                ))
            }
            .padding(18)
        }
    }
}

private struct SaleInspector: View {
    var sale: SaleRecord
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var confirmUndo = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button { withAnimation(Motion.smooth) { session.selectedSaleID = nil } } label: {
                        CloseGlyph()
                    }
                    .buttonStyle(TapButtonStyle())
                    .keyboardShortcut(.cancelAction)
                }
                InspectorArt(urlString: sale.imageSmall, grade: sale.grade)
                Text(sale.name)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(saleSubtitle(sale))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                Text(sale.soldAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                line("Quantity", "\(sale.quantity)")
                line("Sold each", Money.usd(sale.unitPrice))
                line("Cost each", Money.usd(sale.unitCost))
                line("Proceeds", Money.usd(sale.revenue))
                HStack {
                    Text("Profit").foregroundStyle(Theme.muted)
                    Spacer()
                    Text(Money.signedUSD(sale.profit))
                        .figure(16, weight: .semibold)
                        .foregroundStyle(sale.profit >= 0 ? Theme.up : Theme.down)
                }
                .font(.system(size: 13))
                if !sale.collectionName.isEmpty {
                    line("Collection", sale.collectionName)
                }
                if !sale.notes.isEmpty {
                    Text(sale.notes)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                }
                Button("Look up current market") {
                    session.queryChanged(sale.name)
                    session.section = .research
                }
                .buttonStyle(QuietButtonStyle())
                Button("Undo sale") { confirmUndo = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.down)
                    .font(.system(size: 13, weight: .medium))
            }
            .padding(18)
        }
        .confirmationDialog("Undo this sale?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Return to inventory", role: .destructive) {
                if let message = library.undoSale(id: sale.id) {
                    session.selectedSaleID = nil
                    session.showBanner(message, sound: .whoosh)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The copies go back on the shelf at the original cost, and this sale is removed from history.")
        }
    }

    private func saleSubtitle(_ sale: SaleRecord) -> String {
        var parts = [sale.setName, sale.numberLabel, VariantName.display(sale.variant)]
        if let grade = sale.grade, !grade.isEmpty { parts.append(grade) }
        return parts.joined(separator: " · ")
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).foregroundStyle(Theme.text).figure(13, weight: .semibold)
        }
        .font(.system(size: 13))
    }
}

private struct CardPreviewSection: View {
    var query: PreviewQuery
    var selectedCondition: CardCondition = .nearMint
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var report = PreviewReport.empty
    @State private var loading = true
    @State private var ebaySales: [AuctionSale] = []
    @State private var ebayLoading = true
    @State private var ebayNeedsSignIn = false
    @State private var showEbaySignIn = false
    @State private var slab: SlabFilter = .raw
    @State private var soldLimit = 10
    @State private var loadingMore = false
    @State private var ebayExhausted = false
    @State private var soldGeneration = 0

    var body: some View {
        let _ = CurrencyStore.shared.displayCode
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: "Condition listings")
                if loading && report.conditions.isEmpty {
                    Text("Loading NM, LP, MP, HP, and Damaged…")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(report.conditions) { quote in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(quote.shortName)
                                .frame(width: 36, alignment: .leading)
                                .foregroundStyle(quote.id == selectedCondition.rawValue ? Theme.gold : Theme.muted)
                            Text(quote.name)
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(conditionPrice(quote))
                                .foregroundStyle(Theme.text)
                                .multilineTextAlignment(.trailing)
                        }
                        .font(.system(size: 12))
                    }
                    Text(report.conditionNote ?? "Lowest live TCGPlayer listing. Shipping is separate from the card price.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: "Slabs")
                HStack(spacing: 6) {
                    ForEach(SlabFilter.allCases) { choice in
                        PillButton(title: choice.rawValue, selected: slab == choice) {
                            slab = choice
                        }
                    }
                }
                Text(slabCaption)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: "Last solds")
                if ebayNeedsSignIn {
                    Button("Sign in to eBay") { showEbaySignIn = true }
                        .buttonStyle(GoldButtonStyle())
                    Text("eBay asks you to sign in before it will show sold listings, including PSA 10s. You can paste the eBay cookie in Settings instead.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if shownSales.isEmpty && (loading || ebayLoading) {
                    Text("Loading sold listings…")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                } else if shownSales.isEmpty && !ebayNeedsSignIn {
                    Text(emptySales)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if !loading && !ebayLoading && !ebayExhausted {
                        Color.clear.frame(height: 1).onAppear { loadMoreSolds() }
                            .frame(height: 24)
                    }
                } else if !shownSales.isEmpty {
                    ForEach(shownSales) { sale in
                        SoldCompRow(sale: sale)
                    }
                    if loadingMore || ebayLoading {
                        Text("Loading more solds…")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    if !loading && !ebayLoading && (visibleSales.count > soldLimit || !ebayExhausted) {
                        Color.clear.frame(height: 1).onAppear { loadMoreSolds() }
                            .frame(height: 24)
                    }
                }
            }
        }
        .task(id: taskID) {
            loading = true
            async let loaded = MarketFeeds().load(query)
            report = await loaded
            loading = false
            session.conditionCache[query.productID] = report.conditions
            session.rememberInventoryQuotes(using: library, cardIDs: [query.productID])
            library.captureSnapshot()
        }
        .task(id: soldTaskID) {
            soldGeneration += 1
            let generation = soldGeneration
            ebayLoading = true
            ebayNeedsSignIn = false
            soldLimit = 10
            loadingMore = false
            ebayExhausted = false
            ebaySales = []
            let ebayResult = await EbaySoldSearch.shared.fetch(
                keyword: query.keyword,
                cardName: query.name,
                slab: slab.rawValue,
                limit: 10
            )
            guard generation == soldGeneration else { return }
            ebaySales = ebayResult.sales
            ebayNeedsSignIn = ebayResult.needsSignIn
            ebayLoading = false
        }
        .sheet(isPresented: $showEbaySignIn) {
            EbayLoginSheet(keyword: query.keyword, cardName: query.name) { sales in
                ebaySales = sales
                ebayNeedsSignIn = sales.isEmpty
            }
        }
    }

    private var taskID: String { "\(query.productID)|\(query.language)|\(query.keyword)|\(SessionCookies.shared.revision)" }

    private var soldTaskID: String { "\(taskID)|\(slab.rawValue)" }

    private var slabCaption: String {
        switch slab {
        case .raw: return "Raw copies from recent Fanatics, Goldin, and eBay sales."
        case .psa: return "PSA slabs, including PSA 10s, from recent Fanatics, Goldin, and eBay sales."
        case .cgc: return "CGC slabs from recent Fanatics, Goldin, and eBay sales."
        case .other: return "BGS, SGC, and other slabs from recent sales."
        }
    }

    private func filtered(_ sales: [AuctionSale]) -> [AuctionSale] {
        sales.filter { $0.slab == slab.rawValue }
    }

    private var visibleSales: [AuctionSale] {
        ebaySales + filtered(report.fanatics) + filtered(report.goldin)
    }

    private var shownSales: [AuctionSale] {
        Array(visibleSales.prefix(soldLimit))
    }

    private func loadMoreSolds() {
        guard !loadingMore, !ebayLoading, !ebayNeedsSignIn else { return }
        if visibleSales.count > soldLimit {
            soldLimit += 10
            return
        }
        guard !ebayExhausted else { return }
        loadingMore = true
        let keyword = query.keyword
        let name = query.name
        let filter = slab.rawValue
        let generation = soldGeneration
        Task {
            let more = await EbaySoldSearch.shared.fetchMore(keyword: keyword, cardName: name, slab: filter, limit: 10)
            guard generation == soldGeneration else {
                loadingMore = false
                return
            }
            if more.needsSignIn, ebaySales.isEmpty {
                ebayNeedsSignIn = true
            }
            var seen = Set(ebaySales.map(\.id))
            let before = ebaySales.count
            for sale in more.sales where seen.insert(sale.id).inserted {
                ebaySales.append(sale)
            }
            if ebaySales.count == before {
                ebayExhausted = true
            } else {
                soldLimit += 10
            }
            loadingMore = false
        }
    }

    private var emptySales: String {
        if ebayNeedsSignIn {
            return "eBay has sold listings for this card, including PSA 10s. Sign in once and they show up here."
        }
        if report.fanaticsNote != nil && report.goldinNote != nil && ebaySales.isEmpty {
            return "Fanatics, Goldin, and eBay are unavailable right now."
        }
        let foundOther = !report.fanatics.isEmpty || !report.goldin.isEmpty || !ebaySales.isEmpty
        if foundOther {
            return "No \(slab.rawValue) copies in these results. The other sales are graded. Scroll to keep looking on eBay."
        }
        return "No \(slab.rawValue) sale matched \(query.name)."
    }

    private func conditionPrice(_ quote: ConditionQuote) -> String {
        guard let price = quote.price else { return "—" }
        if let shipping = quote.shipping, shipping > 0.004 {
            return "\(Money.usd(price)) + \(Money.usd(shipping)) ship"
        }
        return Money.usd(price)
    }

}

private struct SoldCompRow: View {
    var sale: AuctionSale

    var body: some View {
        Button {
            if let url = sale.url { UIApplication.shared.open(url) }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                CardThumb(urlString: sale.imageURL, width: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(sale.source.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.7)
                        .foregroundStyle(Theme.faint)
                    Text(sale.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                soldColumn("Date Sold", dateText, width: 100)
                soldColumn("Type", sale.saleType, width: 80)
                soldColumn("Price", sale.price > 0 ? Money.usd(sale.price) : "—", width: 78, trailing: true)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    private var dateText: String {
        guard let date = sale.date else { return "—" }
        return date.formatted(
            Date.FormatStyle()
                .month(.abbreviated)
                .day()
                .year()
                .locale(Locale(identifier: "en_US"))
        )
    }

    private func soldColumn(_ label: String, _ value: String, width: CGFloat, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: width, alignment: trailing ? .trailing : .leading)
    }
}


/// Big card art in the inspector that tilts with the pointer.
private struct InspectorArt: View {
    var urlString: String?
    var grade: String?

    var body: some View {
        let slabbed = SlabGrade.resolve(grade) != .raw
        let cardWidth: CGFloat = slabbed ? 150 : 210
        let size: CGSize = slabbed
            ? CGSize(width: cardWidth / SlabArt.windowW, height: cardWidth / SlabArt.windowW * SlabArt.imageAspect)
            : CGSize(width: cardWidth, height: cardWidth * 1.396)
        HStack {
            Spacer()
            HoloCard(maxTilt: 12) {
                if slabbed {
                    CardThumb(urlString: urlString, width: cardWidth, grade: grade)
                } else {
                    RemoteImage(url: URL(string: urlString ?? "")) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.surface2)
                            .shimmer()
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            Spacer()
        }
        .padding(.vertical, 8)
        .background(
            RadialGradient(colors: [Theme.gold.opacity(0.16), .clear], center: .center, startRadius: 10, endRadius: 220)
        )
    }
}

private struct CloseGlyph: View {
    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.muted)
            .frame(width: 26, height: 26)
            .background(Color.white.opacity(0.06), in: Circle())
    }
}
