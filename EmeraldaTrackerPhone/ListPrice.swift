import Foundation
import Observation

enum ListPrice {
    /// Rounds a price that is already in the currency on screen.
    /// At $5 and under, step up to $1, $1.50, $2.50, $3.50, $4.50, or $5.
    /// Over $5 and up to $50, nearest dollar. Over $50, nearest $5.
    static func roundList(_ amount: Double) -> Double {
        guard amount > 0 else { return 0 }
        if amount <= 5 {
            if amount < 0.5 { return 1 }
            if amount <= 1 { return 1.5 }
            if amount <= 2 { return 2.5 }
            if amount <= 3 { return 3.5 }
            if amount <= 4 { return 4.5 }
            return 5
        }
        if amount > 50 {
            return (amount / 5).rounded() * 5
        }
        return amount.rounded()
    }

    static func suggestion(market: Double?, markupPercent: Double) -> Double? {
        guard let market, market > 0 else { return nil }
        let percent = min(max(markupPercent, -50), 300)
        let rounded = roundList(market * (1 + percent / 100))
        return rounded > 0 ? rounded : nil
    }

    static func asking(listPrice: Double?, market: Double?, markupPercent: Double) -> Double? {
        if let listPrice, listPrice >= 0 { return roundList(listPrice) }
        return suggestion(market: market, markupPercent: markupPercent)
    }

    /// List price in the currency the user is viewing, rounded for that currency.
    @MainActor
    static func displayAmount(listPriceUSD: Double?, marketUSD: Double?, markupPercent: Double) -> Double? {
        let store = CurrencyStore.shared
        if let listPriceUSD, listPriceUSD >= 0 {
            return roundList(store.fromUSD(listPriceUSD))
        }
        guard let marketUSD else { return nil }
        return suggestion(market: store.fromUSD(marketUSD), markupPercent: markupPercent)
    }

    /// USD amount that displays as the rounded list price.
    @MainActor
    static func storedUSD(listPriceUSD: Double?, marketUSD: Double?, markupPercent: Double) -> Double? {
        guard let display = displayAmount(listPriceUSD: listPriceUSD, marketUSD: marketUSD, markupPercent: markupPercent) else {
            return nil
        }
        return CurrencyStore.shared.toUSD(display)
    }

    @MainActor
    static func format(_ displayAmount: Double) -> String {
        let cents = Int((displayAmount * 100).rounded())
        let digits = cents % 100 == 0 ? 0 : 2
        return displayAmount.formatted(.currency(code: CurrencyStore.shared.displayCode).precision(.fractionLength(digits)))
    }
}

@MainActor
@Observable
final class ListSettings {
    static let shared = ListSettings()

    private let key = "PokemonTracker.listMarkup"
    var markupPercent: Double

    private init() {
        if let stored = UserDefaults.standard.object(forKey: key) as? Double {
            markupPercent = min(max(stored, -50), 300)
        } else {
            markupPercent = 10
        }
    }

    func setMarkup(_ value: Double) {
        let clamped = min(max(value, -50), 300)
        guard abs(clamped - markupPercent) > 0.01 else { return }
        markupPercent = clamped
        UserDefaults.standard.set(clamped, forKey: key)
    }
}
