import Foundation
import Observation

@MainActor
@Observable
final class Library {
    private(set) var collections: [CardCollection] = []
    private(set) var lots: [Lot] = []
    private(set) var sales: [SaleRecord] = []
    private(set) var snapshots: [PortfolioSnapshot] = []
    private(set) var pricePoints: [PricePoint] = []
    private(set) var shows: [ShowSession] = []
    private(set) var events: [ShowEvent] = []
    var quoteFor: ((Lot) -> TCGPrice?)?
    var saveError: String?
    var loadError: String?
    private(set) var fileURL: URL
    private var snapshotTask: Task<Void, Never>?
    private var lastPlayedConditions: [UUID: String] = [:]
    private var clearedConditions: Set<UUID> = []
    /// Called after every save that came from this device, so sync can send the change.
    @ObservationIgnored var onSaved: (() -> Void)?
    @ObservationIgnored private var applyingSync = false

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init() {
        fileURL = Self.makeURL()
        load()
        seedIfNeeded()
        stripSaleQuotes()
    }

    func reloadFromStore() {
        fileURL = Self.makeURL()
        loadError = nil
        clearedConditions = []
        lastPlayedConditions = [:]
        load()
        seedIfNeeded()
        stripSaleQuotes()
        captureSnapshot()
        onSaved?()
    }

    var totals: PortfolioTotals {
        let lookup = quoteFor
        return PortfolioMath.totals(lots: lots, sales: sales) { lookup?($0) }
    }

    var activeShow: ShowSession? {
        shows.first { $0.endedAt == nil }
    }

    @discardableResult
    func startShow(name: String, notes: String) -> ShowSession? {
        guard activeShow == nil else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let show = ShowSession(
            id: UUID(),
            name: trimmed,
            startedAt: .now,
            endedAt: nil,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        shows.insert(show, at: 0)
        save()
        return show
    }

    @discardableResult
    func endShow() -> ShowSession? {
        guard let index = shows.firstIndex(where: { $0.endedAt == nil }) else { return nil }
        shows[index].endedAt = .now
        let ended = shows[index]
        save()
        return ended
    }

    @discardableResult
    func resumeShow(id: UUID) -> ShowSession? {
        guard activeShow == nil, let index = shows.firstIndex(where: { $0.id == id }), shows[index].endedAt != nil else { return nil }
        shows[index].endedAt = nil
        let show = shows[index]
        save()
        return show
    }

    func collectionName(for id: UUID) -> String {
        collections.first { $0.id == id }?.name ?? "Collection"
    }

    func defaultCollectionID(preferring filter: String) -> UUID {
        if let id = UUID(uuidString: filter), collections.contains(where: { $0.id == id }) {
            return id
        }
        return collections.sorted { $0.sortIndex < $1.sortIndex }.first?.id ?? UUID()
    }

    @discardableResult
    func createCollection(name: String) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = UUID()
        let next = (collections.map(\.sortIndex).max() ?? -1) + 1
        collections.append(CardCollection(id: id, name: trimmed, createdAt: .now, sortIndex: next))
        save()
        return id
    }

    func renameCollection(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[index].name = trimmed
        save()
    }

    func deleteCollection(id: UUID) {
        guard collections.count > 1, collections.contains(where: { $0.id == id }) else { return }
        lots.removeAll { $0.collectionID == id }
        collections.removeAll { $0.id == id }
        recordSnapshot()
        save()
    }

