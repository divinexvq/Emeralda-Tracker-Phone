import Foundation

enum APIError: LocalizedError {
    case badResponse(Int)
    case decoding

    var errorDescription: String? {
        switch self {
        case .badResponse(let code) where code == 429 || code == 403:
            return "TCGPlayer is limiting requests. Try the search again in a moment."
        case .badResponse:
            return "The price service had a temporary problem. Search again in a moment."
        case .decoding:
            return "The price service returned data this app could not read."
        }
    }
}

struct PokemonAPI: Sendable {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 40
        return URLSession(configuration: configuration)
    }()

    private let pageSize = 50

    func search(query: String, plan existing: MarketSearch? = nil, from: Int = 0, limit: Int = 100) async throws -> (MarketSearch, CardPage) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan: MarketSearch
        if let existing {
            plan = existing
        } else {
            guard !trimmed.isEmpty else {
                return (MarketSearch.empty, CardPage(data: [], page: 1, pageSize: 0, count: 0, totalCount: 0))
            }
            plan = try await resolve(trimmed)
        }
        let page = try await fetchBatch(plan: plan, from: from, limit: max(1, limit))
        return (plan, page)
    }

    private func resolve(_ trimmed: String) async throws -> MarketSearch {
        let parsed = ParsedSearch.parse(trimmed)
        var sets: [SetChoice] = []
        var nameTokens = parsed.nameTokens
        var apiQuery = parsed.probeQuery
        var rarities = parsed.rarities

        if parsed.needsSetLookup {
            let probe = try await fetchSearchPage(query: parsed.probeQuery, from: 0, sort: .relevance, sets: [], rarities: [], size: 1)
            sets = matchSets(probe.sets, query: parsed.textForSets)
            if !sets.isEmpty {
                let removed = tokensToRemove(sets: sets, query: parsed.textForSets)
                nameTokens = parsed.nameTokens.filter { !removed.contains($0) }
                apiQuery = composeQuery(nameTokens, number: parsed.numberText)
            }
        }

        if !sets.isEmpty || !rarities.isEmpty {
            let check = try await fetchSearchPage(
                query: apiQuery,
                from: 0,
                sort: .relevance,
                sets: sets.map(\.name),
                rarities: rarities,
                size: 1
            )
            if check.total == 0 {
                sets = []
                rarities = []
                nameTokens = parsed.nameTokens
                apiQuery = trimmed
            }
        }

        let context = RankContext(nameTokens: nameTokens, number: parsed.number, rarities: rarities, sets: sets.map(\.name))
        return MarketSearch(
            apiQuery: apiQuery,
            sets: sets.map(\.name),
            rarities: rarities,
            nameTokens: nameTokens,
            number: parsed.number,
            numberText: parsed.numberText,
            summary: context.summary(numberText: parsed.numberText)
        )
    }

    private func fetchBatch(plan: MarketSearch, from: Int, limit: Int) async throws -> CardPage {
        var collected: [RemoteCard] = []
        var offset = max(0, from)
        var total = 0
        let end = offset + limit
        while offset < end {
            let size = min(pageSize, end - offset)
            let page = try await fetchSearchPage(
                query: plan.apiQuery,
                from: offset,
                sort: .relevance,
                sets: plan.sets,
                rarities: plan.rarities,
                size: size
            )
            total = page.total
            collected.append(contentsOf: page.cards)
            if page.cards.isEmpty || offset + page.cards.count >= total {
                offset = total
                break
            }
            offset += page.cards.count
        }
        let context = RankContext(nameTokens: plan.nameTokens, number: plan.number, rarities: plan.rarities, sets: plan.sets)
        let ordered = rank(preferred: collected, crawled: [], context: context)
        return CardPage(
            data: ordered,
            page: 1,
            pageSize: ordered.count,
            count: ordered.count,
            totalCount: total,
            summary: plan.summary,
            nextOffset: min(offset, total)
        )
    }

    private func rank(preferred: [RemoteCard], crawled: [RemoteCard], context: RankContext) -> [RemoteCard] {
        var order: [String: Int] = [:]
        for (index, card) in preferred.enumerated() where order[card.id] == nil {
            order[card.id] = index
        }
        return dedupe(preferred + crawled).sorted { lhs, rhs in
            let left = context.score(lhs)
            let right = context.score(rhs)
            if left != right { return left > right }
            return (order[lhs.id] ?? Int.max) < (order[rhs.id] ?? Int.max)
        }
    }

    private func dedupe(_ cards: [RemoteCard]) -> [RemoteCard] {
        var seen = Set<String>()
        return cards.filter { seen.insert($0.id).inserted }
    }

    private func composeQuery(_ tokens: [String], number: String?) -> String {
        var parts = tokens
        if let number, !number.isEmpty {
            parts.append(number)
        }
        return parts.joined(separator: " ")
    }

    private func matchSets(_ sets: [SetChoice], query: String) -> [SetChoice] {
        let queryNorm = normalize(query)
        guard !queryNorm.isEmpty else { return [] }
        let full = sets.filter { queryNorm.contains(normalize($0.name)) && tokenize($0.name).contains(where: isMeaningful) }
        if !full.isEmpty {
            return dedupeSets(full)
        }
        let partial: [(SetChoice, [String])] = sets.compactMap { set in
            let phrase = longestPhrase(tokenize(set.name), in: queryNorm)
            guard !phrase.isEmpty else { return nil }
            return (set, phrase)
        }
        guard let bestCount = partial.map({ $0.1.count }).max(), bestCount > 0 else { return [] }
        let winners = partial.filter { $0.1.count == bestCount }
        let phrase = winners[0].1
        let queryTokens = queryNorm.split(separator: " ")
        let numeric = phrase.contains { $0.contains(where: \.isNumber) }
        guard bestCount >= 2 || numeric || queryTokens.count > bestCount else { return [] }
        return dedupeSets(winners.map(\.0).sorted { $0.count > $1.count }.prefix(12).map { $0 })
    }

    private func tokensToRemove(sets: [SetChoice], query: String) -> Set<String> {
        let queryNorm = normalize(query)
        var removed = Set<String>()
        for set in sets {
            let tokens = tokenize(set.name)
            let setNorm = tokens.joined(separator: " ")
            let phrase = queryNorm.contains(setNorm) ? tokens : longestPhrase(tokens, in: queryNorm)
            for token in phrase {
                removed.insert(token)
            }
        }
        return removed
    }

    private func longestPhrase(_ tokens: [String], in query: String) -> [String] {
        var best: [String] = []
        guard !tokens.isEmpty else { return best }
        for start in tokens.indices {
            for end in (start + 1)...tokens.count {
                let slice = Array(tokens[start..<end])
                guard slice.contains(where: isMeaningful) else { continue }
                let phrase = slice.joined(separator: " ")
                if query.contains(phrase), slice.count > best.count {
                    best = slice
                }
            }
        }
        return best
    }

    private func dedupeSets(_ sets: [SetChoice]) -> [SetChoice] {
        var seen = Set<String>()
        return sets.filter { seen.insert($0.name.lowercased()).inserted }
    }

    private func normalize(_ text: String) -> String {
        tokenize(text).joined(separator: " ")
    }

    private func tokenize(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private func isMeaningful(_ token: String) -> Bool {
        token.count > 1 && !QueryLexicon.stopwords.contains(token)
    }

    func card(id: String) async throws -> RemoteCard {
        guard let productID = Int(id), productID > 0 else { throw APIError.badResponse(-1) }
        guard let url = URL(string: "https://mp-search-api.tcgplayer.com/v2/product/\(productID)/details") else {
            throw APIError.badResponse(-1)
        }
        let product = try await fetch(url, method: "GET", body: nil, as: TCGProduct.self)
        return product.asCard()
    }

    private func fetchSearchPage(
        query: String,
        from: Int,
        sort: TCGSearchBody.Sort,
        sets: [String],
        rarities: [String],
        size: Int? = nil
    ) async throws -> SearchPage {
        var components = URLComponents(string: "https://mp-search-api.tcgplayer.com/v1/search/request")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "isList", value: "false")
        ]
        guard let url = components.url else { throw APIError.badResponse(-1) }
        let body = TCGSearchBody(from: from, size: size ?? pageSize, sort: sort, sets: sets, rarities: rarities)
        let payload = try JSONEncoder().encode(body)
        let envelope = try await fetch(url, method: "POST", body: payload, as: TCGSearchEnvelope.self)
        let bucket = envelope.results.first
        let products = bucket?.results ?? []
        let setsFound = (bucket?.aggregations?.setName ?? []).compactMap { bucket -> SetChoice? in
            guard let name = bucket.value, !name.isEmpty else { return nil }
            return SetChoice(name: name, count: Int(bucket.count ?? 0))
        }
        return SearchPage(cards: products.map { $0.asCard() }, total: bucket?.totalResults ?? products.count, sets: setsFound)
    }

    private func fetch<T: Decodable>(_ url: URL, method: String, body: Data?, as type: T.Type) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 40
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var lastStatus = -1
        for attempt in 0..<4 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if attempt < 3 {
                    try? await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
                    continue
                }
                throw error
            }
            guard let http = response as? HTTPURLResponse else { throw APIError.badResponse(-1) }
            if (200..<300).contains(http.statusCode) {
                do {
                    return try JSONDecoder().decode(T.self, from: data)
                } catch {
                    print("TCGPlayer decode failed: \(error)")
                    throw APIError.decoding
                }
            }
            lastStatus = http.statusCode
            if [500, 502, 503, 504].contains(http.statusCode), attempt < 3 {
                try? await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
                continue
            }
            throw APIError.badResponse(http.statusCode)
        }
        throw APIError.badResponse(lastStatus)
    }
}

