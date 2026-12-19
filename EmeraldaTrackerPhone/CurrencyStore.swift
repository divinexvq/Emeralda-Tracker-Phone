import SwiftUI

struct CurrencyChoice: Identifiable, Hashable {
    var code: String
    var name: String
    var id: String { code }
}

@MainActor
@Observable
final class CurrencyStore {
    static let shared = CurrencyStore()

    static let choices: [CurrencyChoice] = [
        CurrencyChoice(code: "USD", name: "US Dollar"),
        CurrencyChoice(code: "AUD", name: "Australian Dollar"),
        CurrencyChoice(code: "EUR", name: "Euro"),
        CurrencyChoice(code: "GBP", name: "British Pound"),
        CurrencyChoice(code: "CAD", name: "Canadian Dollar"),
        CurrencyChoice(code: "NZD", name: "New Zealand Dollar"),
        CurrencyChoice(code: "JPY", name: "Japanese Yen"),
        CurrencyChoice(code: "SGD", name: "Singapore Dollar"),
        CurrencyChoice(code: "CHF", name: "Swiss Franc")
    ]

    var code: String {
        didSet {
            guard code != oldValue else { return }
            if !Self.choices.contains(where: { $0.code == code }) {
                code = oldValue
                return
            }
            defaults.set(code, forKey: Keys.code)
        }
    }

    private(set) var rates: [String: Double]
    private(set) var rateDate = ""
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let code = "PokemonTracker.currency"
        static let rates = "PokemonTracker.fxRates"
        static let rateDate = "PokemonTracker.fxDate"
    }

    var displayCode: String {
        if code == "USD" || rates[code] != nil { return code }
        return "USD"
    }

    var warning: String? {
        guard code != "USD", rates[code] == nil else { return nil }
        return "Exchange rates haven't loaded. Amounts are still in USD."
    }

    private init() {
        let saved = defaults.string(forKey: Keys.code) ?? "USD"
        code = Self.choices.contains(where: { $0.code == saved }) ? saved : "USD"
        if let data = defaults.data(forKey: Keys.rates),
           let stored = try? JSONDecoder().decode([String: Double].self, from: data) {
            rates = stored
        } else {
            rates = ["USD": 1]
        }
        rates["USD"] = 1
        rateDate = defaults.string(forKey: Keys.rateDate) ?? ""
    }

    func format(_ usd: Double, signed: Bool = false) -> String {
        let code = displayCode
        let amount = fromUSD(usd, code: code)
        if !signed {
            return amount.formatted(.currency(code: code))
        }
        let body = abs(amount).formatted(.currency(code: code))
        if usd > 0.004 { return "+" + body }
        if usd < -0.004 { return "−" + body }
        return body
    }

    func fromUSD(_ usd: Double, code requested: String? = nil) -> Double {
        usd * rate(for: requested ?? displayCode)
    }

    func toUSD(_ amount: Double, code requested: String? = nil) -> Double {
        let multiplier = rate(for: requested ?? displayCode)
        guard multiplier > 0 else { return amount }
        return amount / multiplier
    }

    func convert(_ amount: Double, from source: String, to destination: String) -> Double {
        fromUSD(toUSD(amount, code: source), code: destination)
    }

    func refresh() async {
        let targets = Self.choices.map(\.code).filter { $0 != "USD" }
        var components = URLComponents(string: "https://api.frankfurter.app/latest")
        components?.queryItems = [
            URLQueryItem(name: "from", value: "USD"),
            URLQueryItem(name: "to", value: targets.joined(separator: ","))
        ]
        guard let url = components?.url else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            let payload = try JSONDecoder().decode(FrankfurterResponse.self, from: data)
            var next = payload.rates
            next["USD"] = 1
            rates = next
            rateDate = payload.date
            if let encoded = try? JSONEncoder().encode(next) {
                defaults.set(encoded, forKey: Keys.rates)
            }
            defaults.set(payload.date, forKey: Keys.rateDate)
        } catch {
            return
        }
    }

    private func rate(for code: String) -> Double {
        if code == "USD" { return 1 }
        return rates[code] ?? 1
    }
}

struct CurrencyAmountField: View {
    var title: String
    @Binding var usd: Double
    var plain = false
    var alignment: TextAlignment = .leading

    @State private var display = 0.0
    @State private var activeCode = "USD"
    @State private var ignoreUntil = Date.distantPast

    var body: some View {
        let store = CurrencyStore.shared
        let code = store.displayCode
        field(code: code)
            .id(code)
            .onAppear {
                activeCode = code
                display = store.fromUSD(usd, code: code)
            }
            .onChange(of: code) { _, newCode in
                ignoreUntil = Date().addingTimeInterval(0.5)
                display = store.convert(display, from: activeCode, to: newCode)
                activeCode = newCode
            }
            .onChange(of: display) { _, newValue in
                guard Date() > ignoreUntil else { return }
                let next = store.toUSD(newValue, code: activeCode)
                guard abs(next - usd) > 0.0005 else { return }
                usd = next
            }
            .onChange(of: usd) { _, newValue in
                let shown = store.fromUSD(newValue, code: activeCode)
                guard abs(shown - display) > 0.0005 else { return }
                ignoreUntil = Date().addingTimeInterval(0.5)
                display = shown
            }
    }

    @ViewBuilder
    private func field(code: String) -> some View {
        if plain {
            TextField(title, value: $display, format: .currency(code: code))
                .textFieldStyle(.plain)
                .multilineTextAlignment(alignment)
        } else {
            TextField(title, value: $display, format: .currency(code: code))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(alignment)
        }
    }
}

private struct FrankfurterResponse: Decodable {
    var date: String
    var rates: [String: Double]
}
