import Foundation

enum CardCondition: String, CaseIterable, Identifiable, Hashable, Codable {
    case nearMint = "Near Mint"
    case lightlyPlayed = "Lightly Played"
    case moderatelyPlayed = "Moderately Played"
    case heavilyPlayed = "Heavily Played"
    case damaged = "Damaged"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .nearMint: "NM"
        case .lightlyPlayed: "LP"
        case .moderatelyPlayed: "MP"
        case .heavilyPlayed: "HP"
        case .damaged: "DMG"
        }
    }

    static func resolve(_ raw: String?) -> CardCondition {
        guard let raw else { return .nearMint }
        if let match = CardCondition(rawValue: raw) { return match }
        switch raw.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ") {
        case "nm", "near mint", "nearmint": return .nearMint
        case "lp", "lightly played", "lightlyplayed": return .lightlyPlayed
        case "mp", "moderately played", "moderatelyplayed": return .moderatelyPlayed
        case "hp", "heavily played", "heavilyplayed": return .heavilyPlayed
        case "dmg", "damaged": return .damaged
        default: return .nearMint
        }
    }

    var stored: String? {
        self == .nearMint ? nil : rawValue
    }
}

enum ConditionPrice {
    static func value(nmMarket: Double?, condition: CardCondition, listing: Double?) -> Double? {
        if condition == .nearMint { return nmMarket }
        if let listing, listing > 0 { return listing }
        return nmMarket
    }
}

enum SlabGrade: String, CaseIterable, Identifiable {
    case raw = "Raw"
    case psa10 = "PSA 10"
    case psa9 = "PSA 9"
    case psa8 = "PSA 8"
    case psa7 = "PSA 7"
    case psa6 = "PSA 6"
    case psa5 = "PSA 5"
    case psa4 = "PSA 4"
    case psa3 = "PSA 3"
    case psa2 = "PSA 2"
    case psa1 = "PSA 1"

    var id: String { rawValue }

    var stored: String? { self == .raw ? nil : rawValue }

    var slabResource: String? {
        guard self != .raw else { return nil }
        return rawValue.replacingOccurrences(of: " ", with: "") + "Slab"
    }

    static func resolve(_ raw: String?) -> SlabGrade {
        guard let raw, let match = SlabGrade(rawValue: raw) else { return .raw }
        return match
    }
}

struct CardCollection: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var createdAt: Date
    var sortIndex: Int
}

struct Lot: Codable, Identifiable, Hashable {
    var id: UUID
    var collectionID: UUID
    var cardID: String
    var name: String
    var setName: String
    var setID: String
    var number: String
    var printedTotal: Int?
    var rarity: String
    var imageSmall: String
    var imageLarge: String
    var variant: String
    var quantity: Int
    var averageCost: Double
    var acquiredAt: Date
    var notes: String
    var marketPrice: Double?
    var lowPrice: Double?
    var midPrice: Double?
    var highPrice: Double?
    var priceUpdatedAt: Date?
    var tcgplayerURL: String?
    var cardmarketTrend: Double?
    var priceOverride: Double?
    var listPrice: Double?
    var condition: String?
    var grade: String? = nil
    /// Hosted photo URLs (eBay listing photos), shared between devices.
    var photos: [String]? = nil
    /// When it went up on eBay (set in the Windows app); unlisted without one.
    var listedAt: Date? = nil

    var numberLabel: String {
        if let printedTotal, printedTotal > 0 {
            return "\(number)/\(printedTotal)"
        }
        return "#\(number)"
    }
}

struct SaleRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var lotID: UUID?
    var collectionID: UUID?
    var collectionName: String
    var cardID: String
    var name: String
    var setName: String
    var number: String
    var printedTotal: Int?
    var imageSmall: String
    var variant: String
    var quantity: Int
    var unitCost: Double
    var unitPrice: Double
    var marketPrice: Double?
    var soldAt: Date
    var notes: String
    var showID: UUID?
    var condition: String? = nil
    var grade: String? = nil

    var revenue: Double { unitPrice * Double(quantity) }
    var cost: Double { unitCost * Double(quantity) }
    var profit: Double { revenue - cost }

    var numberLabel: String {
        if let printedTotal, printedTotal > 0 {
            return "\(number)/\(printedTotal)"
        }
        return "#\(number)"
    }
}

