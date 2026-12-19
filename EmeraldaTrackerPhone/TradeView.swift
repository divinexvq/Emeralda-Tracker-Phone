import Foundation
import Observation
import SwiftUI

struct TradeOffer: Identifiable, Hashable {
    var id: UUID
    var quantity: Int
    var estimate: Double?
}

struct TradeLine: Identifiable, Hashable {
    var id = UUID()
    var card: RemoteCard
    var variant: String
    var quantity: Int
    var estimate: Double?
    var condition: String? = nil

    var publishedMarket: Double? {
        let market = card.priceMap[variant]?.market ?? 0
        return market > 0 ? market : nil
    }
}

enum TradeCost {
    static func unitCost(market: Double, percent: Double) -> Double {
        guard market > 0 else { return 0 }
        let clamped = min(max(percent, 0), 300)
        let cents = Int((market * clamped / 100 * 100).rounded())
        return Double(max(cents, 0)) / 100
    }
}

@MainActor
@Observable
final class TradeSettings {
    static let shared = TradeSettings()

    private let key = "PokemonTracker.tradePercent"
    var percent: Double

    private init() {
        if let stored = UserDefaults.standard.object(forKey: key) as? Double {
            percent = min(max(stored, 0), 300)
        } else {
            percent = 80
        }
    }

    func setPercent(_ value: Double) {
        let clamped = min(max(value, 0), 300)
        guard abs(clamped - percent) > 0.01 else { return }
        percent = clamped
        UserDefaults.standard.set(clamped, forKey: key)
    }
}

