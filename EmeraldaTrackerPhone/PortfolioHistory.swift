import Foundation

/// How the portfolio line treats cards bought partway through the range.
enum CurveMode: String, CaseIterable, Identifiable {
    /// Each card counts from the day it was added, like Collectr.
    case sinceAdded
    /// Everything on hand today, priced back through the whole range: pure market movement.
    case marketMoves

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sinceAdded: "Since added"
        case .marketMoves: "Market moves"
        }
    }
}

struct Mover: Identifiable, Equatable {
    var lot: Lot
    var startPrice: Double
    var nowPrice: Double

    var id: UUID { lot.id }
    var change: Double { (nowPrice - startPrice) * Double(lot.quantity) }
    var unitChange: Double { nowPrice - startPrice }
    var ratio: Double? { startPrice > 0.009 ? (nowPrice - startPrice) / startPrice : nil }
}

/// Rebuilds portfolio value over time from TCGplayer price history, so the chart has a real
/// line from day one instead of starting flat when the app was installed.
@MainActor
enum PortfolioHistory {
    static func historyRange(for range: ChartRange) -> HistoryRange {
        switch range {
        case .d7, .d30: .month
        case .d90: .quarter
        case .d180: .semiAnnual
        case .d365, .all: .annual
        }
    }

    /// Lots whose value can be traced back: raw cards on TCGplayer without a hand-typed price.
    static func traceable(_ lot: Lot) -> Bool {
        SlabGrade.resolve(lot.grade) == .raw && lot.priceOverride == nil && Int(lot.cardID) != nil
    }

    static func series(for lot: Lot, in history: CardHistory?, japanese: Bool?) -> HistorySeries? {
        guard traceable(lot), let history else { return nil }
        return history.best(
            variantKey: lot.variant,
            condition: CardCondition.resolve(lot.condition).rawValue,
            japanese: japanese
        )
    }

    static func windowStart(_ range: ChartRange, now: Date = .now) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let days = range == .all ? 365 : range.days
        return calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
    }

    /// Returns nil when no card has history yet; the caller falls back to saved snapshots.
    static func curve(
        lots: [Lot],
        range: ChartRange,
        mode: CurveMode,
        history: (String) -> CardHistory?,
        japanese: (Lot) -> Bool?,
        unitValueNow: (Lot) -> Double,
        snapshots: [PortfolioSnapshot],
        now: Date = .now
    ) -> [ChartDay]? {
        guard !lots.isEmpty else { return nil }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = windowStart(range, now: now)

        let traced: [(lot: Lot, series: HistorySeries?)] = lots.map { lot in
            (lot, series(for: lot, in: history(lot.cardID), japanese: japanese(lot)))
        }
        guard traced.contains(where: { $0.series != nil }) else { return nil }

        var dates = Set<Date>()
        for entry in traced {
            for point in entry.series?.points ?? [] {
                let day = calendar.startOfDay(for: point.date)
                if day >= start && day < today { dates.insert(day) }
            }
        }
        dates.insert(start)
        if mode == .sinceAdded {
            for lot in lots {
                let added = calendar.startOfDay(for: lot.acquiredAt)
                if added > start && added < today { dates.insert(added) }
            }
        }
        var ordered = dates.sorted()
        if range == .d7 {
            ordered = ordered.filter { $0 >= start }
        }

        var days: [ChartDay] = []
        for day in ordered {
            var value = 0.0
            var cost = 0.0
            var units = 0
            for entry in traced {
                let lot = entry.lot
                if mode == .sinceAdded && calendar.startOfDay(for: lot.acquiredAt) > day { continue }
                let unit = entry.series?.price(on: day) ?? unitValueNow(lot)
                value += unit * Double(lot.quantity)
                cost += lot.averageCost * Double(lot.quantity)
                units += lot.quantity
            }
            days.append(ChartDay(date: day, marketValue: value, costBasis: cost, units: units))
        }

        var nowValue = 0.0
        var nowCost = 0.0
        var nowUnits = 0
        for lot in lots {
            nowValue += unitValueNow(lot) * Double(lot.quantity)
            nowCost += lot.averageCost * Double(lot.quantity)
            nowUnits += lot.quantity
        }
        days.append(ChartDay(date: now, marketValue: nowValue, costBasis: nowCost, units: nowUnits))

        if range == .all {
            let older = PortfolioMath.dailySeries(snapshots, in: .all, now: now).filter { $0.date < start }
            if !older.isEmpty {
                days = older + days
            }
        }
        if mode == .sinceAdded {
            // Drop the empty run before the first card was added.
            if let firstHeld = days.firstIndex(where: { $0.units > 0 }), firstHeld > 0 {
                days.removeFirst(firstHeld)
            }
            // Everything was added today: show how today's cards moved instead of a flat dot.
            if days.count < 3 {
                return curve(
                    lots: lots,
                    range: range,
                    mode: .marketMoves,
                    history: history,
                    japanese: japanese,
                    unitValueNow: unitValueNow,
                    snapshots: snapshots,
                    now: now
                )
            }
        }
        return days.count >= 2 ? days : nil
    }

    static func movers(
        lots: [Lot],
        range: ChartRange,
        history: (String) -> CardHistory?,
        japanese: (Lot) -> Bool?,
        unitMarketNow: (Lot) -> Double?
    ) -> [Mover] {
        let start = windowStart(range)
        return lots.compactMap { lot in
            guard let series = series(for: lot, in: history(lot.cardID), japanese: japanese(lot)),
                  let then = series.price(on: start),
                  let now = unitMarketNow(lot), now > 0 else { return nil }
            return Mover(lot: lot, startPrice: then, nowPrice: now)
        }
    }

    /// Recent prices for one lot, for the small sparkline in Inventory.
    static func sparkline(for lot: Lot, history: CardHistory?, japanese: Bool?) -> [Double] {
        guard let series = series(for: lot, in: history, japanese: japanese) else { return [] }
        return series.points.map(\.market)
    }
}