struct PortfolioSnapshot: Codable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var marketValue: Double
    var costBasis: Double
    var units: Int
    var realizedProfit: Double
}

struct PricePoint: Codable, Identifiable, Hashable {
    var id: UUID
    var cardID: String
    var variant: String
    var market: Double
    var date: Date
}

struct LibraryDocument: Codable {
    var version: Int
    var collections: [CardCollection]
    var lots: [Lot]
    var sales: [SaleRecord]
    var snapshots: [PortfolioSnapshot]
    var pricePoints: [PricePoint]
    var shows: [ShowSession] = []
    var events: [ShowEvent] = []
}

extension LibraryDocument {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        collections = try container.decode([CardCollection].self, forKey: .collections)
        lots = try container.decode([Lot].self, forKey: .lots)
        sales = try container.decode([SaleRecord].self, forKey: .sales)
        snapshots = try container.decode([PortfolioSnapshot].self, forKey: .snapshots)
        pricePoints = try container.decodeIfPresent([PricePoint].self, forKey: .pricePoints) ?? []
        shows = try container.decodeIfPresent([ShowSession].self, forKey: .shows) ?? []
        events = try container.decodeIfPresent([ShowEvent].self, forKey: .events) ?? []
    }
}

struct ShowEvent: Codable, Identifiable, Hashable {
    var id: UUID
    var showID: UUID
    var kind: String
    var date: Date
    var title: String
    var detail: String
    var collectionName: String
    var amount: Double
}

struct ShowSession: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var startedAt: Date
    var endedAt: Date?
    var notes: String

    var isLive: Bool { endedAt == nil }
}

struct ShowBucket: Identifiable, Equatable {
    var id: String
    var name: String
    var units: Int
    var saleCount: Int
    var revenue: Double
    var cost: Double
    var profit: Double
}

enum ShowMath {
    static func combined(_ sales: [SaleRecord]) -> ShowBucket {
        bucket(id: "all", name: "All collections", sales: cashSales(sales))
    }

    static func byCollection(_ sales: [SaleRecord]) -> [ShowBucket] {
        let groups = Dictionary(grouping: cashSales(sales)) { sale in
            sale.collectionID?.uuidString ?? sale.collectionName
        }
        return groups.map { key, rows in
            let name = rows.first?.collectionName.trimmingCharacters(in: .whitespacesAndNewlines)
            return bucket(id: key, name: (name?.isEmpty == false ? name! : "Collection"), sales: rows)
        }
        .sorted { lhs, rhs in
            if lhs.revenue != rhs.revenue { return lhs.revenue > rhs.revenue }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func cashSales(_ sales: [SaleRecord]) -> [SaleRecord] {
        sales.filter { $0.notes != "Trade" }
    }

    private static func bucket(id: String, name: String, sales: [SaleRecord]) -> ShowBucket {
        ShowBucket(
            id: id,
            name: name,
            units: sales.reduce(0) { $0 + $1.quantity },
            saleCount: sales.count,
            revenue: sales.reduce(0) { $0 + $1.revenue },
            cost: sales.reduce(0) { $0 + $1.cost },
            profit: sales.reduce(0) { $0 + $1.profit }
        )
    }
}

struct TCGPrice: Codable, Hashable, Sendable {
    var low: Double?
    var mid: Double?
    var high: Double?
    var market: Double?
    var directLow: Double?

    var best: Double? { market ?? mid ?? low ?? high }
}

struct RemoteImages: Codable, Hashable, Sendable {
    var small: String?
    var large: String?
}

struct RemoteSetImages: Codable, Hashable, Sendable {
    var symbol: String?
    var logo: String?
}

struct RemoteSet: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var series: String?
    var releaseDate: String?
    var printedTotal: Int?
    var images: RemoteSetImages?
    var code: String? = nil
}

struct RemoteTCGPlayer: Codable, Hashable, Sendable {
    var url: String?
    var updatedAt: String?
    var prices: [String: TCGPrice]?
}

struct CardmarketPrices: Codable, Hashable, Sendable {
    var averageSellPrice: Double?
    var lowPrice: Double?
    var trendPrice: Double?
    var avg7: Double?
    var avg30: Double?
}

struct RemoteCardmarket: Codable, Hashable, Sendable {
    var url: String?
    var updatedAt: String?
    var prices: CardmarketPrices?
}

struct RemoteCard: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var number: String?
    var rarity: String?
    var set: RemoteSet
    var images: RemoteImages?
    var tcgplayer: RemoteTCGPlayer?
    var cardmarket: RemoteCardmarket?