    @discardableResult
    func addLot(
        card: RemoteCard,
        variant: String,
        quantity: Int,
        unitCost: Double,
        collectionID: UUID,
        acquiredAt: Date,
        notes: String,
        condition: CardCondition = .nearMint,
        grade: SlabGrade = .raw,
        market: Double? = nil
    ) -> String? {
        guard quantity > 0, unitCost >= 0, collections.contains(where: { $0.id == collectionID }) else { return nil }
        let graded = grade != .raw
        if graded, (market ?? 0) <= 0 { return nil }
        let quote = graded ? nil : card.priceMap[variant]
        let keptMarket = graded ? market : Self.keptRawMarket(quote: quote, condition: condition, conditionMarket: market)
        let lot = Lot(
            id: UUID(),
            collectionID: collectionID,
            cardID: card.id,
            name: card.name,
            setName: card.set.name,
            setID: card.set.id,
            number: card.number ?? "",
            printedTotal: card.set.printedTotal,
            rarity: card.rarity ?? "",
            imageSmall: card.images?.small ?? "",
            imageLarge: card.images?.large ?? card.images?.small ?? "",
            variant: variant,
            quantity: quantity,
            averageCost: unitCost,
            acquiredAt: acquiredAt,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            marketPrice: keptMarket,
            lowPrice: graded || condition != .nearMint ? nil : quote?.low,
            midPrice: graded || condition != .nearMint ? nil : quote?.mid,
            highPrice: graded || condition != .nearMint ? nil : quote?.high,
            priceUpdatedAt: keptMarket == nil ? nil : .now,
            tcgplayerURL: card.tcgplayer?.url,
            cardmarketTrend: nil,
            priceOverride: graded ? market : nil,
            condition: graded ? nil : condition.stored,
            grade: grade.stored
        )
        lots.append(lot)
        logShow(
            kind: "buy",
            title: "Bought \(quantity) × \(card.name)",
            detail: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            collectionName: collectionName(for: collectionID),
            amount: unitCost * Double(quantity),
            date: acquiredAt
        )
        recordSnapshot()
        save()
        return "Added \(quantity) × \(card.name) to \(collectionName(for: collectionID))"
    }

    @discardableResult
    func addBundle(
        lines: [(card: RemoteCard, variant: String, quantity: Int, unitCost: Double, listPrice: Double?, condition: String?, grade: String?, market: Double?)],
        collectionID: UUID,
        acquiredAt: Date
    ) -> String? {
        guard !lines.isEmpty, collections.contains(where: { $0.id == collectionID }) else { return nil }
        guard lines.allSatisfy({ line in
            line.quantity > 0 && line.unitCost >= 0 && (SlabGrade.resolve(line.grade) == .raw || (line.market ?? 0) > 0)
        }) else { return nil }
        for line in lines {
            let graded = SlabGrade.resolve(line.grade) != .raw
            let condition = CardCondition.resolve(line.condition)
            let quote = graded || condition != .nearMint ? nil : line.card.priceMap[line.variant]
            let keptMarket = graded ? line.market : Self.keptRawMarket(quote: quote, condition: condition, conditionMarket: line.market)
            lots.append(Lot(
                id: UUID(),
                collectionID: collectionID,
                cardID: line.card.id,
                name: line.card.name,
                setName: line.card.set.name,
                setID: line.card.set.id,
                number: line.card.number ?? "",
                printedTotal: line.card.set.printedTotal,
                rarity: line.card.rarity ?? "",
                imageSmall: line.card.images?.small ?? "",
                imageLarge: line.card.images?.large ?? line.card.images?.small ?? "",
                variant: line.variant,
                quantity: line.quantity,
                averageCost: line.unitCost,
                acquiredAt: acquiredAt,
                notes: "Bundle",
                marketPrice: keptMarket,
                lowPrice: graded || condition != .nearMint ? nil : quote?.low,
                midPrice: graded || condition != .nearMint ? nil : quote?.mid,
                highPrice: graded || condition != .nearMint ? nil : quote?.high,
                priceUpdatedAt: keptMarket == nil ? nil : .now,
                tcgplayerURL: line.card.tcgplayer?.url,
                cardmarketTrend: nil,
                priceOverride: graded ? line.market : nil,
                listPrice: line.listPrice,
                condition: graded ? nil : line.condition,
                grade: graded ? line.grade : nil
            ))
        }
        let copies = lines.reduce(0) { $0 + $1.quantity }
        let spent = lines.reduce(0.0) { $0 + $1.unitCost * Double($1.quantity) }
        logShow(
            kind: "buy",
            title: "Bought \(copies) \(copies == 1 ? "card" : "cards")",
            detail: "Bundle",
            collectionName: collectionName(for: collectionID),
            amount: spent,
            date: acquiredAt
        )
        recordSnapshot()
        save()
        return "Added \(copies) \(copies == 1 ? "copy" : "copies") from the bundle"
    }

