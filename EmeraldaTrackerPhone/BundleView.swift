import Observation
import SwiftUI

@MainActor
@Observable
final class BundlePaySettings {
    static let shared = BundlePaySettings()

    private let key = "PokemonTracker.bundlePercent"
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

struct BundleColumn: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var collectionID: UUID?
    @State private var newCollectionName = ""
    @State private var acquiredAt = Date()

    var body: some View {
        @Bindable var session = session
        let percent = BundlePaySettings.shared.percent
        let marketTotal = session.bundleLines.reduce(0.0) { total, line in
            total + (basis(line) ?? 0) * Double(line.quantity)
        }
        let suggested = BundlePay.amount(market: marketTotal, percent: percent)
        let effectivePaid = session.bundlePaidCustom ? session.bundlePaid : suggested
        let allocation = costShares.flatMap { BundleCost.allocate(lines: $0, paid: effectivePaid) }
        let ready = allocation != nil && !session.bundleLines.isEmpty
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bundle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("Each card’s cost is its share of the bundle’s market, times what you pay. That pay amount follows a percent of market until you type a bundle price, which then overrides the percent. For a PSA card, type its current market. TCGPlayer does not price slabs.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Stepper(value: Binding(
                get: { BundlePaySettings.shared.percent },
                set: { BundlePaySettings.shared.setPercent($0) }
            ), in: 0...150, step: 5) {
                Text("Pay at \(Int(percent.rounded()))% of market")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
            }

