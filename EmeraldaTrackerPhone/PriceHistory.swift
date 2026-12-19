import Foundation
import Observation

/// TCGplayer's price history ranges. Each one comes back as about 30 buckets:
/// daily for a month, every three days for a quarter, weekly for six months and a year.
enum HistoryRange: String, CaseIterable, Identifiable, Codable, Sendable {
    case month
    case quarter
    case semiAnnual = "semi-annual"
    case annual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .month: "1M"
        case .quarter: "3M"
        case .semiAnnual: "6M"
        case .annual: "1Y"
        }
    }

    var longTitle: String {
        switch self {
        case .month: "past month"
        case .quarter: "past 3 months"
        case .semiAnnual: "past 6 months"
        case .annual: "past year"
        }
    }

    var freshFor: TimeInterval {
        self == .month ? 4 * 3600 : 10 * 3600
    }
}

struct HistoryPoint: Codable, Hashable, Identifiable, Sendable {
    var date: Date
    var market: Double
    var low: Double?
    var high: Double?
    var sold: Int

    var id: Date { date }
}

struct HistorySeries: Codable, Hashable, Identifiable, Sendable {
    var variant: String
    var language: String
    var condition: String
    var totalSold: Int
    var points: [HistoryPoint]

    var id: String { "\(variant)|\(language)|\(condition)" }

    /// Market price on a day: the latest bucket that started on or before it.
    func price(on date: Date) -> Double? {
        guard !points.isEmpty else { return nil }
        var best: HistoryPoint?
        for point in points {
            if point.date <= date { best = point } else { break }
        }
        return (best ?? points.first)?.market
    }
}

struct CardHistory: Codable, Sendable {
    var cardID: String
    var range: HistoryRange
    var fetchedAt: Date
    var series: [HistorySeries]

    var variants: [String] {
        var seen = Set<String>()
        return series.map(\.variant).filter { seen.insert($0).inserted }
    }

    func conditions(variant: String, language: String?) -> [String] {
        let order = CardCondition.allCases.map(\.rawValue)
        return series
            .filter { $0.variant == variant && (language == nil || $0.language == language) && !$0.points.isEmpty }
            .map(\.condition)
            .sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
    }

    /// The series that best matches a lot: same language, variant, then condition.
    func best(variantKey: String?, condition: String?, japanese: Bool?) -> HistorySeries? {
        let priced = series.filter { !$0.points.isEmpty }
        guard !priced.isEmpty else { return nil }
        var pool = priced
        if let japanese {
            let language = japanese ? "Japanese" : "English"
            let same = pool.filter { $0.language == language }
            if !same.isEmpty { pool = same }
        }
        if let variantKey {
            let wanted = Self.fold(VariantName.display(variantKey))
            let same = pool.filter { Self.fold($0.variant) == wanted }
            if !same.isEmpty {
                pool = same
            } else if let busiest = Dictionary(grouping: pool, by: \.variant)
                .max(by: { lhs, rhs in lhs.value.reduce(0) { $0 + $1.totalSold } < rhs.value.reduce(0) { $0 + $1.totalSold } }) {
                pool = busiest.value
            }
        }
        let wantedCondition = condition ?? CardCondition.nearMint.rawValue
        return pool.first { $0.condition == wantedCondition }
            ?? pool.first { $0.condition == CardCondition.nearMint.rawValue }
            ?? pool.max { $0.totalSold < $1.totalSold }
    }