    func addCopies(id: UUID, quantity: Int, unitCost: Double) -> String? {
        guard quantity > 0, unitCost >= 0, let index = lots.firstIndex(where: { $0.id == id }) else { return nil }
        let oldQuantity = lots[index].quantity
        let newQuantity = oldQuantity + quantity
        let oldCost = lots[index].averageCost * Double(oldQuantity)
        lots[index].averageCost = (oldCost + unitCost * Double(quantity)) / Double(newQuantity)
        lots[index].quantity = newQuantity
        logShow(
            kind: "buy",
            title: "Bought \(quantity) × \(lots[index].name)",
            detail: "",
            collectionName: collectionName(for: lots[index].collectionID),
            amount: unitCost * Double(quantity),
            date: .now
        )
        recordSnapshot()
        save()
        return "Added \(quantity) × \(lots[index].name)"
    }

    @discardableResult
    func addTrade(
        lines: [(card: RemoteCard, variant: String, quantity: Int, unitCost: Double, condition: String?, market: Double?)],
        outgoing: [(id: UUID, quantity: Int, unitPrice: Double)],
        collectionID: UUID,
        acquiredAt: Date,
        percent: Double
    ) -> String? {
        guard !lines.isEmpty, !outgoing.isEmpty, collections.contains(where: { $0.id == collectionID }) else { return nil }
        guard lines.allSatisfy({ $0.quantity > 0 && $0.unitCost >= 0 }) else { return nil }
        guard Set(outgoing.map(\.id)).count == outgoing.count else { return nil }
        for offer in outgoing {
            guard offer.quantity > 0, offer.unitPrice >= 0,
                  let lot = lots.first(where: { $0.id == offer.id }),
                  offer.quantity <= lot.quantity else { return nil }
        }
        var awayNames: [String] = []
        var awayProfit = 0.0
        for offer in outgoing {
            guard let index = lots.firstIndex(where: { $0.id == offer.id }) else { return nil }
            let lot = lots[index]
            let given = offer.quantity
            sales.append(SaleRecord(
                id: UUID(),
                lotID: lot.id,
                collectionID: lot.collectionID,
                collectionName: collectionName(for: lot.collectionID),
                cardID: lot.cardID,
                name: lot.name,
                setName: lot.setName,
                number: lot.number,
                printedTotal: lot.printedTotal,
                imageSmall: lot.imageSmall,
                variant: lot.variant,
                quantity: given,
                unitCost: lot.averageCost,
                unitPrice: offer.unitPrice,
                marketPrice: Self.keptSlabMarket(lot),
                soldAt: acquiredAt,
                notes: "Trade",
                showID: activeShow?.id,
                condition: lot.condition,
                grade: lot.grade
            ))
            awayProfit += (offer.unitPrice - lot.averageCost) * Double(given)
            awayNames.append(lot.name)
            if given >= lot.quantity {
                lots.remove(at: index)
            } else {
                lots[index].quantity -= given
            }
        }
        for line in lines {
            let condition = CardCondition.resolve(line.condition)
            let quote = condition == .nearMint ? line.card.priceMap[line.variant] : nil
            let keptMarket = Self.keptRawMarket(quote: quote, condition: condition, conditionMarket: line.market)
            lots.append(Lot(
                id: UUID(),
                collectionID: collectionID,
                cardID: line.card.id,
                name: line.card.name,
                setName: line.card.set.name,
                setID: line.card.set.id,
                number: line.card.number ?? "",
                printedTotal: line.card.set.printedTotal,
                rarity: line.card.rarity ?? "",
                imageSmall: line.card.images?.small ?? "",
                imageLarge: line.card.images?.large ?? line.card.images?.small ?? "",
                variant: line.variant,
                quantity: line.quantity,
                averageCost: line.unitCost,
                acquiredAt: acquiredAt,
                notes: "Trade",
                marketPrice: keptMarket,
                lowPrice: condition == .nearMint ? quote?.low : nil,
                midPrice: condition == .nearMint ? quote?.mid : nil,
                highPrice: condition == .nearMint ? quote?.high : nil,
                priceUpdatedAt: keptMarket == nil ? nil : .now,
                tcgplayerURL: line.card.tcgplayer?.url,
                cardmarketTrend: nil,
                priceOverride: nil,
                listPrice: nil,
                condition: line.condition
            ))
        }
        let copies = lines.reduce(0) { $0 + $1.quantity }
        let spent = lines.reduce(0.0) { $0 + $1.unitCost * Double($1.quantity) }
        let awayCopies = outgoing.reduce(0) { $0 + $1.quantity }
        let incomingNames = lines.map(\.card.name).joined(separator: ", ")
        logShow(
            kind: "trade",
            title: "Traded \(awayCopies) away for \(copies)",
            detail: "\(Int(percent.rounded()))% · away \(awayNames.joined(separator: ", ")) · in \(incomingNames)",
            collectionName: collectionName(for: collectionID),
            amount: awayProfit,
            date: acquiredAt
        )
        recordSnapshot()
        save()
        return "Traded away \(awayCopies) \(awayCopies == 1 ? "card" : "cards") for \(copies). New cards are in at \(Money.usd(spent))."
    }

