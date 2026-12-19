import Foundation

enum SlabFilter: String, CaseIterable, Identifiable {
    case raw = "Raw"
    case psa = "PSA"
    case cgc = "CGC"
    case other = "Other"

    var id: String { rawValue }
}

struct ConditionQuote: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var shortName: String
    var price: Double?
    var shipping: Double?
}

struct AuctionSale: Identifiable, Hashable, Sendable {
    var id: String
    var source: String
    var title: String
    var price: Double
    var date: Date?
    var slab: String
    var grade: String
    var saleType: String
    var imageURL: String?
    var url: URL?
}

struct PreviewQuery: Sendable {
    var productID: String
    var name: String
    var setName: String
    var number: String
    var language: String

    var keyword: String {
        var parts = ["Pokemon", name]
        if !setName.isEmpty { parts.append(setName) }
        let digits = number.split(separator: "/").first.map(String.init) ?? number
        if !digits.isEmpty { parts.append(digits) }
        return parts.joined(separator: " ")
    }

    var ebaySoldURL: URL? {
        var components = URLComponents(string: "https://www.ebay.com/sch/i.html")
        components?.queryItems = [
            URLQueryItem(name: "_nkw", value: keyword),
            URLQueryItem(name: "LH_Sold", value: "1"),
            URLQueryItem(name: "LH_Complete", value: "1")
        ]
        return components?.url
    }
}

struct PreviewReport: Sendable {
    var conditions: [ConditionQuote]
    var fanatics: [AuctionSale]
    var goldin: [AuctionSale]
    var conditionNote: String?
    var fanaticsNote: String?
    var goldinNote: String?

    static let empty = PreviewReport(conditions: [], fanatics: [], goldin: [], conditionNote: nil, fanaticsNote: nil, goldinNote: nil)
}

