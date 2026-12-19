import SwiftUI

struct ResearchView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @AppStorage("PokemonTracker.searchGrid") private var gridMode = true
    @FocusState private var searchFocused: Bool
    @State private var highlighted: Int?
    @State private var popularSets: [CatalogSet] = []

    private let trending = ["Charizard", "Umbreon", "Pikachu", "Mewtwo", "Lugia", "Gengar", "Rayquaza", "Eevee"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .zIndex(10)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(ScreenBackground())
        .onAppear {
            session.ownedNames = Array(Set(library.lots.map(\.name))).sorted()
            if session.query.isEmpty && !Device.isPhone { searchFocused = true }
        }
        .onChange(of: session.focusSearchToken) { _, _ in
            searchFocused = true
        }
        .task {
            let all = await SetCatalog.shared.all()
            let english = all.filter { !$0.japanese && !$0.abbreviation.isEmpty && $0.abbreviation != "PR" }
            popularSets = Array(english.sorted { ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }.prefix(10))
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Text("Search")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if session.tradeOpen {
                    Button("View trade") { session.showTradeSheet() }
                        .buttonStyle(GoldButtonStyle())
                } else if session.bundleOpen {
                    Button("View bundle") { session.showBundleSheet() }
                        .buttonStyle(GoldButtonStyle())
                } else {
                    Button {
                        SoundFX.shared.play(.whoosh)
                        session.openTrade()
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    .buttonStyle(QuietButtonStyle())
                    Button {
                        SoundFX.shared.play(.whoosh)
                        session.openBundle()
                    } label: {
                        Label("Bundle", systemImage: "square.stack.3d.up")
                    }
                    .buttonStyle(GoldButtonStyle())
                }
            }
            if session.tradeOpen || session.bundleOpen {
                Text(researchSubtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            searchField
                .zIndex(5)
                .overlay(alignment: .topLeading) {
                    if showSuggestions {
                        suggestionList
                            .offset(y: 56)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }
                .animation(Motion.snappy, value: showSuggestions)

            filterBar
        }
    }

    private var showSuggestions: Bool {
        searchFocused && !session.suggestions.isEmpty && !session.query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(searchFocused ? Theme.gold : Theme.faint)
                .symbolEffect(.bounce, value: session.focusSearchToken)
            TextField("Cards, sets or numbers", text: Binding(
                get: { session.query },
                set: { value in
                    highlighted = nil
                    session.queryChanged(value)
                }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Theme.text)
            .focused($searchFocused)
            .submitLabel(.search)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .onSubmit { submit() }
            .onKeyPress(.downArrow) {
                guard showSuggestions else { return .ignored }
                let count = session.suggestions.count
                highlighted = min(count - 1, (highlighted ?? -1) + 1)
                SoundFX.shared.play(.tap)
                return .handled
            }
            .onKeyPress(.upArrow) {
                guard showSuggestions, let current = highlighted else { return .ignored }
                highlighted = current <= 0 ? nil : current - 1
                SoundFX.shared.play(.tap)
                return .handled
            }
            .onKeyPress(.escape) {
                if showSuggestions {
                    session.suggestions = []
                    return .handled
                }
                return .ignored
            }

            if session.isSearching {
                ProgressView()
                    .controlSize(.small)
                    .transition(.scale.combined(with: .opacity))
            }
            if !session.query.isEmpty {
                Button {
                    session.queryChanged("")
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.faint)
                }
                .buttonStyle(TapButtonStyle())
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(searchFocused ? Theme.gold.opacity(0.7) : Theme.lineStrong, lineWidth: searchFocused ? 1.5 : 1)
        )
        .overlay(alignment: .bottom) {
            if session.isSearching {
                SearchProgressBar()
                    .padding(.horizontal, 14)
                    .transition(.opacity)
            }
        }
        .shadow(color: Theme.gold.opacity(searchFocused ? 0.22 : 0), radius: 18)
        .animation(Motion.snappy, value: searchFocused)
        .animation(Motion.snappy, value: session.isSearching)
        .animation(Motion.snappy, value: session.query.isEmpty)
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(session.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    pick(suggestion)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: suggestion.kind.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.gold)
                            .frame(width: 18)
                        Text(suggestion.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(suggestion.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(highlighted == index ? Theme.goldDim : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in if inside { highlighted = index } }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(Theme.surface2.opacity(0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.lineStrong, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                viewToggles
                filterControls
            }
            .padding(.vertical, 2)
        }
        .animation(Motion.snappy, value: session.searchOptions)
    }

    @ViewBuilder
    private var filterControls: some View {
        kindPills
        languagePills
        sortAndSet
    }

    private var viewToggles: some View {

        HStack(spacing: 2) {
            viewToggle(grid: true, symbol: "square.grid.2x2")
            viewToggle(grid: false, symbol: "list.bullet")
        }
        .padding(3)
        .background(Color.white.opacity(0.045), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
    }

    private var kindPills: some View {
        SlidingPills(
            items: SearchOptions.Kind.allCases,
            selection: session.searchOptions.kind,
            title: \.title
        ) { kind in
            session.setSearchOptions { $0.kind = kind }
        }
    }

    private var languagePills: some View {
        SlidingPills(
            items: SearchOptions.Language.allCases,
            selection: session.searchOptions.language,
            title: \.title
        ) { language in
            session.setSearchOptions { $0.language = language }
        }
    }

    @ViewBuilder
    private var sortAndSet: some View {
        Menu {
            ForEach(SearchOptions.Sort.allCases) { sort in
                Button {
                    SoundFX.shared.play(.select)
                    session.setSearchOptions { $0.sort = sort }
                } label: {
                    Label(sort.title, systemImage: session.searchOptions.sort == sort ? "checkmark" : sort.symbol)
                }
            }
        } label: {
            Label(session.searchOptions.sort.title, systemImage: "arrow.up.arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.045), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))

        if let setName = session.searchOptions.setName {
            Button {
                SoundFX.shared.play(.tap)
                session.setSearchOptions { $0.setName = nil }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.down.right.fill")
                    Text(setName).lineLimit(1)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.accentGradient, in: Capsule())
            }
            .buttonStyle(TapButtonStyle(sound: nil))
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func viewToggle(grid: Bool, symbol: String) -> some View {
        Button {
            guard gridMode != grid else { return }
            SoundFX.shared.play(.toggle)
            withAnimation(Motion.snappy) { gridMode = grid }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(gridMode == grid ? Theme.ink : Theme.muted)
                .frame(width: 30, height: 24)
                .background {
                    if gridMode == grid { Capsule().fill(Theme.accentGradient) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(grid ? "Show as a grid" : "Show as a list")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let hasQuery = session.query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 || session.searchOptions.setName != nil
        if !hasQuery {
            discover
        } else if let error = session.searchError {
            messageBlock(symbol: "wifi.exclamationmark", title: "Search didn’t go through", message: error, tone: Theme.down)
        } else if session.results.isEmpty && session.isSearching {
            skeleton
        } else if session.hasSearched && session.results.isEmpty {
            messageBlock(
                symbol: "magnifyingglass",
                title: "No cards matched",
                message: "Try fewer words, a set code like EVS or OBF, or just the card number such as 4/102.",
                tone: Theme.muted
            )
        } else {
            results
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Text(countLabel)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.muted)
                .contentTransition(.numericText())
            if !session.searchSummary.isEmpty {
                Tag(text: session.searchSummary, color: Theme.gold)
            }
            if let correction = session.searchCorrection {
                HStack(spacing: 4) {
                    Text("Showing results for")
                        .foregroundStyle(Theme.faint)
                    Text(correction)
                        .foregroundStyle(Theme.text)
                        .fontWeight(.semibold)
                    Button("Use it") {
                        session.search(correction)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.gold)
                }
                .font(.system(size: 12))
            }
            Spacer()
        }
    }

    private var countLabel: String {
        let shown = session.results.count
        let total = session.totalCount
        if total > shown { return "\(shown) of \(total.formatted()) results" }
        return "\(shown) \(shown == 1 ? "result" : "results")"
    }

    @ViewBuilder
    private var setFacets: some View {
        let facets = session.searchFacets.sets.prefix(14)
        if facets.count > 1 && session.searchOptions.setName == nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(facets)) { facet in
                        Button {
                            SoundFX.shared.play(.select)
                            session.browseSet(facet.value)
                        } label: {
                            HStack(spacing: 5) {
                                Text(facet.value)
                                    .lineLimit(1)
                                Text("\(facet.count)")
                                    .foregroundStyle(Theme.faint)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.04), in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
                        }
                        .buttonStyle(TapButtonStyle(sound: nil))
                        .hoverHighlight(radius: 20)
                    }
                }
            }
        }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                statusLine
                setFacets
                if gridMode {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 10)], spacing: 14) {
                        ForEach(Array(session.results.enumerated()), id: \.element.id) { index, card in
                            ResultTile(
                                card: card,
                                owned: ownedCount(card),
                                selected: session.selectedCardID == card.id,
                                taking: session.tradeLines.contains { $0.card.id == card.id },
                                mode: tileMode,
                                index: index
                            )
                            .onAppear { loadMoreIfNeeded(index) }
                        }
                    }
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(session.results.enumerated()), id: \.element.id) { index, card in
                            ResultRow(
                                card: card,
                                owned: ownedCount(card),
                                selected: session.selectedCardID == card.id,
                                taking: session.tradeLines.contains { $0.card.id == card.id },
                                mode: tileMode,
                                index: index
                            )
                            .onAppear { loadMoreIfNeeded(index) }
                        }
                    }
                }
                if session.isLoadingMore {
                    HStack(spacing: 8) {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Text("Loading more")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 96)
            .opacity(session.isSearching ? 0.55 : 1)
            .animation(Motion.quick, value: session.isSearching)
        }
        .scrollDismissesKeyboard(.immediately)
        .modifier(RetractIslandOnScroll())
        .scrollContentBackground(.hidden)
        .onChange(of: session.selectedCardID) { _, id in
            guard let id, let card = session.results.first(where: { $0.id == id }) else { return }
            session.detailCache[id] = card
            session.rememberInventoryQuotes(using: library, cardIDs: [id])
        }
        .onAppear {
            session.rememberInventoryQuotes(using: library, cardIDs: Set(session.results.map(\.id)))
        }
        .onChange(of: session.results.map(\.id).joined(separator: "|")) { _, _ in
            session.rememberInventoryQuotes(using: library, cardIDs: Set(session.results.map(\.id)))
        }
    }

    private var skeleton: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 10)], spacing: 14) {
                ForEach(0..<12, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(height: 210, radius: 10)
                        SkeletonBlock(width: 120, height: 12)
                        SkeletonBlock(width: 80, height: 10)
                    }
                    .appear(index, step: 0.03)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 30)
        }
        .scrollDisabled(true)
    }

    private var discover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !session.recentSearches.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Eyebrow(text: "Recent")
                            Spacer()
                            Button("Clear") {
                                SoundFX.shared.play(.tap)
                                withAnimation(Motion.snappy) { session.clearRecentSearches() }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                        }
                        FlowChips(items: session.recentSearches, symbol: "clock.arrow.circlepath") { text in
                            session.search(text)
                        }
                    }
                    .appear(0)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Trending")
                    FlowChips(items: trending, symbol: "flame") { text in
                        session.search(text)
                    }
                }
                .appear(1)

                if !popularSets.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Newest sets")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                            ForEach(Array(popularSets.enumerated()), id: \.element.name) { index, set in
                                Button {
                                    SoundFX.shared.play(.select)
                                    session.browseSet(set.name)
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(set.abbreviation)
                                            .font(.system(size: 13, weight: .heavy, design: .rounded))
                                            .foregroundStyle(Theme.ink)
                                            .frame(width: 52, height: 40)
                                            .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(SetIndex.coreName(set.name).trimmingCharacters(in: .whitespaces))
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(Theme.text)
                                                .lineLimit(1)
                                            Text(set.releaseDate.map { String($0.prefix(4)) } ?? "")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Theme.faint)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(Theme.faint)
                                    }
                                    .cardSurface(padding: 10, radius: 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(TapButtonStyle(sound: nil))
                                .hoverLift()
                                .appear(index + 2)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow(text: "Search tips")
                    tip("Name, number and set together", "charizard base set 4/102")
                    tip("Set codes work", "evs umbreon · obf charizard · MEW")
                    tip("Rarity words narrow it", "151 sir · moonbreon alt art · ir")
                    tip("Language and sealed", "japanese pikachu · sealed 151")
                    tip("Paste a TCGplayer link", "tcgplayer.com/product/…")
                }
                .cardSurface(padding: 16, radius: 16)
                .appear(6)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 96)
        }
        .scrollDismissesKeyboard(.immediately)
        .modifier(RetractIslandOnScroll())
    }

    private func tip(_ title: String, _ example: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "lightbulb")
                .font(.system(size: 11))
                .foregroundStyle(Theme.gold)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.text)
            Text(example)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.faint)
        }
    }

    private func messageBlock(symbol: String, title: String, message: String, tone: Color) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(tone)
                .symbolEffect(.pulse)
            Text(title)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.text)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
        .transition(.opacity)
    }

    // MARK: Helpers

    private var tileMode: ResultTile.Mode {
        if session.tradeOpen { return .trade }
        if session.bundleOpen { return .bundle }
        return .collect
    }

    private func ownedCount(_ card: RemoteCard) -> Int {
        library.lots.filter { $0.cardID == card.id }.reduce(0) { $0 + $1.quantity }
    }

    private func loadMoreIfNeeded(_ index: Int) {
        if index >= session.results.count - 8 {
            session.loadMore()
        }
    }

    private func submit() {
        if showSuggestions, let highlighted, session.suggestions.indices.contains(highlighted) {
            pick(session.suggestions[highlighted])
            return
        }
        session.submitSearch()
    }

    private func pick(_ suggestion: SearchSuggestion) {
        SoundFX.shared.play(.select)
        highlighted = nil
        switch suggestion.kind {
        case .set:
            session.query = ""
            session.browseSet(suggestion.title)
        default:
            session.search(suggestion.title)
        }
    }

    private var researchSubtitle: String {
        if session.tradeOpen {
            return "Pick the cards you are taking. Switch to Inventory and choose Give this for the cards you are giving."
        }
        if session.bundleOpen {
            return "Add each card to the bundle. Its cost is its share of the bundle’s TCGplayer market value, multiplied by what you paid."
        }
        return "Every English and Japanese card and sealed product on TCGplayer."
    }
}