    @discardableResult
    func sell(id: UUID, quantity: Int, unitPrice: Double, date: Date, notes: String) -> String? {
        guard quantity > 0, unitPrice >= 0, let index = lots.firstIndex(where: { $0.id == id }) else { return nil }
        let lot = lots[index]
        let soldQuantity = min(quantity, lot.quantity)
        guard soldQuantity > 0 else { return nil }
        let sale = SaleRecord(
            id: UUID(),
            lotID: lot.id,
            collectionID: lot.collectionID,
            collectionName: collectionName(for: lot.collectionID),
            cardID: lot.cardID,
            name: lot.name,
            setName: lot.setName,
            number: lot.number,
            printedTotal: lot.printedTotal,
            imageSmall: lot.imageSmall,
            variant: lot.variant,
            quantity: soldQuantity,
            unitCost: lot.averageCost,
            unitPrice: unitPrice,
            marketPrice: Self.keptSlabMarket(lot),
            soldAt: date,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            showID: activeShow?.id,
            condition: lot.condition,
            grade: lot.grade
        )
        sales.append(sale)
        if soldQuantity >= lot.quantity {
            lots.remove(at: index)
        } else {
            lots[index].quantity -= soldQuantity
        }
        recordSnapshot()
        save()
        return "Sold \(soldQuantity) × \(lot.name) for \(Money.usd(unitPrice * Double(soldQuantity)))"
    }

    @discardableResult
    func sellBundle(
        lines: [(id: UUID, quantity: Int, unitPrice: Double)],
        date: Date,
        notes: String
    ) -> String? {
        guard lines.count >= 2 else { return nil }
        guard lines.allSatisfy({ $0.quantity > 0 && $0.unitPrice >= 0 }) else { return nil }
        guard Set(lines.map(\.id)).count == lines.count else { return nil }
        for line in lines {
            guard let lot = lots.first(where: { $0.id == line.id }), line.quantity <= lot.quantity else { return nil }
        }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = trimmed.isEmpty ? "Bundle" : trimmed
        let showID = activeShow?.id
        var copies = 0
        var proceeds = 0.0
        for line in lines {
            guard let index = lots.firstIndex(where: { $0.id == line.id }) else { return nil }
            let lot = lots[index]
            let soldQuantity = line.quantity
            sales.append(SaleRecord(
                id: UUID(),
                lotID: lot.id,
                collectionID: lot.collectionID,
                collectionName: collectionName(for: lot.collectionID),
                cardID: lot.cardID,
                name: lot.name,
                setName: lot.setName,
                number: lot.number,
                printedTotal: lot.printedTotal,
                imageSmall: lot.imageSmall,
                variant: lot.variant,
                quantity: soldQuantity,
                unitCost: lot.averageCost,
                unitPrice: line.unitPrice,
                marketPrice: Self.keptSlabMarket(lot),
                soldAt: date,
                notes: note,
                showID: showID,
                condition: lot.condition,
                grade: lot.grade
            ))
            copies += soldQuantity
            proceeds += line.unitPrice * Double(soldQuantity)
            if soldQuantity >= lot.quantity {
                lots.remove(at: index)
            } else {
                lots[index].quantity -= soldQuantity
            }
        }
        recordSnapshot()
        save()
        return "Sold \(copies) copies as a bundle for \(Money.usd(proceeds))"
    }