struct TradeColumn: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var collectionID: UUID?
    @State private var newCollectionName = ""
    @State private var acquiredAt = Date()

    var body: some View {
        let percent = TradeSettings.shared.percent
        let incomingReady = !session.tradeLines.isEmpty && session.tradeLines.allSatisfy { basis($0) != nil }
        let outgoingReady = !session.tradeOffers.isEmpty && session.tradeOffers.allSatisfy { offerBasis($0) != nil && offerQuantityValid($0) }
        let ready = incomingReady && outgoingReady
        let incomingTotal = session.tradeLines.reduce(0.0) { sum, line in
            guard let market = basis(line) else { return sum }
            return sum + TradeCost.unitCost(market: market, percent: percent) * Double(line.quantity)
        }
        let outgoingTotal = session.tradeOffers.reduce(0.0) { sum, offer in
            guard let market = offerBasis(offer) else { return sum }
            return sum + market * Double(offer.quantity)
        }
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Take trade")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("Select cards to give in Inventory and cards to take in Research. Each side is valued at your trade percentage of market. The cards you give leave inventory at that value, and their profit is what you make on them. This panel stays open until you cancel or save.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Stepper(value: Binding(
                get: { TradeSettings.shared.percent },
                set: { TradeSettings.shared.setPercent($0) }
            ), in: 0...150, step: 5) {
                Text("Take at \(Int(percent.rounded()))%")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
            }

            HStack {
                Text("Giving")
                    .foregroundStyle(Theme.muted)
                Spacer()
                Text(session.tradeOffers.isEmpty ? "—" : Money.usd(outgoingTotal))
                    .figure(14, weight: .semibold)
            }
            .font(.system(size: 12))
            HStack {
                Text("Receiving")
                    .foregroundStyle(Theme.muted)
                Spacer()
                Text(session.tradeLines.isEmpty ? "—" : Money.usd(incomingTotal))
                    .figure(14, weight: .semibold)
            }
            .font(.system(size: 12))

            VStack(alignment: .leading, spacing: 10) {
                    Text("From your collection")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                    if session.tradeOffers.isEmpty {
                        Text("Select cards in Inventory. Choose Give this on a row.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    ForEach(session.tradeOffers) { offer in
                        if let lot = library.lots.first(where: { $0.id == offer.id }) {
                            offerRow(offer, lot: lot, percent: percent)
                        }
                    }

                    Text("Receiving")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                        .padding(.top, 4)
                    if session.tradeLines.isEmpty {
                        Text("Select cards in Research. Choose Take this on a result.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    ForEach(session.tradeLines) { line in
                        lineRow(line, percent: percent)
                    }
            }

            if session.tradeLines.contains(where: { basis($0) == nil }) || session.tradeOffers.contains(where: { offerBasis($0) == nil }) {
                Text("Type a market value for every card that has no saved price.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker("Collection", selection: collectionBinding) {
                ForEach(library.collections) { collection in
                    Text(collection.name).tag(collection.id)
                }
            }
            TextField("Or create a collection", text: $newCollectionName)
                .textFieldStyle(.roundedBorder)
            DatePicker("Acquired", selection: $acquiredAt, displayedComponents: .date)

            if let show = library.activeShow {
                Text("This trade is logged on \(show.name).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
            }

            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Button("Cancel") { session.closeTrade() }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                Button("Save trade") { save(percent: percent) }
                    .buttonStyle(GoldButtonStyle(enabled: ready))
                    .disabled(!ready)
            }
            .padding(16)
            }
            .background(Theme.sidebar)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
        .onAppear {
            if collectionID == nil {
                collectionID = library.defaultCollectionID(preferring: session.collectionFilter)
            }
        }
        .task(id: session.tradeLines.map(\.card.id).joined(separator: "|")) {
            for id in Set(session.tradeLines.map(\.card.id)) {
                await session.ensureConditions(cardID: id, language: session.listingLanguage(cardID: id))
            }
        }
    }

    private var collectionBinding: Binding<UUID> {
        Binding(
            get: { collectionID ?? library.collections.first?.id ?? UUID() },
            set: { collectionID = $0 }
        )
    }

    private func offerQuantityValid(_ offer: TradeOffer) -> Bool {
        guard let lot = library.lots.first(where: { $0.id == offer.id }) else { return false }
        return offer.quantity > 0 && offer.quantity <= lot.quantity
    }

    private func offerBasis(_ offer: TradeOffer) -> Double? {
        if let estimate = offer.estimate, estimate > 0 { return estimate }
        guard let lot = library.lots.first(where: { $0.id == offer.id }) else { return nil }
        if let override = lot.priceOverride, override > 0 { return override }
        if let market = lot.marketPrice, market > 0 { return market }
        return session.price(for: lot)?.market
    }

    private func offerRow(_ offer: TradeOffer, lot: Lot, percent: Double) -> some View {
        let automatic = lot.priceOverride ?? lot.marketPrice ?? session.price(for: lot)?.market
        let value = offerBasis(offer).map { $0 * Double(offer.quantity) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                CardThumb(urlString: lot.imageSmall, width: 36, grade: lot.grade)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lot.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text("Paid \(Money.usd(lot.averageCost)) each · \(lot.quantity) on hand")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 4)
                Button("Remove") {
                    session.tradeOffers.removeAll { $0.id == offer.id }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.faint)
            }
            HStack(spacing: 8) {
                Stepper(value: Binding(
                    get: { offer.quantity },
                    set: { quantity in
                        guard let index = session.tradeOffers.firstIndex(where: { $0.id == offer.id }) else { return }
                        session.tradeOffers[index].quantity = min(max(quantity, 1), lot.quantity)
                    }
                ), in: 1...max(lot.quantity, 1)) {
                    Text("Qty \(offer.quantity)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 4)
                Text(value.map { "Away at \(Money.usd($0))" } ?? "Away at —")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
            CurrencyAmountField(
                title: automatic == nil ? "Market" : "Market override",
                usd: Binding(
                    get: { offerBasis(offer) ?? 0 },
                    set: { newValue in
                        guard let index = session.tradeOffers.firstIndex(where: { $0.id == offer.id }) else { return }
                        if let automatic, abs(newValue - automatic) < 0.02 {
                            session.tradeOffers[index].estimate = nil
                        } else {
                            session.tradeOffers[index].estimate = newValue > 0 ? newValue : nil
                        }
                    }
                )
            )
        }
        .padding(10)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func lineRow(_ line: TradeLine, percent: Double) -> some View {
        let variants = VariantName.sorted(Array(line.card.priceMap.keys))
        let choices = variants.isEmpty ? ["normal"] : variants
        let cost = basis(line).map { TradeCost.unitCost(market: $0, percent: percent) * Double(line.quantity) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                CardThumb(urlString: line.card.images?.small, width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.card.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(line.card.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("Remove") {
                    session.tradeLines.removeAll { $0.id == line.id }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.faint)
            }

            if choices.count > 1 {
                Picker("Printing", selection: Binding(
                    get: { line.variant },
                    set: { newValue in
                        session.updateTradeLine(line.id) { item in
                            item.variant = newValue
                            if (item.card.priceMap[newValue]?.market ?? 0) > 0 {
                                item.estimate = nil
                            }
                        }
                    }
                )) {
                    ForEach(choices, id: \.self) { key in
                        Text(printingLabel(key, card: line.card)).tag(key)
                    }
                }
                .labelsHidden()
            }

            HStack(spacing: 8) {
                Stepper(value: Binding(
                    get: { line.quantity },
                    set: { quantity in
                        session.updateTradeLine(line.id) { $0.quantity = quantity }
                    }
                ), in: 1...500) {
                    Text("Qty \(line.quantity)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(basis(line).map { "Market \(Money.usd($0))" } ?? "No market")
                        .font(.system(size: 11))
                        .foregroundStyle(line.estimate == nil ? Theme.muted : Theme.gold)
                    Text(cost.map { "In at \(Money.usd($0))" } ?? "In at —")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }

            ConditionChooser(value: CardCondition.resolve(line.condition)) { condition in
                session.updateTradeLine(line.id) { $0.condition = condition.stored }
            }

            CurrencyAmountField(
                title: line.publishedMarket == nil ? "Market" : "Market override",
                usd: Binding(
                    get: { basis(line) ?? 0 },
                    set: { value in
                        session.updateTradeLine(line.id) { item in
                            let automatic = ConditionPrice.value(
                                nmMarket: item.publishedMarket,
                                condition: CardCondition.resolve(item.condition),
                                listing: session.conditionListing(cardID: item.card.id, condition: CardCondition.resolve(item.condition))
                            )
                            if let automatic, abs(value - automatic) < 0.02 {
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

    /// Price saved for a card that is not Near Mint: a typed estimate, otherwise that condition's listing.
    private func playedMarket(_ line: TradeLine) -> Double? {
        guard CardCondition.resolve(line.condition) != .nearMint else { return nil }
        if let estimate = line.estimate, estimate > 0 { return estimate }
        return session.conditionListing(cardID: line.card.id, condition: CardCondition.resolve(line.condition))
    }

    private func basis(_ line: TradeLine) -> Double? {
        if let estimate = line.estimate, estimate > 0 { return estimate }
        return ConditionPrice.value(
            nmMarket: line.publishedMarket,
            condition: CardCondition.resolve(line.condition),
            listing: session.conditionListing(cardID: line.card.id, condition: CardCondition.resolve(line.condition))
        )
    }

    private func printingLabel(_ key: String, card: RemoteCard) -> String {
        let name = VariantName.display(key)
        if let market = card.priceMap[key]?.market, market > 0 {
            return "\(name) · \(Money.usd(market))"
        }
        return name
    }

    private func save(percent: Double) {
        guard session.tradeLines.allSatisfy({ basis($0) != nil }),
              session.tradeOffers.allSatisfy({ offerBasis($0) != nil && offerQuantityValid($0) }) else { return }
        var destination = collectionBinding.wrappedValue
        let typed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, let created = library.createCollection(name: typed) {
            destination = created
        }
        let lines = session.tradeLines.compactMap { line -> (card: RemoteCard, variant: String, quantity: Int, unitCost: Double, condition: String?, market: Double?)? in
            guard let market = basis(line) else { return nil }
            return (line.card, line.variant, line.quantity, TradeCost.unitCost(market: market, percent: percent), line.condition, playedMarket(line))
        }
        let outgoing = session.tradeOffers.compactMap { offer -> (id: UUID, quantity: Int, unitPrice: Double)? in
            guard let market = offerBasis(offer) else { return nil }
            return (offer.id, offer.quantity, market)
        }
        guard lines.count == session.tradeLines.count,
              outgoing.count == session.tradeOffers.count,
              let message = library.addTrade(lines: lines, outgoing: outgoing, collectionID: destination, acquiredAt: acquiredAt, percent: percent) else { return }
        session.closeTrade()
        session.section = .inventory
        session.showBanner(message, sound: .success)
    }
}
