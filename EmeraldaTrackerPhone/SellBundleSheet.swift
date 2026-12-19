import SwiftUI

struct SellBundleDraft: Identifiable, Hashable {
    var id: UUID
    var quantity: Int
    var estimate: Double?
}

struct SellBundleSheet: View {
    var lotIDs: [UUID]
    var onSold: () -> Void
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [SellBundleDraft]
    @State private var salePrice = 0.0
    @State private var soldAt = Date()
    @State private var notes = ""
    @State private var loadingMarkets = true

    init(lotIDs: [UUID], lots: [Lot], onSold: @escaping () -> Void) {
        self.lotIDs = lotIDs
        self.onSold = onSold
        _drafts = State(initialValue: lotIDs.compactMap { id in
            guard let lot = lots.first(where: { $0.id == id }) else { return nil }
            return SellBundleDraft(id: id, quantity: lot.quantity, estimate: nil)
        })
    }

    var body: some View {
        let rows = draftedLots
        let allocation = completeShares(rows).flatMap { BundleCost.allocate(lines: $0, paid: salePrice) }
        let ready = allocation != nil && rows.count >= 2
        let marketTotal = rows.reduce(0.0) { total, row in
            total + (marketEach(row.lot, draft: row.draft) ?? 0) * Double(row.draft.quantity)
        }
        VStack(alignment: .leading, spacing: 14) {
            Text("Sell as a bundle")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Each card’s sale price is its market value divided by the bundle’s market value, then multiplied by what you sold the bundle for. Change a card’s market and its share and list price follow.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            CurrencyAmountField(title: "Sold the bundle for", usd: $salePrice)
            HStack {
                Text(loadingMarkets ? "Loading TCGPlayer prices…" : "Market value")
                    .foregroundStyle(Theme.muted)
                Spacer()
                Text(marketTotal > 0 ? Money.usd(marketTotal) : "—")
                    .figure(14, weight: .semibold)
            }
            .font(.system(size: 12))

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(rows, id: \.lot.id) { row in
                        line(row, allocation: allocation?.first { $0.id == row.lot.id })
                    }
                }
            }
            .frame(maxHeight: 320)

