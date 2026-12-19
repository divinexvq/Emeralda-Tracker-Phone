import Foundation
import Observation

@MainActor
@Observable
final class Session {
    var section: AppSection = .portfolio
    var selectedLotID: UUID?
    var selectedSaleID: UUID?
    var selectedCardID: String?
    var inventoryQuery = ""
    var soldQuery = ""
    var inventorySort: InventorySort = .value
    var collectionFilter = "all"
    var chartRange: ChartRange = .d90

    var query = ""
    var results: [RemoteCard] = []
    var totalCount = 0
    var page = 1
    var isSearching = false
    var searchProgress: String?
    var searchSummary = ""
    var searchError: String?
    var hasSearched = false
    var isLoadingMore = false
    var detailCache: [String: RemoteCard] = [:]
    var conditionCache: [String: [ConditionQuote]] = [:]

    var isRefreshing = false
    var refreshLabel: String?
    var banner: Banner?

    var addRequest: AddRequest?
    var sellRequest: SellRequest?
    var removeRequest: RemoveRequest?
    var bundleOpen = false
    var bundleSheetVisible = false
    var bundleLines: [BundleLine] = []
    var bundlePaid: Double = 0
    var bundlePaidCustom = false
    var tradeOpen = false
    var tradeSheetVisible = false
    var tradeLines: [TradeLine] = []
    var tradeOffers: [TradeOffer] = []
    var startShowSheet = false
    var showLogVisible = false
    var selectedShowID: UUID?
    var moreReturnSection: AppSection = .portfolio

    private let api = PokemonAPI()
    private var searchTask: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var bannerTask: Task<Void, Never>?
    private var marketSearch = MarketSearch.empty
    private var nextOffset = 0

    var canLoadMore: Bool {
        hasSearched && searchError == nil && totalCount > results.count && nextOffset < totalCount
    }

    var selectedCard: RemoteCard? {
        guard let selectedCardID else { return nil }
        if let cached = detailCache[selectedCardID] { return cached }
        return results.first { $0.id == selectedCardID }
    }