struct MarketFeeds: Sendable {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 25
        return URLSession(configuration: configuration)
    }()

    func load(_ query: PreviewQuery) async -> PreviewReport {
        async let conditions = conditionPrices(query)
        async let fanatics = fanaticsSales(query)
        async let goldin = goldinSales(query)
        let conditionResult = await conditions
        let fanaticsResult = await fanatics
        let goldinResult = await goldin
        return PreviewReport(
            conditions: conditionResult.quotes,
            fanatics: fanaticsResult.sales,
            goldin: goldinResult.sales,
            conditionNote: conditionResult.note,
            fanaticsNote: fanaticsResult.note,
            goldinNote: goldinResult.note
        )
    }

    private func conditionPrices(_ query: PreviewQuery) async -> (quotes: [ConditionQuote], note: String?) {
        guard let productID = Int(query.productID), productID > 0 else {
            return (Self.ladder.map { ConditionQuote(id: $0.0, name: $0.1, shortName: $0.2, price: nil, shipping: nil) }, "Condition prices need a TCGPlayer product.")
        }
        var quotes: [ConditionQuote?] = Array(repeating: nil, count: Self.ladder.count)
        var failures = 0
        await withTaskGroup(of: (Int, ConditionQuote?, Bool).self) { group in
            for (index, item) in Self.ladder.enumerated() {
                group.addTask {
                    let (quote, failed) = await self.lowestListing(productID: productID, condition: item.0, language: query.language, name: item.1, shortName: item.2)
                    return (index, quote, failed)
                }
            }
            for await (index, quote, failed) in group {
                quotes[index] = quote
                if failed { failures += 1 }
            }
        }
        let filled = quotes.enumerated().map { index, quote in
            quote ?? ConditionQuote(id: Self.ladder[index].0, name: Self.ladder[index].1, shortName: Self.ladder[index].2, price: nil, shipping: nil)
        }
        let note = failures == Self.ladder.count ? "TCGPlayer is limiting condition lookups. Open the card again in a moment." : nil
        return (filled, note)
    }

    func conditionLadder(productID: String, language: String) async -> [ConditionQuote] {
        let query = PreviewQuery(productID: productID, name: "", setName: "", number: "", language: language)
        return await conditionPrices(query).quotes
    }

    private func lowestListing(productID: Int, condition: String, language: String, name: String, shortName: String) async -> (ConditionQuote?, Bool) {
        let payload = ListingQuery(language: language, condition: condition)
        guard let body = try? JSONEncoder().encode(payload),
              let url = URL(string: "https://mp-search-api.tcgplayer.com/v1/product/\(productID)/listings") else {
            return (nil, true)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let data = await data(for: request) else { return (nil, true) }
        guard let envelope = try? JSONDecoder().decode(ListingEnvelope.self, from: data),
              let row = envelope.results.first?.results?.first else {
            return (ConditionQuote(id: condition, name: name, shortName: shortName, price: nil, shipping: nil), false)
        }
        return (ConditionQuote(id: condition, name: name, shortName: shortName, price: row.price?.value, shipping: row.shippingPrice?.value), false)
    }

    private func fanaticsSales(_ query: PreviewQuery) async -> (sales: [AuctionSale], note: String?) {
        var components = URLComponents(string: "https://sales-history-api.services.fanaticscollect.com/api/v1/pub/sales")
        components?.queryItems = [
            URLQueryItem(name: "title", value: query.keyword),
            URLQueryItem(name: "page", value: "0"),
            URLQueryItem(name: "size", value: "7")
        ]
        guard let url = components?.url else { return ([], "Fanatics is unavailable right now.") }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://sales-history.fanaticscollect.com", forHTTPHeaderField: "Origin")
        request.setValue("https://sales-history.fanaticscollect.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let data = await data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let embedded = object["_embedded"] as? [String: Any],
              let records = embedded["SalesRecords"] as? [[String: Any]] else {
            return ([], "Fanatics is unavailable right now.")
        }
        let sales = records.compactMap { record -> AuctionSale? in
            let title = record["title"] as? String ?? ""
            guard Self.mentions(query.name, in: title),
                  Self.isSingleCard(title),
                  let price = Self.number(record["purchasePrice"]),
                  price > 0 else { return nil }
            let service = record["gradingService"] as? String ?? ""
            let classified = Self.classify(service: service, title: title)
            let ref = Self.number(record["refId"]).map { Int($0) }
            let auction = (record["auctionType"] as? String ?? "").uppercased()
            let path = (auction == "FIXED" || auction == "BO") ? "buy-now" : "weekly"
            let link = ref.flatMap { URL(string: "https://www.fanaticscollect.com/\(path)/\($0)") }
            let image = (record["thumbnailImage1"] as? String) ?? (record["smallImage1"] as? String)
            return AuctionSale(
                id: (record["id"] as? String) ?? UUID().uuidString,
                source: "Fanatics",
                title: title,
                price: price,
                date: Self.day(record["soldDate"] as? String),
                slab: classified.slab,
                grade: classified.label,
                saleType: Self.saleType(auction),
                imageURL: image,
                url: link
            )
        }
        return (Array(sales.prefix(7)), nil)
    }

    private func goldinSales(_ query: PreviewQuery) async -> (sales: [AuctionSale], note: String?) {
        let body: [String: Any] = [
            "search": [
                "queryType": "Ending_Soonest",
                "keyword": query.keyword,
                "size": 7,
                "from": 0,
                "show_only": "Sold"
            ]
        ]
        guard let url = URL(string: "https://d1wu47wucybvr3.cloudfront.net/api/lots_v2"),
              let payload = try? JSONSerialization.data(withJSONObject: body) else {
            return ([], "Goldin is unavailable right now.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://goldin.co", forHTTPHeaderField: "Origin")
        request.setValue("https://goldin.co/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let data = await data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let search = object["searchalgolia"] as? [String: Any],
              let lots = search["lots"] as? [[String: Any]] else {
            return ([], "Goldin is unavailable right now.")
        }
        let sales = lots.compactMap { lot -> AuctionSale? in
            let title = lot["title"] as? String ?? ""
            let status = (lot["status"] as? String ?? "").lowercased()
            guard status.contains("sold"),
                  Self.mentions(query.name, in: title),
                  Self.isSingleCard(title),
                  let price = Self.number(lot["current_price"]),
                  price > 0 else { return nil }
            let classified = Self.classify(service: "", title: title)
            let slug = lot["meta_slug"] as? String ?? ""
            let link = slug.isEmpty ? nil : URL(string: "https://goldin.co/item/\(slug)")
            let imageName = lot["primary_image_name"] as? String ?? ""
            let image = imageName.isEmpty ? nil : "https://d2tt46f3mh26nl.cloudfront.net/\(imageName)@1x"
            return AuctionSale(
                id: (lot["lot_id"] as? String) ?? UUID().uuidString,
                source: "Goldin",
                title: title,
                price: price,
                date: Self.day(lot["end_timestamp"] as? String),
                slab: classified.slab,
                grade: classified.label,
                saleType: Self.saleType(lot["auction_type"] as? String ?? ""),
                imageURL: image,
                url: link
            )
        }
        return (Array(sales.prefix(7)), nil)
    }

    private func data(for request: URLRequest) async -> Data? {
        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { return nil }
                if (200..<300).contains(http.statusCode) { return data }
                if [403, 429, 500, 502, 503, 504].contains(http.statusCode), attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(600))
                    continue
                }
                return nil
            } catch {
                if attempt == 0 {
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                return nil
            }
        }
        return nil
    }

    private static let ladder: [(String, String, String)] = [
        ("Near Mint", "Near Mint", "NM"),
        ("Lightly Played", "Lightly Played", "LP"),
        ("Moderately Played", "Moderately Played", "MP"),
        ("Heavily Played", "Heavily Played", "HP"),
        ("Damaged", "Damaged", "DMG")
    ]

    private static func mentions(_ name: String, in title: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return false }
        return title.range(of: name, options: .caseInsensitive) != nil
    }

    private static func saleType(_ auction: String) -> String {
        let value = auction.uppercased()
        if value.contains("FIX") || value == "BO" || value.contains("BUY") { return "Fixed Price" }
        if value.contains("WEEK") || value.contains("AUCTION") || value.isEmpty { return "Auction" }
        return auction.capitalized
    }

    private static func isSingleCard(_ title: String) -> Bool {
        let lower = title.lowercased()
        let lotWords = ["lot of", "collection", "assorted", "cards including", "different cards"]
        return !lotWords.contains { lower.contains($0) }
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            return number.doubleValue
        case let string as String:
            return Double(string.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
        default:
            return nil
        }
    }

    private static func day(_ value: String?) -> Date? {
        guard let value, value.count >= 10 else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(value.prefix(10)))
    }

    static func classify(service: String, title: String) -> (slab: String, label: String) {
        let ordered = ["PSA", "CGC", "BGS", "BECKETT", "SGC", "HGA", "CSG", "ACE", "TAG", "GMA"]
        let upperTitle = Self.spacedGrades(in: title).uppercased()
        let serviceName = service.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var found = ""
        if ordered.contains(serviceName) {
            found = serviceName == "BECKETT" ? "BGS" : serviceName
        } else {
            for name in ordered where upperTitle.range(of: "\\b\(name)\\b", options: .regularExpression) != nil {
                found = name == "BECKETT" ? "BGS" : name
                break
            }
        }
        let slab: String
        switch found {
        case "PSA": slab = "PSA"
        case "CGC": slab = "CGC"
        case "": slab = "Raw"
        default: slab = "Other"
        }
        if slab == "Raw" { return (slab, "Raw") }
        let labelSource = Self.spacedGrades(in: title)
        if let range = labelSource.range(
            of: "(PSA|CGC|BGS|SGC|HGA|CSG|ACE|TAG)(?:\\s+[A-Z0-9+-]+)*\\s*(AUTH|[0-9]+(?:\\.[0-9])?)",
            options: [.regularExpression, .caseInsensitive]
        ) {
            return (slab, String(labelSource[range]).uppercased())
        }
        if !serviceName.isEmpty { return (slab, serviceName) }
        return (slab, found)
    }

    private static func spacedGrades(in title: String) -> String {
        title.replacingOccurrences(
            of: #"\b(PSA|CGC|BGS|BECKETT|SGC|HGA|CSG|ACE|TAG|GMA)(?=\d)"#,
            with: "$1 ",
            options: [.regularExpression, .caseInsensitive]
        )
    }
}