private struct TCGSearchBody: Encodable {
    var algorithm = "sales_synonym_v2"
    var from: Int
    var size: Int
    var filters: Filters
    var context = Context()
    var settings = Settings()
    var sort: Sort

    init(from: Int, size: Int, sort: Sort, sets: [String], rarities: [String]) {
        self.from = from
        self.size = size
        self.sort = sort
        var term = ["productLineName": ["pokemon", "pokemon-japan"]]
        if !sets.isEmpty { term["setName"] = sets }
        if !rarities.isEmpty { term["rarityName"] = rarities }
        filters = Filters(term: term)
    }

    struct Filters: Encodable {
        var term: [String: [String]]
        var range: [String: String] = [:]
        var match: [String: String] = [:]
    }

    struct Context: Encodable {
        var cart: [String: String] = [:]
        var shippingCountry = "US"
    }

    struct Settings: Encodable {
        var useFuzzySearch = true
        var didYouMean: [String: String] = [:]
    }

    struct Sort: Encodable {
        var field: String?
        var order: String?

        static let relevance = Sort(field: nil, order: nil)
        static let name = Sort(field: "product-name", order: "asc")

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(field, forKey: .field)
            try container.encodeIfPresent(order, forKey: .order)
        }

        private enum CodingKeys: String, CodingKey {
            case field, order
        }
    }
}