    func showBanner(_ text: String, error: Bool = false) {
        banner = Banner(text: text, isError: error)
        bannerTask?.cancel()
        bannerTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            banner = nil
        }
    }

    func queryChanged(_ text: String) {
        guard text != query else { return }
        query = text
        searchTask?.cancel()
        loadMoreTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            results = []
            totalCount = 0
            searchError = nil
            searchSummary = ""
            isSearching = false
            isLoadingMore = false
            searchProgress = nil
            hasSearched = false
            selectedCardID = nil
            nextOffset = 0
            marketSearch = .empty
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            await runSearch(trimmed)
        }
    }

    func submitSearch() {
        searchTask?.cancel()
        loadMoreTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        Task { await runSearch(trimmed) }
    }

    func selectCard(_ card: RemoteCard) {
        detailCache[card.id] = card
        selectedCardID = card.id
    }

    func beginAdd(_ card: RemoteCard) {
        detailCache[card.id] = card
        let variant = VariantName.preferred(in: card.priceMap, rarity: card.rarity)
            ?? VariantName.sorted(Array(card.priceMap.keys)).first
            ?? "normal"
        addRequest = AddRequest(card: card, variant: variant)
    }

    func beginAdd(_ card: RemoteCard, variant: String) {
        detailCache[card.id] = card
        addRequest = AddRequest(card: card, variant: variant)
    }

    func openBundle() {
        closeTrade()
        section = .research
        bundleOpen = true
        bundleSheetVisible = true
    }

    func showBundleSheet() {
        bundleOpen = true
        bundleSheetVisible = true
        section = .research
    }

    func hideBundleSheet() {
        bundleSheetVisible = false
    }

    func rememberMoreOrigin() {
        if section != .sold && section != .shows {
            moreReturnSection = section
        }
    }

    func dismissMoreMenu() {
        if section == .sold || section == .shows {
            section = moreReturnSection
        }
    }

    func showShowLog() {
        showLogVisible = true
    }

    func hideShowLog() {
        showLogVisible = false
    }

    func closeBundle() {
        bundleOpen = false
        bundleSheetVisible = false
        bundleLines = []
        bundlePaid = 0
        bundlePaidCustom = false
    }

    func addToBundle(_ card: RemoteCard, variant: String? = nil, market: Double? = nil, condition: CardCondition = .nearMint) {
        detailCache[card.id] = card
        bundleOpen = true
        if section != .photo { section = .research }
        let variant = variant
            ?? VariantName.preferred(in: card.priceMap, rarity: card.rarity)
            ?? VariantName.sorted(Array(card.priceMap.keys)).first
            ?? "normal"
        if let index = bundleLines.firstIndex(where: { $0.card.id == card.id && $0.variant == variant }) {
            var line = bundleLines[index]
            line.quantity = min(500, line.quantity + 1)
            if SlabGrade.resolve(line.grade) == .raw {
                line.condition = condition.stored
                if condition == .nearMint {
                    if line.estimate == nil, let market, market > 0 { line.estimate = market }
                } else {
                    line.estimate = nil
                }
            } else if line.estimate == nil, let market, market > 0 {
                line.estimate = market
            }
            bundleLines[index] = line
            return
        }
        let estimate = condition == .nearMint ? market.flatMap { $0 > 0 ? $0 : nil } : nil
        bundleLines.append(BundleLine(card: card, variant: variant, quantity: 1, estimate: estimate, condition: condition.stored))
    }

    func openTrade() {
        closeBundle()
        tradeOpen = true
        tradeSheetVisible = true
    }

    func showTradeSheet() {
        tradeOpen = true
        tradeSheetVisible = true
    }

    func hideTradeSheet() {
        tradeSheetVisible = false
    }

    func closeTrade() {
        tradeOpen = false
        tradeSheetVisible = false
        tradeLines = []
        tradeOffers = []
    }

    func addTradeOffer(_ lotID: UUID, available: Int) {
        guard available > 0 else { return }
        if let index = tradeOffers.firstIndex(where: { $0.id == lotID }) {
            var offer = tradeOffers[index]
            offer.quantity = min(available, offer.quantity + 1)
            tradeOffers[index] = offer
            return
        }
        tradeOffers.append(TradeOffer(id: lotID, quantity: 1, estimate: nil))
    }

    func addToTrade(_ card: RemoteCard) {
        detailCache[card.id] = card
        if bundleOpen { closeBundle() }
        tradeOpen = true
        section = .research
        let variant = VariantName.preferred(in: card.priceMap, rarity: card.rarity)
            ?? VariantName.sorted(Array(card.priceMap.keys)).first
            ?? "normal"
        if let index = tradeLines.firstIndex(where: { $0.card.id == card.id && $0.variant == variant }) {
            var line = tradeLines[index]
            line.quantity = min(500, line.quantity + 1)
            tradeLines[index] = line
            return
        }
        tradeLines.append(TradeLine(card: card, variant: variant, quantity: 1, estimate: nil))
    }

    func updateTradeLine(_ id: UUID, _ change: (inout TradeLine) -> Void) {
        guard let index = tradeLines.firstIndex(where: { $0.id == id }) else { return }
        var line = tradeLines[index]
        change(&line)
        tradeLines[index] = line
    }

    func updateBundleLine(_ id: UUID, _ change: (inout BundleLine) -> Void) {
        guard let index = bundleLines.firstIndex(where: { $0.id == id }) else { return }
        var line = bundleLines[index]
        change(&line)
        bundleLines[index] = line
    }

    func price(for lot: Lot) -> TCGPrice? {
        if SlabGrade.resolve(lot.grade) != .raw {
            let market = lot.priceOverride ?? lot.marketPrice
            guard let market, market > 0 else { return nil }
            return TCGPrice(low: nil, mid: nil, high: nil, market: market, directLow: nil)
        }
        let condition = CardCondition.resolve(lot.condition)
        if condition != .nearMint {
            if let listing = conditionListing(cardID: lot.cardID, condition: condition) {
                return TCGPrice(low: nil, mid: nil, high: nil, market: listing, directLow: nil)
            }
            if let market = lot.marketPrice, market > 0 {
                return TCGPrice(low: nil, mid: nil, high: nil, market: market, directLow: nil)
            }
            return nil
        }
        if let market = lot.marketPrice, market > 0 {
            return TCGPrice(low: lot.lowPrice, mid: lot.midPrice, high: lot.highPrice, market: market, directLow: nil)
        }
        return adjusted(
            detailCache[lot.cardID]?.priceMap[lot.variant],
            cardID: lot.cardID,
            condition: lot.condition
        )
    }

    func conditionListing(cardID: String, condition: CardCondition) -> Double? {
        guard condition != .nearMint else { return nil }
        let price = conditionCache[cardID]?.first { $0.id == condition.rawValue }?.price
        guard let price, price > 0 else { return nil }
        return price
    }

    func listingLanguage(cardID: String) -> String {
        detailCache[cardID]?.set.series == "Japan" ? "Japanese" : "English"
    }

    func ensureConditions(cardID: String, language: String) async {
        if conditionCache[cardID]?.contains(where: { $0.price != nil }) == true { return }
        let quotes = await MarketFeeds().conditionLadder(productID: cardID, language: language)
        if !quotes.isEmpty {
            conditionCache[cardID] = quotes
        }
    }

    private func adjusted(_ quote: TCGPrice?, cardID: String, condition raw: String?) -> TCGPrice? {
        let condition = CardCondition.resolve(raw)
        let nm = quote?.market ?? quote?.best
        let listing = conditionListing(cardID: cardID, condition: condition)
        guard let priced = ConditionPrice.value(nmMarket: nm, condition: condition, listing: listing) else {
            return quote
        }
        guard condition != .nearMint, listing != nil else { return quote }
        var adjusted = quote ?? TCGPrice(low: nil, mid: nil, high: nil, market: priced, directLow: nil)
        adjusted.market = priced
        return adjusted
    }

    func refreshAll(using library: Library) async {
        let ids = Array(Set(library.lots.map(\.cardID)))
        guard !ids.isEmpty, !isRefreshing else { return }
        isRefreshing = true
        refreshLabel = "Updating 0 of \(ids.count)"
        defer {
            isRefreshing = false
            refreshLabel = nil
        }
        var updated = 0
        var failed = 0
        var fetched: Set<String> = []
        for id in ids {
            if Task.isCancelled { break }
            do {
                let card = try await api.card(id: id)
                detailCache[id] = card
                conditionCache[id] = nil
                fetched.insert(id)
                updated += 1
            } catch {
                failed += 1
            }
            refreshLabel = "Updating \(updated + failed) of \(ids.count)"
            try? await Task.sleep(for: .milliseconds(120))
        }
        for id in fetched where library.lots.contains(where: { $0.cardID == id && CardCondition.resolve($0.condition) != .nearMint }) {
            conditionCache[id] = nil
            await ensureConditions(cardID: id, language: listingLanguage(cardID: id))
        }
        persistInventoryQuotes(library: library, cardIDs: fetched)
        library.captureSnapshot()
        if failed == 0 {
            showBanner("Prices updated for \(updated) \(updated == 1 ? "card" : "cards").")
        } else if updated == 0 {
            showBanner("Prices could not be refreshed. Check the connection and try again.", error: true)
        } else {
            showBanner("Updated \(updated) cards. \(failed) could not be reached.", error: true)
        }
    }

    func refreshCard(id: String, using library: Library) async {
        do {
            let card = try await api.card(id: id)
            detailCache[id] = card
            conditionCache[id] = nil
            if library.lots.contains(where: { $0.cardID == id && CardCondition.resolve($0.condition) != .nearMint }) {
                await ensureConditions(cardID: id, language: listingLanguage(cardID: id))
            }
            persistInventoryQuotes(library: library, cardIDs: [id])
            library.captureSnapshot()
            showBanner("Price updated for \(card.name).")
        } catch {
            showBanner(error.localizedDescription, error: true)
        }
    }

    func ensureCard(id: String, using library: Library) async {
        let missing = library.lots.contains {
            $0.cardID == id && ($0.marketPrice ?? 0) <= 0 && SlabGrade.resolve($0.grade) == .raw
        }
        guard missing else { return }
        if detailCache[id] == nil {
            do {
                detailCache[id] = try await api.card(id: id)
            } catch {
                return
            }
        }
        if library.lots.contains(where: { $0.cardID == id && CardCondition.resolve($0.condition) != .nearMint && ($0.marketPrice ?? 0) <= 0 }) {
            await ensureConditions(cardID: id, language: listingLanguage(cardID: id))
        }
        persistInventoryQuotes(library: library, cardIDs: [id])
    }

    func rememberInventoryQuotes(using library: Library, cardIDs: Set<String>? = nil) {
        let ids = cardIDs ?? Set(library.lots.map(\.cardID))
        persistInventoryQuotes(library: library, cardIDs: ids)
    }

    private func persistInventoryQuotes(library: Library, cardIDs: Set<String>) {
        var updates: [(id: UUID, market: Double, low: Double?, mid: Double?, high: Double?, url: String?)] = []
        for lot in library.lots where cardIDs.contains(lot.cardID) {
            if SlabGrade.resolve(lot.grade) != .raw { continue }
            let card = detailCache[lot.cardID]
            let condition = CardCondition.resolve(lot.condition)
            if condition != .nearMint {
                guard let listing = conditionListing(cardID: lot.cardID, condition: condition) else { continue }
                updates.append((lot.id, listing, nil, nil, nil, card?.tcgplayer?.url))
                continue
            }
            let raw = card.flatMap { fetchedQuote(for: lot, on: $0) }
            let priced = adjusted(raw, cardID: lot.cardID, condition: lot.condition)
            guard let market = priced?.market ?? priced?.best, market > 0 else { continue }
            updates.append((lot.id, market, priced?.low, priced?.mid, priced?.high, card?.tcgplayer?.url))
        }
        library.storeMarkets(updates)
    }

    private func fetchedQuote(for lot: Lot, on card: RemoteCard) -> TCGPrice? {
        if let exact = card.priceMap[lot.variant], (exact.market ?? exact.best ?? 0) > 0 {
            return exact
        }
        if let folded = card.priceMap.first(where: { $0.key.caseInsensitiveCompare(lot.variant) == .orderedSame })?.value,
           (folded.market ?? folded.best ?? 0) > 0 {
            return folded
        }
        let priced = card.priceMap.values.filter { ($0.market ?? $0.best ?? 0) > 0 }
        if priced.count == 1 { return priced[0] }
        return nil
    }

    func loadMore() {
        guard canLoadMore, !isSearching, !isLoadingMore else { return }
        let plan = marketSearch
        let offset = nextOffset
        let generation = searchGeneration
        isLoadingMore = true
        loadMoreTask = Task {
            defer {
                if generation == searchGeneration {
                    isLoadingMore = false
                }
            }
            do {
                let (_, page) = try await api.search(query: query, plan: plan, from: offset)
                guard generation == searchGeneration else { return }
                var existing = Set(results.map(\.id))
                let fresh = page.data.filter { existing.insert($0.id).inserted }
                results.append(contentsOf: fresh)
                totalCount = page.totalCount
                nextOffset = page.nextOffset
                for card in fresh {
                    detailCache[card.id] = card
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == searchGeneration else { return }
                searchError = "Loaded \(results.count) of \(totalCount). TCGPlayer did not return the rest."
            }
        }
    }

    private func runSearch(_ text: String) async {
        searchGeneration += 1
        let generation = searchGeneration
        loadMoreTask?.cancel()
        isSearching = true
        isLoadingMore = false
        searchError = nil
        searchSummary = ""
        searchProgress = "Searching TCGPlayer…"
        selectedCardID = nil
        results = []
        totalCount = 0
        nextOffset = 0
        marketSearch = .empty
        hasSearched = false
        defer {
            if generation == searchGeneration {
                isSearching = false
                searchProgress = nil
            }
        }
        do {
            let (plan, page) = try await api.search(query: text)
            guard generation == searchGeneration else { return }
            marketSearch = plan
            nextOffset = page.nextOffset
            results = page.data
            totalCount = page.totalCount
            searchSummary = page.summary
            hasSearched = true
            searchError = nil
            for card in page.data {
                detailCache[card.id] = card
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == searchGeneration else { return }
            hasSearched = true
            searchError = (error as? LocalizedError)?.errorDescription
                ?? "Could not reach TCGPlayer."
        }
    }
}