    var priceMap: [String: TCGPrice] { tcgplayer?.prices ?? [:] }

    var numberLabel: String {
        let number = number ?? "—"
        if let total = set.printedTotal, total > 0 {
            return "\(number)/\(total)"
        }
        return "#\(number)"
    }

    var subtitle: String {
        var parts: [String] = []
        if let series = set.series, !series.isEmpty {
            parts.append(series)
        }
        parts.append(set.name)
        parts.append(numberLabel)
        if let rarity, !rarity.isEmpty {
            parts.append(rarity)
        }
        return parts.joined(separator: " · ")
    }
}

struct CardPage: Sendable {
    var data: [RemoteCard]
    var page: Int
    var pageSize: Int
    var count: Int
    var totalCount: Int
    var summary: String = ""
    var nextOffset: Int = 0
    var facets = SearchFacets()
    var didYouMean: String? = nil
    var correction: String? = nil
}

struct CardEnvelope: Decodable, Sendable {
    var data: RemoteCard
}

enum AppSection: String, CaseIterable, Identifiable {
    case portfolio
    case inventory
    case sold
    case shows
    case research
    case photo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .portfolio: "Portfolio"
        case .inventory: "Inventory"
        case .sold: "Sold"
        case .shows: "Shows"
        case .research: "Research"
        case .photo: "Photo ID"
        }
    }

    var symbol: String {
        switch self {
        case .portfolio: "chart.line.uptrend.xyaxis"
        case .inventory: "square.stack.3d.up"
        case .sold: "receipt"
        case .shows: "storefront"
        case .research: "magnifyingglass"
        case .photo: "camera.viewfinder"
        }
    }
}

enum InventorySort: String, CaseIterable, Identifiable {
    case value
    case gain
    case name
    case quantity
    case recent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .value: "Value"
        case .gain: "Gain"
        case .name: "Name"
        case .quantity: "Quantity"
        case .recent: "Newest"
        }
    }
}

enum ChartRange: String, CaseIterable, Identifiable {
    case d7, d30, d90, d180, d365, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .d7: "7D"
        case .d30: "1M"
        case .d90: "3M"
        case .d180: "6M"
        case .d365: "1Y"
        case .all: "All"
        }
    }

    var longTitle: String {
        switch self {
        case .d7: "past week"
        case .d30: "past month"
        case .d90: "past 3 months"
        case .d180: "past 6 months"
        case .d365: "past year"
        case .all: "all time"
        }
    }

    var days: Int {
        switch self {
        case .d7: 7
        case .d30: 30
        case .d90: 90
        case .d180: 182
        case .d365: 365
        case .all: 3650
        }
    }
}

struct AddRequest: Identifiable {
    let id = UUID()
    let card: RemoteCard
    let variant: String
    /// Filled in by Photo ID from what Claude saw.
    var condition: CardCondition = .nearMint
    var grade: SlabGrade = .raw
}

struct SellRequest: Identifiable {
    let id = UUID()
    let lotID: UUID
}

struct RemoveRequest: Identifiable {
    let id = UUID()
    let lotID: UUID
}

struct Banner: Equatable {
    var text: String
    var isError: Bool
}

enum VariantName {
    static func display(_ key: String) -> String {
        switch key {
        case "normal": return "Normal"
        case "holofoil": return "Holofoil"
        case "reverseHolofoil": return "Reverse Holofoil"
        case "1stEditionHolofoil": return "1st Edition Holofoil"
        case "1stEditionNormal": return "1st Edition"
        case "unlimitedHolofoil": return "Unlimited Holofoil"
        case "unlimited": return "Unlimited"
        default:
            var result = ""
            var previous: Character?
            for character in key {
                if let previous, character.isUppercase, !previous.isUppercase {
                    result.append(" ")
                }
                result.append(character)
                previous = character
            }
            guard let first = result.first else { return key }
            return first.uppercased() + result.dropFirst()
        }
    }