// MARK: - Result tile

struct ResultTile: View {
    enum Mode { case collect, bundle, trade }

    var card: RemoteCard
    var owned: Int
    var selected: Bool
    var taking: Bool
    var mode: Mode
    var index: Int

    @Environment(Session.self) private var session
    @State private var hovering = false
    @State private var bump = false

    var body: some View {
        let variant = VariantName.preferred(in: card.priceMap, rarity: card.rarity)
        let price = variant.flatMap { card.priceMap[$0]?.best }
        Button {
            SoundFX.shared.play(.select)
            if mode == .trade {
                session.addToTrade(card)
            } else {
                withAnimation(Motion.snappy) {
                    session.selectedCardID = selected ? nil : card.id
                    session.selectCardIfNeeded(card, selected: !selected)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                artwork
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.name)
                        .font(.system(size: Device.isPhone ? 11.5 : 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                    Text([card.set.name, card.numberLabel].joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(price.map(Money.usd) ?? "No price")
                            .figure(Device.isPhone ? 13 : 15, weight: .bold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(price == nil ? Theme.faint : Theme.text)
                        Spacer(minLength: 0)
                        if card.set.series == "Japan" {
                            Tag(text: "JP", color: Theme.premium)
                        }
                        if !Device.isPhone, let rarity = card.rarity, !rarity.isEmpty, rarity.count <= 14 {
                            Tag(text: rarity)
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 2)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected || taking ? Theme.goldDim : (hovering ? Color.white.opacity(0.05) : Color.white.opacity(0.02)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected || taking ? Theme.gold.opacity(0.8) : (hovering ? Theme.lineStrong : Theme.line), lineWidth: selected || taking ? 1.5 : 1)
            )
            .shadow(color: (selected || taking) ? Theme.gold.opacity(0.25) : .clear, radius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(hovering ? 1.02 : 1)
        .offset(y: hovering ? -3 : 0)
        .animation(Motion.snappy, value: hovering)
        .animation(Motion.snappy, value: selected)
        .onHover { hovering = $0 }
        .appear(index < 24 ? index : 99, step: 0.018)
        .contextMenu {
            Button("Add to collection") { session.beginAdd(card) }
            Button("Add to bundle") { session.addToBundle(card) }
            Button("Take in trade") { session.addToTrade(card) }
            if let raw = card.tcgplayer?.url, let url = URL(string: raw) {
                Divider()
                Link("Open on TCGplayer", destination: url)
            }
        }
    }

    private var artwork: some View {
        ZStack(alignment: .topLeading) {
            RemoteImage(url: URL(string: card.images?.large ?? card.images?.small ?? "")) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.surface2)
                    .shimmer()
            }
            .aspectRatio(0.716, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                // Sheen that sweeps across on hover.
                GeometryReader { geometry in
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.22), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geometry.size.width * 0.5)
                    .rotationEffect(.degrees(18))
                    .offset(x: hovering ? geometry.size.width * 1.2 : -geometry.size.width * 0.8)
                    .animation(hovering ? .easeOut(duration: 0.7) : .none, value: hovering)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(hovering ? 0.5 : 0.3), radius: hovering ? 14 : 6, y: hovering ? 8 : 3)

            if owned > 0 {
                CountBadge(count: owned)
                    .padding(6)
                    .transition(.scale.combined(with: .opacity))
            }

            if mode == .trade {
                Image(systemName: taking ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(taking ? Theme.gold : Color.white.opacity(0.7))
                    .shadow(color: .black.opacity(0.5), radius: 4)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                    .symbolEffect(.bounce, value: taking)
            } else {
                Button {
                    bump.toggle()
                    if mode == .bundle {
                        SoundFX.shared.play(.coin)
                        session.addToBundle(card)
                    } else {
                        SoundFX.shared.play(.press)
                        session.beginAdd(card)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: Device.isPhone ? 11 : 13, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: Device.isPhone ? 26 : 30, height: Device.isPhone ? 26 : 30)
                        .background(Theme.accentGradient, in: Circle())
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                        .symbolEffect(.bounce, value: bump)
                }
                .buttonStyle(TapButtonStyle(sound: nil))
                .help(mode == .bundle ? "Add to bundle" : "Add to collection")
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .topTrailing)
                .opacity(hovering || mode == .bundle || Device.isPhone ? 1 : 0)
                .scaleEffect(hovering || mode == .bundle || Device.isPhone ? 1 : 0.6)
                .animation(Motion.bouncy, value: hovering)
            }
        }
    }
}

// MARK: - Result row (list view)

struct ResultRow: View {
    var card: RemoteCard
    var owned: Int
    var selected: Bool
    var taking: Bool
    var mode: ResultTile.Mode
    var index: Int

    @Environment(Session.self) private var session

    var body: some View {
        let variant = VariantName.preferred(in: card.priceMap, rarity: card.rarity)
        let price = variant.flatMap { card.priceMap[$0]?.best }
        HStack(spacing: 12) {
            if mode == .trade {
                Image(systemName: taking ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(taking ? Theme.gold : Theme.faint)
            }
            CardThumb(urlString: card.images?.small, width: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(card.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                if owned > 0 {
                    Text("\(owned) in your collection")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.gold)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(price.map(Money.usd) ?? "No price")
                    .figure(15, weight: .semibold)
                    .foregroundStyle(Theme.text)
                if let variant {
                    Text(VariantName.display(variant))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
            }
            .frame(width: 120, alignment: .trailing)
            switch mode {
            case .trade:
                Text(taking ? "Taking" : "Take this")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            case .bundle:
                Button("Add to bundle") {
                    SoundFX.shared.play(.coin)
                    session.addToBundle(card)
                }
                .buttonStyle(GoldButtonStyle())
            case .collect:
                Button("Add") { session.beginAdd(card) }
                    .buttonStyle(GoldButtonStyle())
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected || taking ? Theme.goldDim : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(taking || selected ? Theme.gold.opacity(0.6) : Color.clear, lineWidth: 1)
        )
        .hoverHighlight(radius: 12)
        .contentShape(Rectangle())
        .onTapGesture {
            SoundFX.shared.play(.select)
            if mode == .trade {
                session.addToTrade(card)
            } else {
                withAnimation(Motion.snappy) {
                    session.selectedCardID = selected ? nil : card.id
                    session.selectCardIfNeeded(card, selected: !selected)
                }
            }
        }
        .appear(index < 24 ? index : 99, step: 0.012)
    }
}

// MARK: - Small pieces

private struct SearchProgressBar: View {
    @State private var phase: CGFloat = -0.4

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(Theme.accentGradient)
                .frame(width: geometry.size.width * 0.35, height: 2)
                .offset(x: phase * geometry.size.width)
        }
        .frame(height: 2)
        .clipped()
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { phase = 0.7 }
        }
    }
}

/// Chips that wrap onto as many lines as they need.
struct FlowChips: View {
    var items: [String]
    var symbol: String
    var action: (String) -> Void

    var body: some View {
        WrapLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button {
                    SoundFX.shared.play(.select)
                    action(item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.gold)
                        Text(item)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Theme.surface2, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
                }
                .buttonStyle(TapButtonStyle(sound: nil))
                .hoverLift(scale: 1.04, lift: 1)
            }
        }
    }
}

struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
