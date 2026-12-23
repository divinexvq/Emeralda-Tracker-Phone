import Foundation
import Observation
import SwiftUI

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
    var searchOptions = SearchOptions.standard
    var searchFacets = SearchFacets()
    var searchCorrection: String?
    var suggestions: [SearchSuggestion] = []
    var recentSearches: [String] = UserDefaults.standard.stringArray(forKey: "PokemonTracker.recentSearches") ?? []
    var focusSearchToken = 0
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
    var settingsOpen = false
    var lastActivity: AppSection = .sold

    private let api = PokemonAPI()
    private var searchTask: Task<Void, Never>?
    private var loadMoreTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var bannerTask: Task<Void, Never>?
    private var marketSearch = MarketSearch.empty
    private var nextOffset = 0
    private var suggestionTask: Task<Void, Never>?
    private var resultCache: [String: CachedSearch] = [:]
    private let firstPageSize = 60

    private struct CachedSearch {
        var date: Date
        var plan: MarketSearch
        var page: CardPage
        var results: [RemoteCard]
    }

    var canLoadMore: Bool {
        hasSearched && searchError == nil && totalCount > results.count && nextOffset < totalCount
    }

    var selectedCard: RemoteCard? {
        guard let selectedCardID else { return nil }
        if let cached = detailCache[selectedCardID] { return cached }
        return results.first { $0.id == selectedCardID }
    }

    func showBanner(_ text: String, error: Bool = false, sound: SoundFX.Effect? = nil) {
        SoundFX.shared.play(sound ?? (error ? .error : .notify))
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
        updateSuggestions(for: text)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 || searchOptions.setName != nil else {
            clearResults()
            return
        }
        if let cached = cachedSearch(trimmed) {
            apply(cached)
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            await runSearch(trimmed)
        }
    }

    func submitSearch() {
        searchTask?.cancel()
        loadMoreTask?.cancel()
        suggestions = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 || searchOptions.setName != nil else { return }
        rememberSearch(trimmed)
        Task { await runSearch(trimmed) }
    }

    /// Runs a search right away, e.g. from a suggestion or a recent search.
    func search(_ text: String) {
        query = text
        suggestions = []
        searchTask?.cancel()
        loadMoreTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 || searchOptions.setName != nil else {
            clearResults()
            return
        }
        rememberSearch(trimmed)
        if let cached = cachedSearch(trimmed) {
            apply(cached)
            return
        }
        Task { await runSearch(trimmed) }
    }

    /// Browse one set: clears the words and filters to that set.
    func browseSet(_ name: String) {
        searchOptions.setName = name
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchOptions.sort = words.isEmpty ? .priceHigh : .best
        search(query)
    }

    func setSearchOptions(_ change: (inout SearchOptions) -> Void) {
        var next = searchOptions
        change(&next)
        guard next != searchOptions else { return }
        searchOptions = next
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 || next.setName != nil else {
            clearResults()
            return
        }
        searchTask?.cancel()
        loadMoreTask?.cancel()
        if let cached = cachedSearch(trimmed) {
            apply(cached)
            return
        }
        Task { await runSearch(trimmed) }
    }

    func clearRecentSearches() {
        recentSearches = []
        UserDefaults.standard.removeObject(forKey: "PokemonTracker.recentSearches")
    }

    private func rememberSearch(_ text: String) {
        guard text.count >= 2 else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        recentSearches = Array(list.prefix(12))
        UserDefaults.standard.set(recentSearches, forKey: "PokemonTracker.recentSearches")
    }

    private func clearResults() {
        results = []
        totalCount = 0
        searchError = nil
        searchSummary = ""
        searchCorrection = nil
        searchFacets = SearchFacets()
        isSearching = false
        isLoadingMore = false
        searchProgress = nil
        hasSearched = false
        selectedCardID = nil
        nextOffset = 0
        marketSearch = .empty
    }

    private func cacheKey(_ text: String) -> String {
        let options = searchOptions
        return [text.lowercased(), options.language.rawValue, options.kind.rawValue, options.sort.rawValue, options.setName ?? ""].joined(separator: "|")
    }

    private func cachedSearch(_ text: String) -> CachedSearch? {
        guard let hit = resultCache[cacheKey(text)], Date().timeIntervalSince(hit.date) < 300 else { return nil }
        return hit
    }

    private func apply(_ cached: CachedSearch) {
        searchGeneration += 1
        marketSearch = cached.plan
        results = cached.results
        totalCount = cached.page.totalCount
        nextOffset = max(cached.page.nextOffset, cached.results.count)
        searchSummary = cached.page.summary
        searchFacets = cached.page.facets
        searchCorrection = cached.page.correction
        searchError = nil
        hasSearched = true
        isSearching = false
        searchProgress = nil
        for card in cached.results { detailCache[card.id] = card }
    }

    private func storeCache(_ text: String) {
        guard hasSearched, searchError == nil else { return }
        var page = CardPage(data: [], page: 1, pageSize: results.count, count: results.count, totalCount: totalCount, summary: searchSummary, nextOffset: nextOffset)
        page.facets = searchFacets
        page.correction = searchCorrection
        resultCache[cacheKey(text)] = CachedSearch(date: .now, plan: marketSearch, page: page, results: results)
        if resultCache.count > 40 {
            let oldest = resultCache.sorted { $0.value.date < $1.value.date }.prefix(10).map(\.key)
            for key in oldest { resultCache[key] = nil }
        }
    }

    // MARK: Suggestions

    private func updateSuggestions(for text: String) {
        suggestionTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        guard !trimmed.isEmpty else {
            suggestions = []
            return
        }
        var list: [SearchSuggestion] = []
        // Pokémon names: prefix first, then close spellings.
        let lastWord = lowered.split(separator: " ").last.map(String.init) ?? lowered
        let head = lowered.split(separator: " ").dropLast().joined(separator: " ")
        if lastWord.count >= 2 {
            let names = PokemonNames.englishNames
            var picked = names.filter { $0.lowercased().hasPrefix(lastWord) }
                .sorted { $0.count < $1.count }
            if picked.isEmpty && lastWord.count >= 4 {
                picked = names
                    .map { ($0, EditDistance.distance($0.lowercased(), lastWord, limit: 2)) }
                    .filter { $0.1 <= (lastWord.count <= 5 ? 1 : 2) }
                    .sorted { $0.1 < $1.1 }
                    .map(\.0)
            }
            for name in picked.prefix(4) where name.lowercased() != lastWord {
                let full = head.isEmpty ? name : "\(head) \(name)"
                list.append(SearchSuggestion(kind: .pokemon, title: full, detail: "Pokémon"))
            }
        }
        // Cards you already own.
        let owned = ownedNames.filter { $0.lowercased().contains(lowered) }.prefix(3)
        for name in owned {
            list.append(SearchSuggestion(kind: .owned, title: name, detail: "In your collection"))
        }
        // Recent searches.
        for recent in recentSearches where recent.lowercased().hasPrefix(lowered) && recent.lowercased() != lowered {
            list.append(SearchSuggestion(kind: .recent, title: recent, detail: "Recent"))
            if list.filter({ $0.kind == .recent }).count >= 2 { break }
        }
        suggestions = dedupe(list)
        suggestionTask = Task {
            let sets = await SetCatalog.shared.suggestions(for: trimmed)
            guard !Task.isCancelled, query == text else { return }
            let extra = sets.map { set -> SearchSuggestion in
                var parts: [String] = []
                if !set.abbreviation.isEmpty { parts.append(set.abbreviation) }
                if set.japanese { parts.append("Japanese") }
                if let date = set.releaseDate { parts.append(String(date.prefix(4))) }
                return SearchSuggestion(kind: .set, title: set.name, detail: parts.joined(separator: " · "))
            }
            suggestions = dedupe(suggestions + extra)
        }
    }

    var ownedNames: [String] = []

    private func dedupe(_ list: [SearchSuggestion]) -> [SearchSuggestion] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.kind.rawValue + $0.title.lowercased()).inserted }.prefix(9).map { $0 }
    }

    func selectCardIfNeeded(_ card: RemoteCard, selected: Bool) {
        guard selected else { return }
        detailCache[card.id] = card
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
        // Four requests at a time; prices land in batches so the screen redraws about once a second,
        // not once per card.
        let api = self.api
        var queue = ids
        var pending: [String: RemoteCard] = [:]
        var lastFlush = Date()
        func flush() {
            guard !pending.isEmpty else { return }
            for (id, card) in pending {
                detailCache[id] = card
                conditionCache[id] = nil
            }
            pending.removeAll()
            refreshLabel = "Updating \(updated + failed) of \(ids.count)"
            lastFlush = Date()
        }
        await withTaskGroup(of: (String, RemoteCard?).self) { group in
            var running = 0
            while !queue.isEmpty || running > 0 {
                while running < 4, !Task.isCancelled, let id = queue.popLast() {
                    running += 1
                    group.addTask {
                        (id, try? await api.card(id: id))
                    }
                }
                guard running > 0, let (id, card) = await group.next() else { break }
                running -= 1
                if let card {
                    pending[id] = card
                    fetched.insert(id)
                    updated += 1
                } else {
                    failed += 1
                }
                if Date().timeIntervalSince(lastFlush) > 1.0 { flush() }
            }
        }
        flush()
        for id in fetched where library.lots.contains(where: { $0.cardID == id && CardCondition.resolve($0.condition) != .nearMint }) {
            conditionCache[id] = nil
            await ensureConditions(cardID: id, language: listingLanguage(cardID: id))
        }
        persistInventoryQuotes(library: library, cardIDs: fetched)
        library.captureSnapshot()
        if failed == 0 {
            showBanner("Prices updated for \(updated) \(updated == 1 ? "card" : "cards").", sound: .refresh)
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
            showBanner("Price updated for \(card.name).", sound: .refresh)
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
            // 1st Edition and Unlimited copies are priced by the Windows app from their own sales; the price here mixes printings.
            if (lot.marketPrice ?? 0) > 0, lot.variant.hasPrefix("1stEdition") || lot.variant.hasPrefix("unlimited") { continue }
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
                let (_, page) = try await api.search(query: query, plan: plan, from: offset, limit: firstPageSize)
                guard generation == searchGeneration else { return }
                var existing = Set(results.map(\.id))
                let fresh = page.data.filter { existing.insert($0.id).inserted }
                results.append(contentsOf: fresh)
                totalCount = page.totalCount
                nextOffset = page.nextOffset
                for card in fresh {
                    detailCache[card.id] = card
                }
                storeCache(query.trimmingCharacters(in: .whitespacesAndNewlines))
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
        searchProgress = "Searching TCGplayer…"
        defer {
            if generation == searchGeneration {
                isSearching = false
                searchProgress = nil
            }
        }
        // A pasted TCGplayer link opens that product directly.
        if let productID = Self.productID(in: text) {
            do {
                let card = try await api.card(id: productID)
                guard generation == searchGeneration else { return }
                detailCache[card.id] = card
                results = [card]
                totalCount = 1
                nextOffset = 1
                searchSummary = "TCGplayer product \(productID)"
                searchFacets = SearchFacets()
                searchCorrection = nil
                hasSearched = true
                selectedCardID = card.id
                SoundFX.shared.play(.pop)
            } catch {
                guard generation == searchGeneration else { return }
                hasSearched = true
                searchError = "That TCGplayer link could not be opened."
            }
            return
        }
        do {
            let (plan, page) = try await api.search(query: text, from: 0, limit: firstPageSize, options: searchOptions)
            guard generation == searchGeneration else { return }
            withAnimation(Motion.smooth) {
                marketSearch = plan
                nextOffset = page.nextOffset
                results = page.data
                totalCount = page.totalCount
                searchSummary = page.summary
                searchFacets = page.facets
                searchCorrection = page.correction
                hasSearched = true
                searchError = nil
            }
            if let selectedCardID, !page.data.contains(where: { $0.id == selectedCardID }) {
                self.selectedCardID = nil
            }
            for card in page.data {
                detailCache[card.id] = card
            }
            ImageCache.shared.prefetch(page.data.prefix(24).compactMap { URL(string: $0.images?.small ?? "") })
            if !page.data.isEmpty { SoundFX.shared.play(.pop) }
            storeCache(text)
        } catch is CancellationError {
            return
        } catch {
            guard generation == searchGeneration else { return }
            hasSearched = true
            results = []
            totalCount = 0
            searchError = (error as? LocalizedError)?.errorDescription
                ?? "Could not reach TCGplayer."
        }
    }

    static func productID(in text: String) -> String? {
        let lowered = text.lowercased()
        guard let range = lowered.range(of: "tcgplayer.com/product/") else { return nil }
        let digits = lowered[range.upperBound...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }
}