    static func sorted(_ keys: [String]) -> [String] {
        let rank = [
            "1stEditionHolofoil",
            "1stEditionNormal",
            "unlimitedHolofoil",
            "unlimited",
            "holofoil",
            "reverseHolofoil",
            "normal"
        ]
        return keys.sorted { lhs, rhs in
            let left = rank.firstIndex(of: lhs) ?? 100
            let right = rank.firstIndex(of: rhs) ?? 100
            if left != right { return left < right }
            return lhs < rhs
        }
    }

    static func preferred(in prices: [String: TCGPrice], rarity: String?) -> String? {
        let rarity = (rarity ?? "").lowercased()
        let order: [String]
        if rarity.contains("reverse") {
            order = ["reverseHolofoil", "holofoil", "normal"]
        } else if rarity.contains("holo") || rarity.contains("illustration") || rarity.contains("special") {
            order = ["holofoil", "1stEditionHolofoil", "unlimitedHolofoil", "reverseHolofoil", "normal"]
        } else {
            order = ["normal", "1stEditionNormal", "holofoil", "reverseHolofoil", "unlimitedHolofoil"]
        }
        for key in order where prices[key] != nil {
            return key
        }
        return sorted(Array(prices.keys)).first
    }
}

@MainActor
enum Money {
    static func usd(_ value: Double) -> String {
        CurrencyStore.shared.format(value)
    }

    static func signedUSD(_ value: Double) -> String {
        CurrencyStore.shared.format(value, signed: true)
    }

    static func signedPercent(_ ratio: Double) -> String {
        let body = abs(ratio).formatted(.percent.precision(.fractionLength(1)))
        if ratio > 0.00005 { return "+" + body }
        if ratio < -0.00005 { return "−" + body }
        return body
    }

    static func eur(_ value: Double) -> String {
        value.formatted(.currency(code: "EUR"))
    }
}

extension Lot {
    enum CodingKeys: String, CodingKey {
        case id, collectionID, cardID, name, setName, setID, number, printedTotal, rarity
        case imageSmall, imageLarge, variant, quantity, averageCost, acquiredAt, notes
        case marketPrice, lowPrice, midPrice, highPrice, priceUpdatedAt, tcgplayerURL
        case cardmarketTrend, priceOverride, listPrice, condition, grade
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        collectionID = try container.decode(UUID.self, forKey: .collectionID)
        cardID = try container.decode(String.self, forKey: .cardID)
        name = try container.decode(String.self, forKey: .name)
        setName = try container.decode(String.self, forKey: .setName)
        setID = try container.decode(String.self, forKey: .setID)
        number = try container.decode(String.self, forKey: .number)
        printedTotal = try container.decodeIfPresent(Int.self, forKey: .printedTotal)
        rarity = try container.decode(String.self, forKey: .rarity)
        imageSmall = try container.decode(String.self, forKey: .imageSmall)
        imageLarge = try container.decode(String.self, forKey: .imageLarge)
        variant = try container.decode(String.self, forKey: .variant)
        quantity = try container.decode(Int.self, forKey: .quantity)
        averageCost = try container.decode(Double.self, forKey: .averageCost)
        acquiredAt = try container.decode(Date.self, forKey: .acquiredAt)
        notes = try container.decode(String.self, forKey: .notes)
        marketPrice = try container.decodeIfPresent(Double.self, forKey: .marketPrice)
        lowPrice = try container.decodeIfPresent(Double.self, forKey: .lowPrice)
        midPrice = try container.decodeIfPresent(Double.self, forKey: .midPrice)
        highPrice = try container.decodeIfPresent(Double.self, forKey: .highPrice)
        priceUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .priceUpdatedAt)
        tcgplayerURL = try container.decodeIfPresent(String.self, forKey: .tcgplayerURL)
        cardmarketTrend = try container.decodeIfPresent(Double.self, forKey: .cardmarketTrend)
        priceOverride = try container.decodeIfPresent(Double.self, forKey: .priceOverride)
        listPrice = try container.decodeIfPresent(Double.self, forKey: .listPrice)
        condition = try container.decodeIfPresent(String.self, forKey: .condition)
        grade = try container.decodeIfPresent(String.self, forKey: .grade)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(collectionID, forKey: .collectionID)
        try container.encode(cardID, forKey: .cardID)
        try container.encode(name, forKey: .name)
        try container.encode(setName, forKey: .setName)
        try container.encode(setID, forKey: .setID)
        try container.encode(number, forKey: .number)
        try container.encodeIfPresent(printedTotal, forKey: .printedTotal)
        try container.encode(rarity, forKey: .rarity)
        try container.encode(imageSmall, forKey: .imageSmall)
        try container.encode(imageLarge, forKey: .imageLarge)
        try container.encode(variant, forKey: .variant)
        try container.encode(quantity, forKey: .quantity)
        try container.encode(averageCost, forKey: .averageCost)
        try container.encode(acquiredAt, forKey: .acquiredAt)
        try container.encode(notes, forKey: .notes)
        try container.encodeIfPresent(marketPrice, forKey: .marketPrice)
        try container.encodeIfPresent(lowPrice, forKey: .lowPrice)
        try container.encodeIfPresent(midPrice, forKey: .midPrice)
        try container.encodeIfPresent(highPrice, forKey: .highPrice)
        try container.encodeIfPresent(priceUpdatedAt, forKey: .priceUpdatedAt)
        try container.encodeIfPresent(tcgplayerURL, forKey: .tcgplayerURL)
        try container.encodeIfPresent(cardmarketTrend, forKey: .cardmarketTrend)
        try container.encodeIfPresent(priceOverride, forKey: .priceOverride)
        try container.encodeIfPresent(listPrice, forKey: .listPrice)
        try container.encodeIfPresent(condition, forKey: .condition)
        try container.encodeIfPresent(grade, forKey: .grade)
    }
}