            CurrencyAmountField(
                title: "Paid for the bundle",
                usd: Binding(
                    get: { effectivePaid },
                    set: { value in
                        if abs(value - suggested) < 0.02 {
                            session.bundlePaidCustom = false
                            session.bundlePaid = suggested
                        } else {
                            session.bundlePaidCustom = true
                            session.bundlePaid = max(0, value)
                        }
                    }
                )
            )
            if session.bundlePaidCustom {
                HStack(alignment: .firstTextBaseline) {
                    Text("Custom price overrides \(Int(percent.rounded()))% (\(suggested > 0 ? Money.usd(suggested) : "—")).")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Use percent") {
                        session.bundlePaidCustom = false
                        session.bundlePaid = suggested
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.gold)
                }
            }
            HStack {
                Text("Market value")
                    .foregroundStyle(Theme.muted)
                Spacer()
                Text(marketTotal > 0 ? Money.usd(marketTotal) : "—")
                    .figure(14, weight: .semibold)
            }
            .font(.system(size: 12))

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
            if session.bundleLines.isEmpty {
                Text("Search for a card, or identify photos, then choose Add to bundle.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                    VStack(spacing: 8) {
                        if session.bundleLines.contains(where: { SlabGrade.resolve($0.grade) == .raw }) {
                            ConditionChooser(value: sharedRawCondition) { condition in
                                for line in session.bundleLines where SlabGrade.resolve(line.grade) == .raw {
                                    session.updateBundleLine(line.id) { item in
                                        item.condition = condition.stored
                                        item.estimate = nil
                                    }
                                }
                            }
                        }
                        ForEach(session.bundleLines) { line in
                            lineRow(line, allocation: allocation?.first { $0.id == line.id })
                        }
                    }
            }

            if let reason = blockReason(ready: ready) {
                Text(reason)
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(RetractIslandOnScroll())

            if let show = library.activeShow {
                Text("This buy is logged on \(show.name).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
            }

            HStack {
                Button("Cancel") { session.closeBundle() }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                Button("Save bundle") { save(allocation) }
                    .buttonStyle(GoldButtonStyle(enabled: ready))
                    .disabled(!ready)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
        .onAppear {
            if collectionID == nil {
                collectionID = library.defaultCollectionID(preferring: session.collectionFilter)
            }
        }
        .task(id: session.bundleLines.map(\.card.id).joined(separator: "|")) {
            for id in Set(session.bundleLines.map(\.card.id)) {
                await session.ensureConditions(cardID: id, language: session.listingLanguage(cardID: id))
            }
        }
    }

    private var sharedRawCondition: CardCondition? {
        let raw = session.bundleLines.filter { SlabGrade.resolve($0.grade) == .raw }
        guard let first = raw.first else { return nil }
        let value = CardCondition.resolve(first.condition)
        return raw.allSatisfy { CardCondition.resolve($0.condition) == value } ? value : nil
    }

    private var costShares: [BundleCost.Share]? {
        var shares: [BundleCost.Share] = []
        for line in session.bundleLines {
            guard let market = basis(line) else { return nil }
            shares.append(BundleCost.Share(id: line.id, quantity: line.quantity, marketEach: market))
        }
        return shares
    }

    private var collectionBinding: Binding<UUID> {
        Binding(
            get: { collectionID ?? library.collections.first?.id ?? UUID() },
            set: { collectionID = $0 }
        )
    }

    private func blockReason(ready: Bool) -> String? {
        if session.bundleLines.isEmpty { return nil }
        if session.bundleLines.contains(where: { SlabGrade.resolve($0.grade) != .raw && ($0.estimate ?? 0) <= 0 }) {
            return "Type the current market for each PSA card. What you paid is the bundle price, split by those markets."
        }
        if session.bundleLines.contains(where: { basis($0) == nil }) {
            return "Type a market value for every card. A number you type replaces the TCGPlayer price for this split."
        }
        if ready { return nil }
        return "Add the cards and the price you paid for the bundle."
    }

    private func lineRow(_ line: BundleLine, allocation: BundleCost.Result?) -> some View {
        let variants = VariantName.sorted(Array(line.card.priceMap.keys))
        let choices = variants.isEmpty ? ["normal"] : variants
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                CardThumb(urlString: line.card.images?.small, width: 36, grade: line.grade)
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
                    session.bundleLines.removeAll { $0.id == line.id }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.faint)
            }

            if choices.count > 1 {
                Picker("Printing", selection: Binding(
                    get: { line.variant },
                    set: { newValue in
                        session.updateBundleLine(line.id) { item in
                            item.variant = newValue
                            if SlabGrade.resolve(item.grade) == .raw, (item.card.priceMap[newValue]?.market ?? 0) > 0 {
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
                        session.updateBundleLine(line.id) { $0.quantity = quantity }
                    }
                ), in: 1...500) {
                    Text("Qty \(line.quantity)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(basis(line).map { Money.usd($0 * Double(line.quantity)) } ?? "No market")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(line.estimate == nil ? Theme.text : Theme.gold)
                    Text(listLabel(line))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text)
                    Text(allocation.map { "Paid \(Money.usd($0.lineCost))" } ?? "Paid —")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.gold)
                }
            }

            Picker("Grade", selection: Binding(
                get: { SlabGrade.resolve(line.grade) },
                set: { grade in
                    session.updateBundleLine(line.id) { item in
                        item.grade = grade.stored
                        if grade != .raw { item.condition = nil }
                    }
                }
            )) {
                ForEach(SlabGrade.allCases) { grade in
                    Text(grade.rawValue).tag(grade)
                }
            }

            if SlabGrade.resolve(line.grade) == .raw {
                ConditionChooser(value: CardCondition.resolve(line.condition)) { condition in
                    session.updateBundleLine(line.id) { item in
                        item.condition = condition.stored
                        item.estimate = nil
                    }
                }
            }

            CurrencyAmountField(
                title: marketTitle(line),
                usd: Binding(
                    get: {
                        if SlabGrade.resolve(line.grade) != .raw { return line.estimate ?? 0 }
                        return basis(line) ?? 0
                    },
                    set: { value in
                        session.updateBundleLine(line.id) { item in
                            if SlabGrade.resolve(item.grade) != .raw {
                                item.estimate = value > 0 ? value : nil
                                return
                            }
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
            if SlabGrade.resolve(line.grade) != .raw {
                Text("Type this slab’s current market. Paid is its share of the bundle price.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// Price saved for a raw card that is not Near Mint: a typed estimate, otherwise that condition's listing.
    private func playedMarket(_ line: BundleLine) -> Double? {
        guard SlabGrade.resolve(line.grade) == .raw, CardCondition.resolve(line.condition) != .nearMint else { return nil }
        if let estimate = line.estimate, estimate > 0 { return estimate }
        return session.conditionListing(cardID: line.card.id, condition: CardCondition.resolve(line.condition))
    }

    private func basis(_ line: BundleLine) -> Double? {
        if SlabGrade.resolve(line.grade) != .raw {
            guard let estimate = line.estimate, estimate > 0 else { return nil }
            return estimate
        }
        if let estimate = line.estimate, estimate > 0 { return estimate }
        return ConditionPrice.value(
            nmMarket: line.publishedMarket,
            condition: CardCondition.resolve(line.condition),
            listing: session.conditionListing(cardID: line.card.id, condition: CardCondition.resolve(line.condition))
        )
    }

    private func marketTitle(_ line: BundleLine) -> String {
        if SlabGrade.resolve(line.grade) != .raw { return "Current market" }
        return line.publishedMarket == nil ? "Market" : "Market override"
    }

    private func listLabel(_ line: BundleLine) -> String {
        guard let each = ListPrice.displayAmount(
            listPriceUSD: nil,
            marketUSD: basis(line),
            markupPercent: ListSettings.shared.markupPercent
        ) else { return "List —" }
        return "List \(ListPrice.format(each * Double(line.quantity)))"
    }

    private func printingLabel(_ key: String, card: RemoteCard) -> String {
        let name = VariantName.display(key)
        if let market = card.priceMap[key]?.market, market > 0 {
            return "\(name) · \(Money.usd(market))"
        }
        return name
    }

    private func save(_ allocation: [BundleCost.Result]?) {
        guard let allocation, allocation.count == session.bundleLines.count else { return }
        var destination = collectionBinding.wrappedValue
        let typed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, let created = library.createCollection(name: typed) {
            destination = created
        }
        let byID = Dictionary(uniqueKeysWithValues: allocation.map { ($0.id, $0) })
        let markup = ListSettings.shared.markupPercent
        let lines = session.bundleLines.compactMap { line -> (card: RemoteCard, variant: String, quantity: Int, unitCost: Double, listPrice: Double?, condition: String?, grade: String?, market: Double?)? in
            guard let cost = byID[line.id] else { return nil }
            let graded = SlabGrade.resolve(line.grade) != .raw
            let list = graded || line.estimate == nil ? nil : ListPrice.storedUSD(listPriceUSD: nil, marketUSD: basis(line), markupPercent: markup)
            let market = graded ? basis(line) : playedMarket(line)
            return (line.card, line.variant, line.quantity, cost.unitCost, list, graded ? nil : line.condition, graded ? line.grade : nil, market)
        }
        guard lines.count == session.bundleLines.count,
              let message = library.addBundle(lines: lines, collectionID: destination, acquiredAt: acquiredAt) else { return }
        session.closeBundle()
        session.section = .inventory
        session.showBanner(message, sound: .coin)
    }
}
