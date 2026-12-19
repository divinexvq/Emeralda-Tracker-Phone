import Foundation

struct PortfolioTotals: Equatable {
    var units: Int = 0
    var lots: Int = 0
    var costBasis: Double = 0
    var pricedCost: Double = 0
    var marketValue: Double = 0
    var unpricedUnits: Int = 0
    var unrealized: Double = 0
    var soldUnits: Int = 0
    var revenue: Double = 0
    var realized: Double = 0

    var unrealizedRatio: Double? {
        guard pricedCost > 0.009 else { return nil }
        return unrealized / pricedCost
    }

    var averageSale: Double? {
        guard soldUnits > 0 else { return nil }
        return revenue / Double(soldUnits)
    }
}

struct GrowthSummary: Equatable {
    var deltaValue: Double
    var deltaUnits: Int
    var percent: Double?
    var hasHistory: Bool
}

struct ChartDay: Identifiable, Equatable {
    var date: Date
    var marketValue: Double
    var costBasis: Double
    var units: Int

    var id: Date { date }
}

struct CollectionBreakdown: Identifiable, Equatable {
    var id: UUID
    var name: String
    var units: Int
    var value: Double
    var cost: Double
}

enum PortfolioMath {
    static func unitMarket(_ lot: Lot, quote: TCGPrice? = nil) -> Double? {
        if let override = lot.priceOverride { return override }
        return quote?.best
    }

    static func usesCostFallback(_ lot: Lot, quote: TCGPrice? = nil) -> Bool {
        unitMarket(lot, quote: quote) == nil
    }

    static func unitValue(_ lot: Lot, quote: TCGPrice? = nil) -> Double {
        unitMarket(lot, quote: quote) ?? lot.averageCost
    }

    static func value(_ lot: Lot, quote: TCGPrice? = nil) -> Double {
        unitValue(lot, quote: quote) * Double(lot.quantity)
    }

    static func gainAmount(_ lot: Lot, quote: TCGPrice? = nil) -> Double? {
        guard let market = unitMarket(lot, quote: quote) else { return nil }
        return (market - lot.averageCost) * Double(lot.quantity)
    }

    static func gainRatio(_ lot: Lot, quote: TCGPrice? = nil) -> Double? {
        guard lot.averageCost > 0.009, let market = unitMarket(lot, quote: quote) else { return nil }
        return (market - lot.averageCost) / lot.averageCost
    }

    static func totals(lots: [Lot], sales: [SaleRecord], quote: (Lot) -> TCGPrice? = { _ in nil }) -> PortfolioTotals {
        var totals = PortfolioTotals()
        totals.lots = lots.count
        for lot in lots {
            let units = lot.quantity
            let cost = lot.averageCost * Double(units)
            totals.units += units
            totals.costBasis += cost
            if let market = unitMarket(lot, quote: quote(lot)) {
                totals.pricedCost += cost
                totals.marketValue += market * Double(units)
                totals.unrealized += (market - lot.averageCost) * Double(units)
            } else {
                totals.unpricedUnits += units
                totals.marketValue += cost
            }
        }
        for sale in sales {
            totals.soldUnits += sale.quantity
            totals.revenue += sale.revenue
            totals.realized += sale.profit
        }
        return totals
    }

    static func sorted(_ lots: [Lot], by sort: InventorySort, quote: (Lot) -> TCGPrice? = { _ in nil }) -> [Lot] {
        lots.sorted { lhs, rhs in
            switch sort {
            case .value:
                let left = value(lhs, quote: quote(lhs))
                let right = value(rhs, quote: quote(rhs))
                if left != right { return left > right }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .gain:
                let left = gainRatio(lhs, quote: quote(lhs)) ?? -10_000
                let right = gainRatio(rhs, quote: quote(rhs)) ?? -10_000
                if left != right { return left > right }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .name:
                let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.acquiredAt > rhs.acquiredAt
            case .quantity:
                if lhs.quantity != rhs.quantity { return lhs.quantity > rhs.quantity }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .recent:
                if lhs.acquiredAt != rhs.acquiredAt { return lhs.acquiredAt > rhs.acquiredAt }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    static func dailySeries(_ snapshots: [PortfolioSnapshot], in range: ChartRange, now: Date = .now) -> [ChartDay] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -(range.days - 1), to: today) else { return [] }
        let ordered = snapshots.sorted { $0.date < $1.date }
        guard let first = ordered.first else { return [] }
        let prior = ordered.last { $0.date < windowStart }
        let start = prior == nil ? max(windowStart, calendar.startOfDay(for: first.date)) : windowStart
        var carried = prior
        var days: [ChartDay] = []
        var cursor = start
        while cursor <= today {
            let next = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor
            if let latest = ordered.last(where: { $0.date >= cursor && $0.date < next }) {
                carried = latest
            }
            if let carried {
                days.append(ChartDay(date: cursor, marketValue: carried.marketValue, costBasis: carried.costBasis, units: carried.units))
            }
            cursor = next
        }
        return days
    }

    static func growth(of days: [ChartDay]) -> GrowthSummary {
        guard let first = days.first, let last = days.last, days.count >= 2 else {
            return GrowthSummary(deltaValue: 0, deltaUnits: 0, percent: nil, hasHistory: false)
        }
        let delta = last.marketValue - first.marketValue
        let percent = first.marketValue > 0.009 ? delta / first.marketValue : nil
        return GrowthSummary(
            deltaValue: delta,
            deltaUnits: last.units - first.units,
            percent: percent,
            hasHistory: true
        )
    }

    static func growth(of snapshots: [PortfolioSnapshot]) -> GrowthSummary {
        guard let first = snapshots.first, let last = snapshots.last, snapshots.count >= 2 else {
            return GrowthSummary(deltaValue: 0, deltaUnits: 0, percent: nil, hasHistory: false)
        }
        let delta = last.marketValue - first.marketValue
        let percent = first.marketValue > 0.009 ? delta / first.marketValue : nil
        return GrowthSummary(
            deltaValue: delta,
            deltaUnits: last.units - first.units,
            percent: percent,
            hasHistory: true
        )
    }

    static func breakdown(collections: [CardCollection], lots: [Lot], quote: (Lot) -> TCGPrice? = { _ in nil }) -> [CollectionBreakdown] {
        collections
            .sorted { $0.sortIndex < $1.sortIndex }
            .map { collection in
                let rows = lots.filter { $0.collectionID == collection.id }
                return CollectionBreakdown(
                    id: collection.id,
                    name: collection.name,
                    units: rows.reduce(0) { $0 + $1.quantity },
                    value: rows.reduce(0) { $0 + value($1, quote: quote($1)) },
                    cost: rows.reduce(0) { $0 + $1.averageCost * Double($1.quantity) }
                )
            }
    }
}