extension SaleRecord {
    enum CodingKeys: String, CodingKey {
        case id, lotID, collectionID, collectionName, cardID, name, setName, number, printedTotal
        case imageSmall, variant, quantity, unitCost, unitPrice, marketPrice, soldAt, notes
        case showID, condition, grade
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        lotID = try container.decodeIfPresent(UUID.self, forKey: .lotID)
        collectionID = try container.decodeIfPresent(UUID.self, forKey: .collectionID)
        collectionName = try container.decode(String.self, forKey: .collectionName)
        cardID = try container.decode(String.self, forKey: .cardID)
        name = try container.decode(String.self, forKey: .name)
        setName = try container.decode(String.self, forKey: .setName)
        number = try container.decode(String.self, forKey: .number)
        printedTotal = try container.decodeIfPresent(Int.self, forKey: .printedTotal)
        imageSmall = try container.decode(String.self, forKey: .imageSmall)
        variant = try container.decode(String.self, forKey: .variant)
        quantity = try container.decode(Int.self, forKey: .quantity)
        unitCost = try container.decode(Double.self, forKey: .unitCost)
        unitPrice = try container.decode(Double.self, forKey: .unitPrice)
        marketPrice = try container.decodeIfPresent(Double.self, forKey: .marketPrice)
        soldAt = try container.decode(Date.self, forKey: .soldAt)
        notes = try container.decode(String.self, forKey: .notes)
        showID = try container.decodeIfPresent(UUID.self, forKey: .showID)
        condition = try container.decodeIfPresent(String.self, forKey: .condition)
        grade = try container.decodeIfPresent(String.self, forKey: .grade)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(lotID, forKey: .lotID)
        try container.encodeIfPresent(collectionID, forKey: .collectionID)
        try container.encode(collectionName, forKey: .collectionName)
        try container.encode(cardID, forKey: .cardID)
        try container.encode(name, forKey: .name)
        try container.encode(setName, forKey: .setName)
        try container.encode(number, forKey: .number)
        try container.encodeIfPresent(printedTotal, forKey: .printedTotal)
        try container.encode(imageSmall, forKey: .imageSmall)
        try container.encode(variant, forKey: .variant)
        try container.encode(quantity, forKey: .quantity)
        try container.encode(unitCost, forKey: .unitCost)
        try container.encode(unitPrice, forKey: .unitPrice)
        try container.encodeIfPresent(marketPrice, forKey: .marketPrice)
        try container.encode(soldAt, forKey: .soldAt)
        try container.encode(notes, forKey: .notes)
        try container.encodeIfPresent(showID, forKey: .showID)
        try container.encodeIfPresent(condition, forKey: .condition)
        try container.encodeIfPresent(grade, forKey: .grade)
    }
}