private struct TCGSearchEnvelope: Decodable {
    var results: [TCGSearchBucket]
}

private struct TCGSearchBucket: Decodable {
    var results: [TCGProduct]?
    var totalResults: Int?
    var aggregations: TCGAggregations?
}

private struct TCGAggregations: Decodable {
    var setName: [TCGAggBucket]?
}

private struct TCGAggBucket: Decodable {
    var value: String?
    var count: Double?

    enum CodingKeys: String, CodingKey { case value, count }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decodeIfPresent(String.self, forKey: .value)
        if let count = try? container.decode(Double.self, forKey: .count) {
            self.count = count
        } else if let count = try? container.decode(Int.self, forKey: .count) {
            self.count = Double(count)
        } else {
            count = nil
        }
    }
}

private struct TCGAttributes: Decodable {
    var number: String?
}

private struct TCGProduct: Decodable {
    var productId: Int
    var productName: String
    var setName: String?
    var setId: Int?
    var rarityName: String?
    var productLineName: String?
    var marketPrice: Double?
    var lowestPrice: Double?
    var medianPrice: Double?
    var foilOnly: Bool?
    var customAttributes: TCGAttributes?

    enum CodingKeys: String, CodingKey {
        case productId, productName, setName, setId, rarityName, productLineName
        case marketPrice, lowestPrice, medianPrice, foilOnly, customAttributes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        productId = try Self.flexInt(container, .productId)
        productName = try container.decode(String.self, forKey: .productName)
        setName = try container.decodeIfPresent(String.self, forKey: .setName)
        setId = Self.optionalInt(container, .setId)
        rarityName = try container.decodeIfPresent(String.self, forKey: .rarityName)
        productLineName = try container.decodeIfPresent(String.self, forKey: .productLineName)
        marketPrice = Self.positive(try container.decodeIfPresent(Double.self, forKey: .marketPrice))
        lowestPrice = Self.positive(try container.decodeIfPresent(Double.self, forKey: .lowestPrice))
        medianPrice = Self.positive(try container.decodeIfPresent(Double.self, forKey: .medianPrice))
        foilOnly = try container.decodeIfPresent(Bool.self, forKey: .foilOnly)
        customAttributes = try container.decodeIfPresent(TCGAttributes.self, forKey: .customAttributes)
    }