private struct ListingQuery: Encodable {
    var filters: Filters
    var from = 0
    var size = 1
    var sort = Sort()
    var context = Context()

    init(language: String, condition: String) {
        filters = Filters(
            term: Term(language: [language], condition: [condition]),
            range: RangeFilter(),
            exclude: Exclude()
        )
    }

    struct Filters: Encodable {
        var term: Term
        var range: RangeFilter
        var exclude: Exclude
    }

    struct Term: Encodable {
        var sellerStatus = "Live"
        var channelId = 0
        var language: [String]
        var condition: [String]
    }

    struct RangeFilter: Encodable {
        var quantity = Bound()
        struct Bound: Encodable { var gte = 1 }
    }

    struct Exclude: Encodable {
        var channelExclusion = [0]
    }

    struct Sort: Encodable {
        var field = "price+shipping"
        var order = "asc"
    }

    struct Context: Encodable {
        var shippingCountry = "US"
        var cart: [String: String] = [:]
    }
}

private struct ListingEnvelope: Decodable {
    var results: [Bucket]
    struct Bucket: Decodable { var results: [Row]? }
    struct Row: Decodable {
        var price: FlexNumber?
        var shippingPrice: FlexNumber?
    }
}

private struct FlexNumber: Decodable {
    var value: Double?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = nil
            return
        }
        if let double = try? container.decode(Double.self) {
            value = double
            return
        }
        if let int = try? container.decode(Int.self) {
            value = Double(int)
            return
        }
        if let string = try? container.decode(String.self) {
            value = Double(string)
            return
        }
        value = nil
    }
}