    func removeCopies(id: UUID, quantity: Int) -> String? {
        guard quantity > 0, let index = lots.firstIndex(where: { $0.id == id }) else { return nil }
        let name = lots[index].name
        let removed = min(quantity, lots[index].quantity)
        if removed >= lots[index].quantity {
            lots.remove(at: index)
        } else {
            lots[index].quantity -= removed
        }
        recordSnapshot()
        save()
        return "Removed \(removed) × \(name) without a sale"
    }

    /// Removes whole lots without recording sales (lost, given away, or added by mistake).
    func removeLots(ids: Set<UUID>) -> String? {
        let units = lots.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.quantity }
        let count = lots.filter { ids.contains($0.id) }.count
        guard count > 0 else { return nil }
        lots.removeAll { ids.contains($0.id) }
        recordSnapshot()
        save()
        return "Removed \(units) \(units == 1 ? "card" : "cards") (\(count) \(count == 1 ? "lot" : "lots")) without a sale"
    }

    func undoSale(id: UUID) -> String? {
        guard let saleIndex = sales.firstIndex(where: { $0.id == id }) else { return nil }
        let sale = sales[saleIndex]
        let collectionID = resolvedCollectionID(sale.collectionID)
        let gradedMarket = SlabGrade.resolve(sale.grade) == .raw ? nil : sale.marketPrice
        let lot = Lot(
            id: UUID(),
            collectionID: collectionID,
            cardID: sale.cardID,
            name: sale.name,
            setName: sale.setName,
            setID: "",
            number: sale.number,
            printedTotal: sale.printedTotal,
            rarity: "",
            imageSmall: sale.imageSmall,
            imageLarge: sale.imageSmall,
            variant: sale.variant,
            quantity: sale.quantity,
            averageCost: sale.unitCost,
            acquiredAt: sale.soldAt,
            notes: "",
            marketPrice: gradedMarket,
            lowPrice: nil,
            midPrice: nil,
            highPrice: nil,
            priceUpdatedAt: gradedMarket == nil ? nil : .now,
            tcgplayerURL: nil,
            cardmarketTrend: nil,
            priceOverride: gradedMarket,
            condition: sale.condition,
            grade: sale.grade
        )
        lots.append(lot)
        sales.remove(at: saleIndex)
        recordSnapshot()
        save()
        return "Returned \(sale.quantity) × \(sale.name) to inventory"
    }

    func move(id: UUID, to collectionID: UUID) {
        guard collections.contains(where: { $0.id == collectionID }),
              let index = lots.firstIndex(where: { $0.id == id }) else { return }
        lots[index].collectionID = collectionID
        save()
    }

    func setCost(id: UUID, cost: Double) {
        guard cost >= 0, let index = lots.firstIndex(where: { $0.id == id }) else { return }
        guard abs(lots[index].averageCost - cost) > 0.0001 else { return }
        lots[index].averageCost = cost
        save()
        scheduleSnapshot()
    }

    func setOverride(id: UUID, price: Double?) {
        guard let index = lots.firstIndex(where: { $0.id == id }) else { return }
        if let price, price < 0 { return }
        lots[index].priceOverride = price
        save()
        scheduleSnapshot()
    }

    func setGrade(id: UUID, grade: SlabGrade) {
        guard let index = lots.firstIndex(where: { $0.id == id }) else { return }
        let stored = grade.stored
        guard lots[index].grade != stored else { return }
        let previous = SlabGrade.resolve(lots[index].grade)
        lots[index].grade = stored
        if grade == .raw {
            lots[index].priceOverride = nil
            lots[index].marketPrice = nil
            lots[index].lowPrice = nil
            lots[index].midPrice = nil
            lots[index].highPrice = nil
            lots[index].priceUpdatedAt = nil
        } else {
            if previous == .raw || lots[index].priceOverride == nil {
                lots[index].priceOverride = nil
                lots[index].marketPrice = nil
                lots[index].lowPrice = nil
                lots[index].midPrice = nil
                lots[index].highPrice = nil
                lots[index].priceUpdatedAt = nil
            }
        }
        save()
        scheduleSnapshot()
    }

    func setManualMarket(id: UUID, price: Double) {
        guard price > 0, let index = lots.firstIndex(where: { $0.id == id }) else { return }
        let sameOverride = lots[index].priceOverride.map { abs($0 - price) < 0.0001 } ?? false
        let sameMarket = lots[index].marketPrice.map { abs($0 - price) < 0.0001 } ?? false
        guard !(sameOverride && sameMarket) else { return }
        lots[index].priceOverride = price
        lots[index].marketPrice = price
        lots[index].lowPrice = nil
        lots[index].midPrice = nil
        lots[index].highPrice = nil
        lots[index].priceUpdatedAt = .now
        save()
        scheduleSnapshot()
    }

    func setCondition(id: UUID, condition: CardCondition) {
        guard let index = lots.firstIndex(where: { $0.id == id }) else { return }
        guard SlabGrade.resolve(lots[index].grade) == .raw else { return }
        let stored = condition.stored
        guard lots[index].condition != stored else { return }
        if stored == nil {
            clearedConditions.insert(id)
            lastPlayedConditions.removeValue(forKey: id)
        } else {
            clearedConditions.remove(id)
            lastPlayedConditions[id] = stored
        }
        var updated = lots[index]
        updated.condition = stored
        updated.marketPrice = nil
        updated.lowPrice = nil
        updated.midPrice = nil
        updated.highPrice = nil
        updated.priceUpdatedAt = nil
        lots[index] = updated
        save()
        scheduleSnapshot()
    }

    func storeMarkets(_ updates: [(id: UUID, market: Double, low: Double?, mid: Double?, high: Double?, url: String?)]) {
        var changed = false
        for update in updates {
            guard update.market > 0, let index = lots.firstIndex(where: { $0.id == update.id }) else { continue }
            guard SlabGrade.resolve(lots[index].grade) == .raw else { continue }
            let current = lots[index]
            let sameMarket = current.marketPrice.map { abs($0 - update.market) < 0.0001 } ?? false
            let sameLow = current.lowPrice == update.low
            let sameMid = current.midPrice == update.mid
            let sameHigh = current.highPrice == update.high
            let sameURL = current.tcgplayerURL == update.url || update.url == nil
            if sameMarket && sameLow && sameMid && sameHigh && sameURL { continue }
            lots[index].marketPrice = update.market
            lots[index].lowPrice = update.low
            lots[index].midPrice = update.mid
            lots[index].highPrice = update.high
            if let url = update.url { lots[index].tcgplayerURL = url }
            lots[index].priceUpdatedAt = .now
            changed = true
        }
        if changed { save() }
    }

    /// Near Mint keeps the TCGPlayer market. Any other condition keeps that condition's own price.
    private static func keptRawMarket(quote: TCGPrice?, condition: CardCondition, conditionMarket: Double?) -> Double? {
        if condition != .nearMint {
            guard let conditionMarket, conditionMarket > 0 else { return nil }
            return conditionMarket
        }
        guard let market = quote?.market ?? quote?.best, market > 0 else { return nil }
        return market
    }

    private static func keptSlabMarket(_ lot: Lot) -> Double? {
        guard SlabGrade.resolve(lot.grade) != .raw else { return nil }
        let market = lot.priceOverride ?? lot.marketPrice
        guard let market, market > 0 else { return nil }
        return market
    }

    func setListPrice(id: UUID, price: Double?) {
        guard let index = lots.firstIndex(where: { $0.id == id }) else { return }
        if let price {
            guard price >= 0, lots[index].listPrice != price else { return }
            lots[index].listPrice = price
        } else {
            guard lots[index].listPrice != nil else { return }
            lots[index].listPrice = nil
        }
        save()
    }

    func setPhotos(id: UUID, photos: [String]) {
        guard let index = lots.firstIndex(where: { $0.id == id }) else { return }
        let value: [String]? = photos.isEmpty ? nil : photos
        guard lots[index].photos != value else { return }
        lots[index].photos = value
        save()
    }

    func updateNotes(id: UUID, notes: String) {
        guard let index = lots.firstIndex(where: { $0.id == id }) else { return }
        guard lots[index].notes != notes else { return }
        lots[index].notes = notes
        save()
    }

    func captureSnapshot() {
        let before = snapshots
        recordSnapshot()
        if snapshots != before {
            save()
        }
    }

    private func scheduleSnapshot() {
        snapshotTask?.cancel()
        snapshotTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            captureSnapshot()
        }
    }

    func recordSnapshot() {
        guard !lots.isEmpty || !sales.isEmpty || !snapshots.isEmpty else { return }
        let current = totals
        let now = Date()
        let calendar = Calendar.current
        if let index = snapshots.lastIndex(where: { calendar.isDate($0.date, inSameDayAs: now) }) {
            let last = snapshots[index]
            let unchanged = abs(last.marketValue - current.marketValue) < 0.009
                && abs(last.costBasis - current.costBasis) < 0.009
                && last.units == current.units
                && abs(last.realizedProfit - current.realized) < 0.009
            guard !unchanged else { return }
            let id = last.id
            snapshots[index] = PortfolioSnapshot(
                id: id,
                date: now,
                marketValue: current.marketValue,
                costBasis: current.costBasis,
                units: current.units,
                realizedProfit: current.realized
            )
            snapshots.removeAll { calendar.isDate($0.date, inSameDayAs: now) && $0.id != id }
            return
        }
        snapshots.append(
            PortfolioSnapshot(
                id: UUID(),
                date: now,
                marketValue: current.marketValue,
                costBasis: current.costBasis,
                units: current.units,
                realizedProfit: current.realized
            )
        )
    }

    private func logShow(kind: String, title: String, detail: String, collectionName: String, amount: Double, date: Date) {
        guard let showID = activeShow?.id else { return }
        events.append(ShowEvent(
            id: UUID(),
            showID: showID,
            kind: kind,
            date: date,
            title: title,
            detail: detail,
            collectionName: collectionName,
            amount: amount
        ))
    }

    private func resolvedCollectionID(_ id: UUID?) -> UUID {
        if let id, collections.contains(where: { $0.id == id }) {
            return id
        }
        return collections.sorted { $0.sortIndex < $1.sortIndex }.first?.id ?? UUID()
    }

    private func stripSaleQuotes() {
        var changed = !pricePoints.isEmpty
        pricePoints = []
        for index in sales.indices where sales[index].marketPrice != nil && SlabGrade.resolve(sales[index].grade) == .raw {
            sales[index].marketPrice = nil
            changed = true
        }
        if changed {
            save()
        }
    }

    private func seedIfNeeded() {
        guard collections.isEmpty else { return }
        if TrackerStore.usesPickedLocation {
            if FileManager.default.fileExists(atPath: fileURL.path) { return }
            return
        }
        collections = [CardCollection(id: UUID(), name: "Main", createdAt: .now, sortIndex: 0)]
        save()
    }

    private func load() {
        try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try readLibraryData()
            let document = try decoder.decode(LibraryDocument.self, from: data)
            collections = document.collections
            lots = document.lots
            sales = document.sales
            snapshots = document.snapshots
            pricePoints = document.pricePoints
            shows = document.shows
            events = document.events
            rememberPlayedConditions()
        } catch {
            let backup = fileURL.deletingPathExtension().appendingPathExtension("bad.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            loadError = "The saved library could not be read. A backup is next to the original file, and a new library was started."
        }
    }

    private func readLibraryData() throws -> Data {
        var data: Data?
        var coordError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: fileURL, options: [], error: &coordError) { url in
            do {
                data = try Data(contentsOf: url)
            } catch {
                readError = error
            }
        }
        if let coordError { throw coordError }
        if let readError { throw readError }
        guard let data else { throw CocoaError(.fileReadUnknown) }
        return data
    }

    private func restorePlayedConditions() {
        for index in lots.indices {
            let id = lots[index].id
            guard lots[index].condition == nil,
                  !clearedConditions.contains(id),
                  let kept = lastPlayedConditions[id] else { continue }
            lots[index].condition = kept
        }
    }

    private func rememberPlayedConditions() {
        for lot in lots {
            if let condition = lot.condition, CardCondition.resolve(condition) != .nearMint {
                lastPlayedConditions[lot.id] = condition
            } else if clearedConditions.contains(lot.id) {
                lastPlayedConditions.removeValue(forKey: lot.id)
            }
        }
    }

    // MARK: Sync

    /// Merges records that arrived from the sync server. Records are matched by id, so
    /// anything this device hasn't touched stays exactly as it is.
    func applySync(_ change: SyncChange, replacingBlankStart: Bool) {
        guard !change.isEmpty else { return }
        if replacingBlankStart, !change.collections.isEmpty,
           lots.isEmpty, sales.isEmpty, shows.isEmpty, collections.count == 1 {
            // A fresh device made its own empty "Main". Use the synced collections instead.
            collections = []
        }
        collections = Self.merged(collections, change.collections, removing: change.removed(.collection))
        lots = Self.merged(lots, change.lots, removing: change.removed(.lot))
        sales = Self.merged(sales, change.sales, removing: change.removed(.sale))
        snapshots = Self.merged(snapshots, change.snapshots, removing: change.removed(.snapshot))
            .sorted { $0.date < $1.date }
        shows = Self.merged(shows, change.shows, removing: change.removed(.show), newFirst: true)
        events = Self.merged(events, change.events, removing: change.removed(.event))
        for lot in change.lots where lot.condition == nil {
            lastPlayedConditions.removeValue(forKey: lot.id)
        }
        if collections.isEmpty {
            collections = [CardCollection(id: UUID(), name: "Main", createdAt: .now, sortIndex: 0)]
        }
        applyingSync = true
        save()
        applyingSync = false
    }

    private static func merged<T: Identifiable>(
        _ current: [T],
        _ incoming: [T],
        removing: Set<UUID>,
        newFirst: Bool = false
    ) -> [T] where T.ID == UUID {
        guard !incoming.isEmpty || !removing.isEmpty else { return current }
        var result = removing.isEmpty ? current : current.filter { !removing.contains($0.id) }
        var position: [UUID: Int] = [:]
        for (index, item) in result.enumerated() {
            position[item.id] = index
        }
        var added: [T] = []
        var addedIndex: [UUID: Int] = [:]
        for item in incoming where !removing.contains(item.id) {
            if let index = position[item.id] {
                result[index] = item
            } else if let index = addedIndex[item.id] {
                added[index] = item
            } else {
                addedIndex[item.id] = added.count
                added.append(item)
            }
        }
        return newFirst ? added.reversed() + result : result + added
    }

    private func save() {
        restorePlayedConditions()
        let document = LibraryDocument(
            version: 1,
            collections: collections,
            lots: lots,
            sales: sales,
            snapshots: snapshots,
            pricePoints: pricePoints,
            shows: shows,
            events: events
        )
        do {
            let data = try encoder.encode(document)
            try writeLibraryData(data)
            rememberPlayedConditions()
            saveError = nil
            if !applyingSync { onSaved?() }
        } catch {
            saveError = "Could not save the library. \(error.localizedDescription)"
        }
    }

    private func writeLibraryData(_ data: Data) throws {
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordError) { url in
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }

    private static func makeURL() -> URL {
        TrackerStore.libraryURL()
    }
}