            if rows.contains(where: { marketEach($0.lot, draft: $0.draft) == nil }) {
                Text("Type a market value for every card. A number you type replaces the TCGPlayer price for this split.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DatePicker("Sold", selection: $soldAt, displayedComponents: .date)
            TextField("Notes", text: $notes)
                .textFieldStyle(.roundedBorder)
            if let show = library.activeShow {
                Text("These sales count toward \(show.name).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                Button("Record bundle sale") { record(allocation) }
                    .buttonStyle(GoldButtonStyle(enabled: ready && !loadingMarkets))
                    .disabled(!ready || loadingMarkets)
            }
        }
        .padding(22)
        .preferredColorScheme(.dark)
        .task {
            let ids = Set(rows.map(\.lot.cardID))
            for id in ids {
                await session.ensureCard(id: id, using: library)
            }
            if salePrice == 0 {
                let markup = ListSettings.shared.markupPercent
                let total = drafts.reduce(0.0) { sum, draft in
                    guard let lot = library.lots.first(where: { $0.id == draft.id }) else { return sum }
                    let market = PortfolioMath.unitMarket(lot, quote: session.price(for: lot))
                    let ask = ListPrice.storedUSD(
                        listPriceUSD: lot.listPrice,
                        marketUSD: market,
                        markupPercent: markup
                    ) ?? 0
                    return sum + ask * Double(draft.quantity)
                }
                if total > 0 { salePrice = total }
            }
            loadingMarkets = false
        }
    }

    private var draftedLots: [(lot: Lot, draft: SellBundleDraft)] {
        drafts.compactMap { draft in
            guard let lot = library.lots.first(where: { $0.id == draft.id }) else { return nil }
            return (lot, draft)
        }
    }

    private func completeShares(_ rows: [(lot: Lot, draft: SellBundleDraft)]) -> [BundleCost.Share]? {
        var shares: [BundleCost.Share] = []
        for row in rows {
            guard let market = marketEach(row.lot, draft: row.draft) else { return nil }
            shares.append(BundleCost.Share(id: row.lot.id, quantity: row.draft.quantity, marketEach: market))
        }
        return shares
    }

    private func marketEach(_ lot: Lot, draft: SellBundleDraft) -> Double? {
        if let estimate = draft.estimate, estimate > 0 { return estimate }
        if let override = lot.priceOverride, override > 0 { return override }
        if let market = session.price(for: lot)?.market, market > 0 { return market }
        return nil
    }

    private func listEach(_ lot: Lot, draft: SellBundleDraft) -> Double? {
        let market = marketEach(lot, draft: draft)
        let markup = ListSettings.shared.markupPercent
        if draft.estimate != nil {
            return ListPrice.storedUSD(listPriceUSD: nil, marketUSD: market, markupPercent: markup)
        }
        return ListPrice.storedUSD(
            listPriceUSD: lot.listPrice,
            marketUSD: market,
            markupPercent: markup
        )
    }

    private func line(_ row: (lot: Lot, draft: SellBundleDraft), allocation: BundleCost.Result?) -> some View {
        let lot = row.lot
        let draft = row.draft
        let cost = lot.averageCost * Double(draft.quantity)
        let profit = (allocation?.lineCost ?? 0) - cost
        let published = session.price(for: lot)?.market
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                CardThumb(urlString: lot.imageSmall, width: 36, grade: lot.grade)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lot.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text("\(lot.setName) · \(lot.numberLabel) · paid \(Money.usd(lot.averageCost)) each")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
            }
            HStack {
                Stepper(value: Binding(
                    get: { draft.quantity },
                    set: { quantity in
                        setQuantity(id: draft.id, quantity: quantity)
                    }
                ), in: 1...max(lot.quantity, 1)) {
                    Text("Qty \(draft.quantity)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(marketEach(lot, draft: draft).map { Money.usd($0 * Double(draft.quantity)) } ?? "No market")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(draft.estimate == nil && lot.priceOverride == nil ? Theme.text : Theme.gold)
                    Text(listEach(lot, draft: draft).map { "List \(Money.usd($0 * Double(draft.quantity)))" } ?? "List —")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text)
                    Text(allocation.map { "Sold for \(Money.usd($0.lineCost))" } ?? "Sold for —")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.gold)
                    if allocation != nil {
                        Text(Money.signedUSD(profit))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(profit >= 0 ? Theme.up : Theme.down)
                    }
                }
            }
            CurrencyAmountField(
                title: (lot.priceOverride ?? published) == nil ? "Market" : "Market override",
                usd: Binding(
                    get: { marketEach(lot, draft: draft) ?? 0 },
                    set: { value in
                        update(draft.id) { item in
                            let basis = lot.priceOverride ?? published
                            if let basis, basis > 0, abs(value - basis) < 0.02 {
                                item.estimate = nil
                            } else {
                                item.estimate = value > 0 ? value : nil
                            }
                        }
                    }
                )
            )
        }
        .padding(10)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func update(_ id: UUID, _ change: (inout SellBundleDraft) -> Void) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        var draft = drafts[index]
        change(&draft)
        drafts[index] = draft
    }

    private func setQuantity(id: UUID, quantity: Int) {
        let before = askingTotal()
        update(id) { $0.quantity = quantity }
        let after = askingTotal()
        if before > 0, after > 0 {
            salePrice = (salePrice * after / before * 100).rounded() / 100
        } else if after > 0 {
            salePrice = after
        }
    }

    private func askingTotal() -> Double {
        draftedLots.reduce(0) { sum, row in
            let unit = listEach(row.lot, draft: row.draft) ?? marketEach(row.lot, draft: row.draft) ?? 0
            return sum + unit * Double(row.draft.quantity)
        }
    }

    private func record(_ allocation: [BundleCost.Result]?) {
        guard let allocation else { return }
        let byID = Dictionary(uniqueKeysWithValues: allocation.map { ($0.id, $0) })
        let lines = draftedLots.compactMap { row -> (id: UUID, quantity: Int, unitPrice: Double)? in
            guard let share = byID[row.lot.id] else { return nil }
            return (row.lot.id, row.draft.quantity, share.unitCost)
        }
        guard lines.count == draftedLots.count,
              let message = library.sellBundle(lines: lines, date: soldAt, notes: notes) else { return }
        session.showBanner(message, sound: .sale)
        onSold()
        dismiss()
    }
}