    func asCard() -> RemoteCard {
        let id = String(productId)
        let parsed = Self.splitNumber(customAttributes?.number)
        let variant = foilOnly == true ? "holofoil" : "normal"
        let quote = TCGPrice(low: lowestPrice, mid: medianPrice, high: nil, market: marketPrice, directLow: nil)
        return RemoteCard(
            id: id,
            name: productName,
            number: parsed.number,
            rarity: rarityName,
            set: RemoteSet(
                id: setId.map(String.init) ?? "",
                name: setName ?? "Unknown set",
                series: productLineName == "Pokemon Japan" ? "Japan" : nil,
                releaseDate: nil,
                printedTotal: parsed.total,
                images: nil
            ),
            images: RemoteImages(
                small: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_200w.jpg",
                large: "https://product-images.tcgplayer.com/fit-in/437x614/\(id).jpg"
            ),
            tcgplayer: RemoteTCGPlayer(
                url: "https://www.tcgplayer.com/product/\(id)",
                updatedAt: nil,
                prices: [variant: quote]
            ),
            cardmarket: nil
        )
    }

    private static func flexInt(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Int {
        if let value = try? container.decode(Int.self, forKey: key) { return value }
        return Int(try container.decode(Double.self, forKey: key))
    }

    private static func optionalInt(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        if let value = try? container.decode(Int.self, forKey: key) { return value }
        if let value = try? container.decode(Double.self, forKey: key) { return Int(value) }
        return nil
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value > 0 else { return nil }
        return value
    }

    private static func splitNumber(_ raw: String?) -> (number: String, total: Int?) {
        guard let raw, !raw.isEmpty else { return ("", nil) }
        let parts = raw.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2, let total = Int(parts[1]) {
            return (parts[0], total)
        }
        return (raw, nil)
    }
}

private struct SearchPage {
    var cards: [RemoteCard]
    var total: Int
    var sets: [SetChoice]
}

struct MarketSearch: Sendable {
    var apiQuery: String
    var sets: [String]
    var rarities: [String]
    var nameTokens: [String]
    var number: (Int, Int)?
    var numberText: String?
    var summary: String

    static let empty = MarketSearch(apiQuery: "", sets: [], rarities: [], nameTokens: [], number: nil, numberText: nil, summary: "")
}

private struct SetChoice {
    var name: String
    var count: Int
}

private struct RankContext {
    var nameTokens: [String]
    var number: (Int, Int)?
    var rarities: [String]
    var sets: [String]