    static func fold(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

@MainActor
@Observable
final class PriceHistoryStore {
    static let shared = PriceHistoryStore()

    private(set) var histories: [String: CardHistory] = [:]
    private(set) var loading: Set<String> = []
    private(set) var failed: Set<String> = []

    @ObservationIgnored private var inFlight: [String: Task<CardHistory?, Never>] = [:]

    private static func key(_ id: String, _ range: HistoryRange) -> String { "\(id)|\(range.rawValue)" }

    func cached(_ id: String, _ range: HistoryRange) -> CardHistory? {
        histories[Self.key(id, range)]
    }

    func isLoading(_ id: String, _ range: HistoryRange) -> Bool {
        loading.contains(Self.key(id, range))
    }

    func didFail(_ id: String, _ range: HistoryRange) -> Bool {
        failed.contains(Self.key(id, range))
    }

    @discardableResult
    func load(_ id: String, _ range: HistoryRange, force: Bool = false) async -> CardHistory? {
        await load(id, range, force: force, publish: true)
    }

    /// `publish: false` fetches without touching observed state, so a batch can publish once.
    private func load(_ id: String, _ range: HistoryRange, force: Bool, publish: Bool) async -> CardHistory? {
        guard Int(id) != nil else { return nil }
        let key = Self.key(id, range)
        if !force, let hit = histories[key], Date().timeIntervalSince(hit.fetchedAt) < range.freshFor {
            return hit
        }
        if let task = inFlight[key] { return await task.value }
        let task = Task<CardHistory?, Never> {
            let disk = await HistoryDisk.read(id: id, range: range)
            if !force, let disk, Date().timeIntervalSince(disk.fetchedAt) < range.freshFor {
                return disk
            }
            let fresh = try? await HistoryNetwork.fetch(id: id, range: range)
            if let fresh { await HistoryDisk.write(fresh) }
            return fresh ?? disk
        }
        inFlight[key] = task
        if publish { loading.insert(key) }
        let result = await task.value
        inFlight[key] = nil
        if publish {
            loading.remove(key)
            if let result {
                histories[key] = result
                failed.remove(key)
            } else {
                failed.insert(key)
            }
        }
        return result
    }

    /// Loads several cards, a few at a time, so a big collection doesn't flood TCGplayer.
    /// Results are published in groups so screens redraw a handful of times, not once per card.
    func loadMany(_ ids: [String], _ range: HistoryRange, concurrency: Int = 4) async {
        var queue = Array(Set(ids)).filter { Int($0) != nil }
        guard !queue.isEmpty else { return }
        var pending: [String: CardHistory] = [:]
        var lastFlush = Date()
        func flush() {
            guard !pending.isEmpty else { return }
            histories.merge(pending) { _, new in new }
            pending.removeAll()
            lastFlush = Date()
        }
        await withTaskGroup(of: (String, CardHistory?).self) { group in
            var running = 0
            while !queue.isEmpty || running > 0 {
                while running < concurrency, let id = queue.popLast() {
                    running += 1
                    group.addTask { @MainActor in
                        (id, await self.load(id, range, force: false, publish: false))
                    }
                }
                if running > 0, let (id, result) = await group.next() {
                    running -= 1
                    if let result { pending[Self.key(id, range)] = result }
                    if Date().timeIntervalSince(lastFlush) > 0.8 { flush() }
                } else if running > 0 {
                    running -= 1
                }
            }
        }
        flush()
    }

    private func markLoading(_ key: String, _ on: Bool) {
        if on { loading.insert(key) } else { loading.remove(key) }
    }

    private func store(_ history: CardHistory, key: String) {
        histories[key] = history
    }
}

private enum HistoryDisk {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("PokemonTracker/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static func url(_ id: String, _ range: HistoryRange) -> URL {
        directory.appendingPathComponent("\(id)-\(range.rawValue).json")
    }

    static func read(id: String, range: HistoryRange) async -> CardHistory? {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: HistoryDisk.url(id, range)) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try? decoder.decode(CardHistory.self, from: data)
        }.value
    }

    static func write(_ history: CardHistory) async {
        await Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            guard let data = try? encoder.encode(history) else { return }
            try? data.write(to: HistoryDisk.url(history.cardID, history.range), options: .atomic)
        }.value
    }
}

private enum HistoryNetwork {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }()

    static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func fetch(id: String, range: HistoryRange) async throws -> CardHistory {
        guard let url = URL(string: "https://infinite-api.tcgplayer.com/price/history/\(id)/detailed?range=\(range.rawValue)") else {
            throw APIError.badResponse(-1)
        }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.tcgplayer.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.tcgplayer.com/", forHTTPHeaderField: "Referer")
        var lastError: Error = APIError.badResponse(-1)
        for attempt in 0..<3 {
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                if status == 429 || status >= 500 {
                    lastError = APIError.badResponse(status)
                    try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                    continue
                }
                guard (200..<300).contains(status) else { throw APIError.badResponse(status) }
                let envelope = try JSONDecoder().decode(Envelope.self, from: data)
                return CardHistory(
                    cardID: id,
                    range: range,
                    fetchedAt: .now,
                    series: (envelope.result ?? []).map(series)
                )
            } catch {
                lastError = error
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(300 * (attempt + 1))) }
            }
        }
        throw lastError
    }

    private static func series(_ row: Row) -> HistorySeries {
        let points = (row.buckets ?? []).compactMap { bucket -> HistoryPoint? in
            guard let raw = bucket.bucketStartDate, let date = day.date(from: String(raw.prefix(10))),
                  let market = number(bucket.marketPrice), market > 0 else { return nil }
            let low = number(bucket.lowSalePrice)
            let high = number(bucket.highSalePrice)
            return HistoryPoint(
                date: date,
                market: market,
                low: (low ?? 0) > 0 ? low : nil,
                high: (high ?? 0) > 0 ? high : nil,
                sold: Int(number(bucket.quantitySold) ?? 0)
            )
        }
        .sorted { $0.date < $1.date }
        return HistorySeries(
            variant: row.variant ?? "Normal",
            language: row.language ?? "English",
            condition: row.condition ?? "Near Mint",
            totalSold: Int(number(row.totalQuantitySold) ?? 0),
            points: points
        )
    }

    private static func number(_ value: Flex?) -> Double? { value?.value }

    private struct Envelope: Decodable { var result: [Row]? }

    private struct Row: Decodable {
        var variant: String?
        var language: String?
        var condition: String?
        var totalQuantitySold: Flex?
        var buckets: [Bucket]?
    }

    private struct Bucket: Decodable {
        var marketPrice: Flex?
        var quantitySold: Flex?
        var lowSalePrice: Flex?
        var highSalePrice: Flex?
        var bucketStartDate: String?
    }

    /// The API sends numbers as strings ("181.26"); accept either.
    private struct Flex: Decodable {
        var value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) {
                value = number
            } else if let text = try? container.decode(String.self) {
                value = Double(text)
            } else {
                value = nil
            }
        }
    }
}