    func score(_ card: RemoteCard) -> Int {
        var score = 0
        if let number, let value = Int(card.number ?? ""), let total = card.set.printedTotal, value == number.0, total == number.1 {
            score += 8
        }
        if rarities.contains(where: { $0.caseInsensitiveCompare(card.rarity ?? "") == .orderedSame }) {
            score += 4
        }
        if sets.contains(where: { $0.caseInsensitiveCompare(card.set.name) == .orderedSame }) {
            score += 4
        }
        let name = card.name.lowercased()
        let hits = nameTokens.reduce(0) { $0 + (name.contains($1) ? 1 : 0) }
        score += hits * 2
        if !nameTokens.isEmpty && hits == nameTokens.count {
            score += 2
        }
        return score
    }

    func summary(numberText: String?) -> String {
        var parts: [String] = []
        if !sets.isEmpty {
            parts.append(sets.joined(separator: ", "))
        }
        if let numberText {
            parts.append(numberText)
        }
        if !rarities.isEmpty {
            parts.append(rarities.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

private struct ParsedSearch {
    var textForSets: String
    var nameTokens: [String]
    var number: (Int, Int)?
    var numberText: String?
    var rarities: [String]

    var probeQuery: String {
        var parts = textForSets.split(separator: " ").map(String.init)
        if let numberText {
            parts.append(numberText)
        }
        return parts.joined(separator: " ")
    }

    var needsSetLookup: Bool {
        guard !textForSets.isEmpty else { return false }
        if number != nil || !rarities.isEmpty { return true }
        if textForSets.split(separator: " ").count >= 2 { return true }
        return textForSets.contains { $0.isNumber }
    }

    static func parse(_ raw: String) -> ParsedSearch {
        var text = " \(raw.lowercased()) "
        var rarities: [String] = []
        let phrases = QueryLexicon.rarities.sorted { $0.phrase.count > $1.phrase.count }
        for entry in phrases {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: entry.phrase))\\b"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            guard regex.firstMatch(in: text, options: [], range: range) != nil else { continue }
            if !rarities.contains(entry.canonical) {
                rarities.append(entry.canonical)
            }
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }

        var number: (Int, Int)?
        var numberText: String?
        if let regex = try? NSRegularExpression(pattern: #"\b(\d{1,4})\s*/\s*(\d{1,4})\b"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let whole = Range(match.range, in: text),
           let left = Range(match.range(at: 1), in: text),
           let right = Range(match.range(at: 2), in: text),
           let collector = Int(text[left]),
           let total = Int(text[right]) {
            number = (collector, total)
            numberText = "\(text[left])/\(text[right])"
            text.removeSubrange(whole)
        }

        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let nameTokens = tokens.filter { $0.count > 1 && !QueryLexicon.stopwords.contains($0) }
        return ParsedSearch(
            textForSets: tokens.joined(separator: " "),
            nameTokens: nameTokens,
            number: number,
            numberText: numberText,
            rarities: rarities
        )
    }
}

private enum QueryLexicon {
    static let stopwords: Set<String> = ["the", "of", "and", "a", "an", "set", "pokemon", "card", "tcg", "expansion", "pack"]

    static let rarities: [(phrase: String, canonical: String)] = [
        ("special illustration rare", "Special Illustration Rare"),
        ("special art rare", "Special Art Rare"),
        ("character super rare", "Character Super Rare"),
        ("illustration rare", "Illustration Rare"),
        ("character rare", "Character Rare"),
        ("amazing rare", "Amazing Rare"),
        ("radiant rare", "Radiant Rare"),
        ("double rare", "Double Rare"),
        ("secret rare", "Secret Rare"),
        ("shiny rare", "Shiny Rare"),
        ("hyper rare", "Hyper Rare"),
        ("ultra rare", "Ultra Rare"),
        ("super rare", "Super Rare"),
        ("holo rare", "Holo Rare"),
        ("art rare", "Art Rare"),
        ("sir", "Special Illustration Rare"),
        ("sar", "Special Art Rare"),
        ("ir", "Illustration Rare"),
        ("ar", "Art Rare"),
        ("ur", "Ultra Rare"),
        ("holo", "Holo Rare"),
        ("uncommon", "Uncommon"),
        ("common", "Common"),
        ("promo", "Promo"),
        ("rare", "Rare")
    ]
}
