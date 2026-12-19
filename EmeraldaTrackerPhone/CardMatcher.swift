import CoreGraphics
import Foundation
import ImageIO

// Steps 2 to 4 of Photo ID: find TCGPlayer listings that fit what was read, score them out of 100,
// and load real prices for each printing. Prices are never estimated.

struct MatchWeights {
    var number = 30
    var name = 25
    var setCode = 10
    var copyright = 5
    var artwork = 15
    var hp = 5
    var moves = 5
    var stage = 5
    var languageMismatch = -15

    // TCGPlayer lists Japanese cards under English names, so the name is compared after translating it.
    // Attack names can't be compared.
    static let english = MatchWeights()
    static let japanese = MatchWeights(number: 30, name: 10, setCode: 20, copyright: 5, artwork: 20, hp: 10, moves: 0, stage: 5)
}

struct ProductFacts: Hashable, Sendable {
    var setCode = ""
    var hp = ""
    var stage = ""
    var moves: [String] = []
    var releaseYear: Int?
    var printings: [String] = []
    var languages: [String] = []
    var nearMintSKUs: [String: Int] = [:]
}

struct VersionPrice: Identifiable, Hashable, Sendable {
    var printing: String
    var market: Double?
    var marketUpdated: Date?
    var mid: Double?
    var low: Double?
    var listings = 0
    var id: String { printing }
}

struct CardMatch: Identifiable, Sendable {
    var card: RemoteCard
    var facts: ProductFacts
    var score: Int
    var reason: String
    var clues: [String]
    var unverified: [String]
    var versions: [VersionPrice]
    var suggestedVersion: String?
    var fetchedAt: Date
    var onTCGPlayer = true
    /// Shown instead of the score when you picked the card, or when only a saved photo identified it.
    var badge: String? = nil
    var id: String { card.id }

    var url: String {
        if onTCGPlayer { return card.tcgplayer?.url ?? "https://www.tcgplayer.com/product/\(card.id)" }
        let query = "\(card.name) \(card.number ?? "")".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return "https://www.tcgplayer.com/search/pokemon/product?q=\(query)"
    }
}

struct MatchOutcome: Sendable {
    var matches: [CardMatch]
    var message: String?
    // Non-English cards: English printings of the same Pokémon, closest artwork first.
    var equivalents: [CardMatch] = []
    var englishName = ""
    var englishNameSource = ""
}

// Points for the picture match, out of 100. "Details" is the share of set code, HP and copyright
// checks that agree, out of the ones that could be read.
struct PictureWeights {
    var artwork = 30
    // Extra artwork points for the closest image among the candidates, so near-identical reprints are split
    // by whichever official image the photo is nearest to. A gap of `closestGap` or more earns none.
    var closestArt = 20
    var closestGap: Float = 0.06
    var number = 25
    var name = 15
    var details = 10

    // CLIP similarity between a photo and the official image. Every Pokémon card shares a layout, so even
    // a different card with the same Pokémon scores about 0.88; the same card scores 0.92 or more.
    var sameArt: Float = 0.92
    var differentArt: Float = 0.78

    static let standard = PictureWeights()
}

struct CardMatcher: Sendable {
    private let api = PokemonAPI()

    func match(reading: CardReading, art: ArtPrint?, photo: CGImage? = nil, progress: @Sendable (String) async -> Void = { _ in }) async -> MatchOutcome {
        if let research = await matchByResearch(reading: reading, progress: progress) {
            guard let photo, let index = CardIndex.shared, let vector = index.embed(photo) else { return research }
            let similarities = index.similarities(to: vector)
            // A misread number can point Research at a different card. If the photo is clearly
            // closer to another card's artwork, ignore that search and match the picture.
            if researchFits(research, similarities: similarities, index: index) {
                let libraryBest = similarities.max() ?? 0
                guard let saved = CardMemory.shared.bestCard(for: vector, libraryBest: libraryBest) else { return research }
                return await preferSaved(saved, in: research, reading: reading, similarities: similarities, index: index, progress: progress)
            }
        }
        if let photo, let index = CardIndex.shared {
            await progress("Comparing the photo with \(index.cards.count.formatted()) cards…")
            if let vector = index.embed(photo) {
                let similarities = index.similarities(to: vector)
                let libraryBest = similarities.max() ?? 0
                let saved = CardMemory.shared.bestCard(for: vector, libraryBest: libraryBest)
                var outcome: MatchOutcome
                if reading.isForeign && !(reading.number.isEmpty && reading.name.isEmpty) {
                    outcome = await matchForeign(reading: reading, art: art, photo: photo, similarities: similarities, index: index, progress: progress)
                } else {
                    outcome = await matchByPicture(reading: reading, similarities: similarities, index: index, progress: progress)
                }
                if let saved {
                    outcome = await preferSaved(saved, in: outcome, reading: reading, similarities: similarities, index: index, progress: progress)
                }
                return outcome
            }
        }
        return await matchByText(reading: reading, art: art, nameHint: reading.englishName.isEmpty ? nil : reading.englishName, progress: progress)
    }

    /// Puts a card you confirmed, or picked from search, ahead of a weaker official-image match.
    /// Prices still come from TCGPlayer. The saved photo only chooses which card to ask for.
    private func preferSaved(_ hit: CardMemory.Hit, in outcome: MatchOutcome, reading: CardReading, similarities: [Float], index: CardIndex, progress: @Sendable (String) async -> Void) async -> MatchOutcome {
        var outcome = outcome
        let chosen: CardMatch?
        if let existing = takeExisting(&outcome, hit: hit) {
            chosen = existing
        } else {
            chosen = await buildSaved(hit, reading: reading, similarities: similarities, index: index, progress: progress)
        }
        guard let chosen else { return outcome }
        outcome.matches.insert(chosen, at: 0)
        if outcome.matches.count > 4 { outcome.matches = Array(outcome.matches.prefix(4)) }
        outcome.message = nil
        if outcome.englishName.isEmpty, !hit.example.name.isEmpty {
            outcome.englishName = hit.example.name
            outcome.englishNameSource = hit.example.pickedFromSearch ? "from a card you picked before" : "from a card you confirmed before"
        }
        return outcome
    }

    private func takeExisting(_ outcome: inout MatchOutcome, hit: CardMemory.Hit) -> CardMatch? {
        if let index = outcome.matches.firstIndex(where: { sameCard($0, hit.example) }) {
            return annotate(outcome.matches.remove(at: index), hit: hit)
        }
        if let index = outcome.equivalents.firstIndex(where: { sameCard($0, hit.example) }) {
            return annotate(outcome.equivalents.remove(at: index), hit: hit)
        }
        return nil
    }

    private func sameCard(_ match: CardMatch, _ example: CardMemory.Example) -> Bool {
        if let product = example.productID, !product.isEmpty, match.card.id == product { return true }
        guard !example.name.isEmpty, Fuzzy.fold(match.card.name) == Fuzzy.fold(example.name) else { return false }
        guard Fuzzy.similarity(Fuzzy.fold(match.card.set.name), Fuzzy.fold(example.setName)) >= 0.72 else { return false }
        guard let mine = NumberKey(example.number), let theirs = NumberKey(match.card.numberLabel) else { return example.number.isEmpty }
        return mine.collector == theirs.collector
    }

    private func annotate(_ match: CardMatch, hit: CardMemory.Hit) -> CardMatch {
        var match = match
        if !match.reason.hasPrefix("This matches a card you ") {
            match.reason = hit.sentence + " " + match.reason
        }
        let clue = String(format: "Saved photo: similarity %.2f", hit.similarity)
        if !match.clues.contains(clue) { match.clues.insert(clue, at: 0) }
        if let printing = savedPrinting(hit.example.printing, in: match.versions) {
            match.suggestedVersion = printing
        }
        return match
    }

    private func buildSaved(_ hit: CardMemory.Hit, reading: CardReading, similarities: [Float], index: CardIndex, progress: @Sendable (String) async -> Void) async -> CardMatch? {
        if let libraryID = hit.example.libraryID,
           let cardIndex = index.cards.firstIndex(where: { $0.id == libraryID }) {
            let similarity = cardIndex < similarities.count ? similarities[cardIndex] : 0
            let closest = max(similarities.max() ?? similarity, similarity)
            var candidate = scorePicture(index.cards[cardIndex], similarity: similarity, closest: closest, reading: reading)
            candidate.reason = hit.sentence + " " + candidate.reason
            candidate.clues.insert(String(format: "Saved photo: similarity %.2f", hit.similarity), at: 0)
            guard var match = await finish([candidate], reading: reading, progress: progress).first else { return nil }
            if let printing = savedPrinting(hit.example.printing, in: match.versions) {
                match.suggestedVersion = printing
            }
            return match
        }
        guard let productID = hit.example.productID, !productID.isEmpty else { return nil }
        await progress("Loading the card you confirmed before…")
        guard let card = try? await api.card(id: productID) else { return nil }
        let facts = await TCGFacts.facts(productID: card.id) ?? ProductFacts()
        let versions = await TCGFacts.versions(card: card, facts: facts)
        return CardMatch(
            card: card,
            facts: facts,
            score: 0,
            reason: hit.sentence,
            clues: [String(format: "Saved photo: similarity %.2f. Prices are loaded from TCGPlayer.", hit.similarity)],
            unverified: ["Matched from a photo you confirmed before. Check the set and number."],
            versions: versions,
            suggestedVersion: savedPrinting(hit.example.printing, in: versions) ?? (versions.count == 1 ? versions.first?.printing : nil),
            fetchedAt: .now,
            onTCGPlayer: true,
            badge: "Saved photo"
        )
    }

    private func savedPrinting(_ printing: String?, in versions: [VersionPrice]) -> String? {
        guard let printing, !printing.isEmpty else { return nil }
        return versions.first { $0.printing.caseInsensitiveCompare(printing) == .orderedSame }?.printing
    }

    // MARK: Non-English cards

    // The card itself is looked up on TCGPlayer (which lists Japanese cards under English names), and the
    // English printings of the same Pokémon with the closest artwork are shown as its English version.
    private func matchForeign(reading original: CardReading, art: ArtPrint?, photo: CGImage?, similarities: [Float], index: CardIndex, progress: @Sendable (String) async -> Void) async -> MatchOutcome {
        var reading = original
        if reading.englishName.isEmpty,
           let best = similarities.indices.max(by: { similarities[$0] < similarities[$1] }),
           similarities[best] >= PictureWeights.standard.differentArt {
            reading.englishName = index.cards[best].name
            reading.englishNameSource = "identified from the artwork (the name couldn’t be read)"
        }
        var outcome = await matchByText(reading: reading, art: art, nameHint: reading.englishName.isEmpty ? nil : reading.englishName, progress: progress)
        await progress("Finding the English version…")
        outcome.equivalents = await englishEquivalents(reading: reading, similarities: similarities, index: index, progress: progress)
        if let photo, let artMatch = await artRareMatch(photo: photo, reading: reading, similarities: similarities, index: index, progress: progress) {
            outcome.matches.removeAll { $0.card.id == artMatch.card.id }
            outcome.matches.insert(artMatch, at: 0)
            if outcome.matches.count > 3 { outcome.matches = Array(outcome.matches.prefix(3)) }
            outcome.equivalents.removeAll { $0.card.id == artMatch.card.id }
        }
        outcome.englishName = reading.englishName
        outcome.englishNameSource = reading.englishNameSource
        return outcome
    }

    // Japanese Art Rare (the letters AR) is the English Illustration Rare. Special Art Rare (SAR) is the
    // Special Illustration Rare. The full card compares poorly because the attacks are in Japanese, so this
    // compares only the picture above the attacks.
    private func artRareMatch(photo: CGImage, reading: CardReading, similarities: [Float], index: CardIndex, progress: @Sendable (String) async -> Void) async -> CardMatch? {
        guard let window = PhotoReader.artWindow(photo), let photoArt = index.embed(window) else { return nil }
        let code = reading.rarity.uppercased()
        let wantsSpecial = code.contains("SAR")
        let wantsArt = !wantsSpecial && code.contains("AR")
        let species = Self.speciesWords(reading.englishName)
        let sameSpecies: (IndexedCard) -> Bool = { card in
            !species.isEmpty && Self.contains(species, in: card.name)
        }
        var pool = index.cards.indices.filter( { sameSpecies(index.cards[$0]) })
        if pool.isEmpty {
            pool = Array(similarities.indices.sorted { similarities[$0] > similarities[$1] }.prefix(24))
        }
        pool.sort { similarities[$0] > similarities[$1] }
        let wantedRarity = wantsSpecial ? "Special Illustration Rare" : "Illustration Rare"
        var chosen: [Int] = Array(pool.prefix(6))
        chosen.append(contentsOf: pool.filter { index.cards[$0].rarity == wantedRarity }.prefix(10))
        if !wantsArt && !wantsSpecial {
            chosen.append(contentsOf: pool.filter { index.cards[$0].rarity == "Special Illustration Rare" }.prefix(4))
        }
        if let number = NumberKey(reading.number) {
            chosen.append(contentsOf: pool.filter { NumberKey(index.cards[$0].number)?.collector == number.collector })
        }
        var seen = Set<Int>()
        chosen = chosen.filter { seen.insert($0).inserted }
        let globalRares = similarities.indices
            .filter { index.cards[$0].rarity == wantedRarity }
            .sorted { similarities[$0] > similarities[$1] }
            .prefix(8)
        for cardIndex in globalRares where seen.insert(cardIndex).inserted {
            chosen.append(cardIndex)
        }
        guard !chosen.isEmpty else { return nil }

        await progress("Comparing the artwork above the attacks…")
        var scores: [(index: Int, similarity: Float)] = []
        for cardIndex in chosen {
            guard let vector = await artWindowVector(index.cards[cardIndex], index: index) else { continue }
            scores.append((cardIndex, cosine(photoArt, vector)))
        }
        guard let bestRare = scores.filter({ index.cards[$0.index].rarity == wantedRarity }).max(by: { $0.similarity < $1.similarity }) else { return nil }
        let bestOther = scores.filter {
            let rarity = index.cards[$0.index].rarity
            return rarity != "Illustration Rare" && rarity != "Special Illustration Rare"
        }.max(by: { $0.similarity < $1.similarity })
        let ahead = bestRare.similarity - (bestOther?.similarity ?? 0)
        let keep: Bool
        if wantsArt || wantsSpecial {
            keep = bestRare.similarity >= 0.84 && ahead >= -0.02
        } else {
            keep = bestRare.similarity >= 0.88 && ahead >= 0.03
        }
        guard keep else { return nil }

        let card = index.cards[bestRare.index]
        let full = similarities[bestRare.index]
        let closest = similarities.max() ?? full
        var candidate = scorePicture(card, similarity: full, closest: closest, reading: reading)
        let kind = wantsSpecial ? "Special Illustration Rare" : "Illustration Rare"
        let printed = wantsSpecial ? "Special Art Rare" : "Art Rare"
        candidate.reason = "The artwork above the attacks matches the \(kind). Japanese \(printed) cards use that picture."
        candidate.clues.insert(String(format: "Art window: similarity %.2f to %@ %@", bestRare.similarity, card.name, card.numberLabel), at: 0)
        candidate.notes.insert("Japanese \(printed). The English card with this artwork is the \(kind). Prices are for the TCGPlayer listing of that card.", at: 0)
        await progress("Loading the \(kind)…")
        guard var match = await finish([candidate], reading: reading, progress: progress).first else { return nil }
        if let japanese = await japanesePrinting(of: card), japanese.id != match.card.id {
            match.card = japanese
            match.facts = await TCGFacts.facts(productID: japanese.id) ?? match.facts
            match.versions = await TCGFacts.versions(card: japanese, facts: match.facts)
            match.suggestedVersion = suggestedVersion(match.versions.map(\.printing), reading: reading)
            match.fetchedAt = .now
            if japanese.images?.large == nil && japanese.images?.small == nil {
                match.card.images = RemoteImages(small: card.image, large: card.large)
            }
        }
        return match
    }

    private func artWindowVector(_ card: IndexedCard, index: CardIndex) async -> [Float]? {
        let raw = card.image.isEmpty ? card.large : card.image
        guard let url = URL(string: raw), let data = await TCGFacts.data(url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return index.embed(PhotoReader.artWindow(image) ?? image)
    }

    private func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum: Float = 0
        for index in a.indices { sum += a[index] * b[index] }
        return sum
    }

    /// TCGPlayer's Japanese listing of this picture, when it has one.
    private func japanesePrinting(of indexed: IndexedCard) async -> RemoteCard? {
        guard let (_, page) = try? await api.search(query: "\(indexed.name) \(indexed.number)", limit: 30) else { return nil }
        return page.data
            .filter { numberMatch(indexed.number, $0) >= 0.6 && nameMatch(indexed.name, $0) >= 0.99 && $0.set.series == "Japan" }
            .max {
                Fuzzy.similarity(Fuzzy.fold(indexed.set), Fuzzy.fold($0.set.name))
                    < Fuzzy.similarity(Fuzzy.fold(indexed.set), Fuzzy.fold($1.set.name))
            }
    }

    private func englishEquivalents(reading: CardReading, similarities: [Float], index: CardIndex, progress: @Sendable (String) async -> Void) async -> [CardMatch] {
        var english = reading
        english.name = reading.englishName
        english.language = "English"
        english.setCode = ""
        let species = Self.speciesWords(reading.englishName)
        var pool = species.isEmpty ? [] : index.cards.indices.filter { Self.contains(species, in: index.cards[$0].name) }
        if pool.isEmpty {
            pool = Array(similarities.indices.sorted { similarities[$0] > similarities[$1] }.prefix(12))
        }
        pool = Array(pool.sorted { similarities[$0] > similarities[$1] }.prefix(12))
        let closest = pool.map { similarities[$0] }.max() ?? 0
        var ranked = pool
            .map { scorePicture(index.cards[$0], similarity: similarities[$0], closest: closest, reading: english) }
            .sorted { $0.score > $1.score }
            .prefix(3)
            .map { candidate -> Candidate in
                var candidate = candidate
                candidate.reason = "English printing of \(reading.englishName.isEmpty ? "this Pokémon" : reading.englishName). " + candidate.reason
                candidate.notes.append("This is a separate English card, not your card. Japanese and English prints often share artwork but are priced separately.")
                return candidate
            }
        guard !ranked.isEmpty else { return [] }
        ranked = Array(ranked)
        return await finish(ranked, reading: english, progress: progress)
    }

    // Name words without forms, so "Alolan Vulpix ex" and "Misty's Psyduck" give ["vulpix"] and ["psyduck"].
    static func speciesWords(_ name: String) -> [String] {
        let forms: Set<String> = ["ex", "gx", "v", "vmax", "vstar", "break", "lv", "x", "y", "mega", "primal", "alolan", "galarian", "hisuian", "paldean",
                                  "dark", "light", "shining", "radiant", "team", "great", "lt", "imakuni", "prism", "star", "δ",
                                  "rapid", "single", "strike", "origin", "forme", "black", "white", "ultra", "bloodmoon",
                                  "wellspring", "hearthflame", "cornerstone", "mask", "surfing", "flying", "detective"]
        return words(name).filter { !forms.contains($0) && !$0.hasSuffix("'s") }
    }

    private static func contains(_ species: [String], in name: String) -> Bool {
        let all = words(name)
        guard all.count >= species.count else { return false }
        return (0...(all.count - species.count)).contains { Array(all[$0..<($0 + species.count)]) == species }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "." }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
    }

    // MARK: Picture match (cardexx approach)

    private struct Candidate {
        var card: IndexedCard
        var score: Int
        var reason: String
        var clues: [String]
        var notes: [String]
    }

    // The same search Research runs: name, number, set, and rarity go to TCGPlayer as filters,
    // and the results stay in that order. Artwork is only used when this search does not agree
    // with what was read.
    private func matchByResearch(reading: CardReading, progress: @Sendable (String) async -> Void) async -> MatchOutcome? {
        let query = researchQuery(reading)
        guard !query.isEmpty else { return nil }
        await progress("Searching TCGPlayer the same way as Research…")
        guard let (plan, page) = try? await api.search(query: query, limit: 8),
              let top = page.data.first,
              researchAgrees(top, plan: plan, reading: reading) else { return nil }
        await progress("Loading TCGPlayer prices…")
        var matches: [CardMatch] = []
        for card in page.data.prefix(3) {
            matches.append(await researchMatch(card, plan: plan, query: query, reading: reading))
        }
        return MatchOutcome(
            matches: matches,
            message: nil,
            englishName: listedName(reading),
            englishNameSource: reading.englishNameSource
        )
    }

    /// Name, number, set code, and rarity, written the way Research parses them.
    private func researchQuery(_ reading: CardReading) -> String {
        let name = cleanName(listedName(reading))
        guard !name.isEmpty || !reading.number.isEmpty else { return "" }
        var parts: [String] = []
        if !name.isEmpty { parts.append(name) }
        if !reading.number.isEmpty { parts.append(reading.number) }
        if !reading.setCode.isEmpty { parts.append(reading.setCode) }
        if !reading.setName.isEmpty, reading.setName.caseInsensitiveCompare(reading.setCode) != .orderedSame {
            parts.append(reading.setName)
        }
        let rarity = catalogRarity(reading.rarity)
        if !rarity.isEmpty { parts.append(rarity) }
        return parts.joined(separator: " ")
    }

    /// Printed codes (AR, SAR, a black circle) become the rarity names TCGPlayer filters on.
    private func catalogRarity(_ raw: String) -> String {
        var text = raw.lowercased()
        if let bracket = text.range(of: "(") { text = String(text[..<bracket.lowerBound]) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let codes = [
            "special illustration rare": "Special Illustration Rare",
            "special art rare": "Special Art Rare",
            "character super rare": "Character Super Rare",
            "illustration rare": "Illustration Rare",
            "character rare": "Character Rare",
            "double rare": "Double Rare",
            "ultra rare": "Ultra Rare",
            "hyper rare": "Hyper Rare",
            "super rare": "Super Rare",
            "secret rare": "Secret Rare",
            "art rare": "Art Rare",
            "circle": "Common",
            "diamond": "Uncommon",
            "star": "Rare",
            "sar": "Special Art Rare",
            "sir": "Special Illustration Rare",
            "csr": "Character Super Rare",
            "chr": "Character Rare",
            "rrr": "Ultra Rare",
            "ssr": "Secret Rare",
            "rr": "Double Rare",
            "ur": "Ultra Rare",
            "hr": "Hyper Rare",
            "sr": "Super Rare",
            "ar": "Art Rare",
            "ir": "Illustration Rare",
            "holo rare": "Holo Rare",
            "promo": "Promo",
            "uncommon": "Uncommon",
            "common": "Common",
            "holo": "Holo Rare",
            "rare": "Rare",
            "pr": "Promo",
            "c": "Common",
            "u": "Uncommon",
            "r": "Rare"
        ]
        return codes[text] ?? ""
    }

    /// True when the photo actually looks like the card Research returned.
    private func researchFits(_ outcome: MatchOutcome, similarities: [Float], index: CardIndex) -> Bool {
        guard let top = outcome.matches.first else { return false }
        let collector = NumberKey(top.card.numberLabel)?.collector
        let hits = index.cards.indices.filter { cardIndex in
            guard nameMatch(top.card.name, listed: index.cards[cardIndex].name) >= 0.99 else { return false }
            guard let collector else { return true }
            return NumberKey(index.cards[cardIndex].numberLabel)?.collector == collector
        }
        guard let similarity = hits.map({ similarities[$0] }).max() else { return true }
        guard let bestIndex = similarities.indices.max(by: { similarities[$0] < similarities[$1] }) else { return true }
        let best = similarities[bestIndex]
        let wanted = Self.speciesWords(top.card.name).filter { $0.contains { $0.isLetter } }
        let nearest = Self.speciesWords(index.cards[bestIndex].name).filter { $0.contains { $0.isLetter } }
        // Same Pokémon, different printing (an Art Rare against its regular card) stays with the search.
        // A different Pokémon that the photo is clearly closer to means the number was misread.
        if wanted != nearest, !nearest.isEmpty, best >= 0.84, similarity <= best - 0.03 { return false }
        return true
    }

    /// The top Research hit has to agree with each of name, number, and rarity that the query actually used.
    private func researchAgrees(_ card: RemoteCard, plan: MarketSearch, reading: CardReading) -> Bool {
        if plan.number == nil && plan.nameTokens.isEmpty { return false }
        if plan.number != nil && numberMatch(reading.number, card) < 0.6 { return false }
        if !plan.nameTokens.isEmpty && nameMatch(listedName(reading), card) == 0 { return false }
        if !plan.rarities.isEmpty {
            let rarity = card.rarity ?? ""
            if !plan.rarities.contains(where: { $0.caseInsensitiveCompare(rarity) == .orderedSame }) { return false }
        }
        return true
    }

    private func researchMatch(_ card: RemoteCard, plan: MarketSearch, query: String, reading: CardReading) async -> CardMatch {
        var card = card
        var facts = await TCGFacts.facts(productID: card.id) ?? ProductFacts()
        if reading.hasFirstEdition, !facts.printings.contains(where: { $0.localizedCaseInsensitiveContains("1st Edition") }),
           let first = await firstEditionProduct(like: card) {
            card = first.card
            facts = first.facts
        }
        let versions = await TCGFacts.versions(card: card, facts: facts)
        var clues = ["Research search: \(query)"]
        if !plan.summary.isEmpty { clues.append("Filters: \(plan.summary)") }
        let number = numberMatch(reading.number, card)
        if !reading.number.isEmpty {
            let listed = card.number.map { value in card.set.printedTotal.map { "\(value)/\($0)" } ?? value } ?? "none"
            clues.append("Number: read \(reading.number), listing \(listed)")
        }
        let readName = listedName(reading)
        if !readName.isEmpty { clues.append("Name: \(readName)") }
        if !plan.rarities.isEmpty { clues.append("Rarity: \(plan.rarities.joined(separator: ", "))") }
        var points = 0.0
        if number >= 1 { points += 40 } else if number >= 0.6 { points += 24 }
        let name = readName.isEmpty ? 0 : nameMatch(readName, card)
        points += name * 30
        if !plan.rarities.isEmpty { points += 20 }
        if plan.sets.contains(where: { $0.caseInsensitiveCompare(card.set.name) == .orderedSame }) { points += 10 }
        let score = Int(min(100, max(0, points)).rounded())
        return CardMatch(
            card: card,
            facts: facts,
            score: score,
            reason: "This is the card Research returns for \(query).",
            clues: clues,
            unverified: notes(card: card, facts: facts, reading: reading),
            versions: versions,
            suggestedVersion: suggestedVersion(versions.map(\.printing), reading: reading),
            fetchedAt: .now
        )
    }

    private func matchByPicture(reading: CardReading, similarities: [Float], index: CardIndex, progress: @Sendable (String) async -> Void) async -> MatchOutcome {
        let closest = similarities.indices.sorted { similarities[$0] > similarities[$1] }.prefix(12)
        let numbered = index.cards(numbered: reading.number).sorted { similarities[$0] > similarities[$1] }.prefix(12)
        let pool = Set(closest).union(numbered)
        let closestSimilarity = pool.map { similarities[$0] }.max() ?? 0
        var ranked = pool
            .map { scorePicture(index.cards[$0], similarity: similarities[$0], closest: closestSimilarity, reading: reading) }
            .sorted { $0.score > $1.score }
        ranked = Array(ranked.prefix(3))
        guard let best = ranked.first, best.score >= 20 else {
            return MatchOutcome(matches: [], message: "No card in the library looks like this photo. Make sure the card fills the frame, or type the name and number above and press Search again.")
        }

        return MatchOutcome(matches: await finish(ranked, reading: reading, progress: progress), message: nil)
    }

    // Adds reprint notes, finds each card on TCGPlayer and loads its prices.
    private func finish(_ ranked: [Candidate], reading: CardReading, progress: @Sendable (String) async -> Void) async -> [CardMatch] {
        var ranked = ranked
        for position in ranked.indices {
            let card = ranked[position].card
            let twins = ranked.filter {
                $0.card.id != card.id && $0.card.set != card.set
                    && Fuzzy.fold($0.card.name) == Fuzzy.fold(card.name)
                    && NumberKey($0.card.number)?.collector == NumberKey(card.number)?.collector
            }
            if !twins.isEmpty {
                let sets = Self.list(twins.map(\.card.set), joiner: "and")
                ranked[position].notes.insert("The same card is also printed in \(sets). Reprints look almost the same, so check the set symbol, the number’s total, and any anniversary stamp.", at: 0)
            }
        }

        await progress("Finding these cards on TCGPlayer…")
        let productIDs = await withTaskGroup(of: (String, String?).self) { group in
            for candidate in ranked {
                group.addTask { (candidate.card.id, await TCGLink.productID(for: candidate.card)) }
            }
            var found: [String: String] = [:]
            for await (id, product) in group { found[id] = product }
            return found
        }
        var matches: [CardMatch] = []
        for candidate in ranked {
            var match = await tcgMatch(for: candidate, productID: productIDs[candidate.card.id] ?? nil, reading: reading)
            if match.onTCGPlayer {
                await progress("Loading TCGPlayer prices for \(candidate.card.name)…")
                match.versions = await TCGFacts.versions(card: match.card, facts: match.facts)
                match.suggestedVersion = suggestedVersion(match.versions.map(\.printing), reading: reading)
            }
            match.fetchedAt = .now
            matches.append(match)
        }
        return matches
    }

    private func scorePicture(_ card: IndexedCard, similarity: Float, closest: Float, reading: CardReading, weights: PictureWeights = .standard) -> Candidate {
        var points = 0.0
        var hits: [(String, Int)] = []
        var misses: [String] = []
        var clues: [String] = []

        func clue(_ label: String, weight: Int, credit: Double, detail: String) {
            let earned = Double(weight) * credit
            points += earned
            clues.append("\(label): \(Int(earned.rounded()))/\(weight) · \(detail)")
            if credit >= 0.99 { hits.append((label.lowercased(), weight)) }
        }

        let art = Double(min(1, max(0, (similarity - weights.differentArt) / (weights.sameArt - weights.differentArt))))
        clue("Artwork", weight: weights.artwork, credit: art, detail: String(format: "similarity %.2f to the official image", similarity))
        if art < 0.3 { misses.append("the artwork looks different") }
        let gap = closest - similarity
        let nearest = art > 0 ? Double(max(0, 1 - gap / weights.closestGap)) : 0
        clue("Closest artwork", weight: weights.closestArt, credit: nearest,
             detail: gap <= 0.0005 ? "nearest official image of the candidates" : String(format: "%.3f behind the nearest candidate", gap))

        if reading.number.isEmpty {
            clue("Number", weight: weights.number, credit: 0, detail: "not read")
        } else {
            let credit = numberMatch(reading.number, listed: card.numberLabel)
            clue("Number", weight: weights.number, credit: credit, detail: "read \(reading.number), card is \(card.numberLabel)")
            if credit < 0.5 { misses.append("the number is different") }
            else if credit < 0.8 { misses.append("the number after the slash is different") }
        }

        if reading.name.isEmpty {
            clue("Name", weight: weights.name, credit: 0, detail: "not read")
        } else {
            let credit = nameMatch(reading.name, listed: card.name)
            clue("Name", weight: weights.name, credit: credit, detail: "read “\(reading.name)”, card is \(card.name)")
            if credit < 0.5 { misses.append("the name doesn’t match") }
        }

        var checks: [(String, Double)] = []
        if !reading.setCode.isEmpty && !card.code.isEmpty {
            checks.append(("set code \(reading.setCode) vs \(card.code)", setCodeMatch(reading.setCode, card.code)))
        }
        if !reading.hp.isEmpty && !card.hp.isEmpty {
            checks.append(("HP \(reading.hp) vs \(card.hp)", reading.hp == card.hp ? 1 : 0))
        }
        if reading.mentionsWizards || !reading.copyrightYear.isEmpty {
            let era = copyrightMatch(reading, releaseYear: card.year)
            checks.append(("copyright: \(era.detail)", era.credit))
        }
        if checks.isEmpty {
            clue("Details", weight: weights.details, credit: 0, detail: "set code, HP and copyright not read")
        } else {
            let credit = checks.map(\.1).reduce(0, +) / Double(checks.count)
            clue("Details", weight: weights.details, credit: credit, detail: checks.map { "\($0.0) \($0.1 >= 0.99 ? "✓" : "✗")" }.joined(separator: "; "))
            if let miss = checks.first(where: { $0.1 == 0 }) { misses.append("the \(miss.0.components(separatedBy: " ").prefix(2).joined(separator: " ")) differs") }
        }

        let score = Int(min(100, max(0, points)).rounded())
        return Candidate(card: card, score: score, reason: reason(hits: hits, misses: misses, score: score), clues: clues, notes: [])
    }

    /// Finds the TCGPlayer product for a library card and loads its printings.
    private func tcgMatch(for candidate: Candidate, productID: String?, reading: CardReading) async -> CardMatch {
        let indexed = candidate.card
        var remote: RemoteCard?
        if let productID {
            remote = try? await api.card(id: productID)
        }
        if remote == nil {
            remote = await searchProduct(for: indexed)
        }
        guard var card = remote else {
            let offline = RemoteCard(
                id: indexed.id, name: indexed.name, number: indexed.number, rarity: indexed.rarity,
                set: RemoteSet(id: indexed.setID, name: indexed.set, series: indexed.series, releaseDate: nil, printedTotal: indexed.total, images: nil),
                images: RemoteImages(small: indexed.image, large: indexed.large), tcgplayer: nil, cardmarket: nil
            )
            return CardMatch(card: offline, facts: ProductFacts(), score: candidate.score, reason: candidate.reason, clues: candidate.clues,
                             unverified: candidate.notes + ["Couldn’t find this card on TCGPlayer, so there are no prices. The link searches TCGPlayer instead."],
                             versions: [], suggestedVersion: nil, fetchedAt: .now, onTCGPlayer: false)
        }
        var facts = await TCGFacts.facts(productID: card.id) ?? ProductFacts()
        if reading.hasFirstEdition, !facts.printings.contains(where: { $0.localizedCaseInsensitiveContains("1st Edition") }),
           let first = await firstEditionProduct(like: card) {
            card = first.card
            facts = first.facts
        }
        if card.images?.large == nil && card.images?.small == nil {
            card.images = RemoteImages(small: indexed.image, large: indexed.large)
        }
        let notes = candidate.notes + notes(card: card, facts: facts, reading: reading)
        return CardMatch(card: card, facts: facts, score: candidate.score, reason: candidate.reason, clues: candidate.clues,
                         unverified: notes, versions: [], suggestedVersion: nil, fetchedAt: .now)
    }

    private func searchProduct(for indexed: IndexedCard) async -> RemoteCard? {
        guard let (_, page) = try? await api.search(query: "\(indexed.name) \(indexed.number)", limit: 30) else { return nil }
        let setName = Fuzzy.fold(indexed.set)
        func setSimilarity(_ card: RemoteCard) -> Double { Fuzzy.similarity(setName, Fuzzy.fold(card.set.name)) }
        return page.data
            .filter {
                numberMatch(indexed.numberLabel, $0) >= 1 && nameMatch(indexed.name, $0) >= 0.99
                    && $0.set.series != "Japan" && !$0.name.contains("(") && setSimilarity($0) >= 0.4
            }
            .max { setSimilarity($0) < setSimilarity($1) }
    }

    // 1st Edition Base Set cards are their own TCGPlayer product (Base Set (Shadowless)).
    private func firstEditionProduct(like card: RemoteCard) async -> (card: RemoteCard, facts: ProductFacts)? {
        let number = card.number.map { n in card.set.printedTotal.map { "\(n)/\($0)" } ?? n } ?? ""
        guard let (_, page) = try? await api.search(query: "\(card.name) \(number)", limit: 30) else { return nil }
        for other in page.data where other.id != card.id && numberMatch(number, other) >= 1 && nameMatch(card.name, other) >= 1 {
            if let facts = await TCGFacts.facts(productID: other.id),
               facts.printings.contains(where: { $0.localizedCaseInsensitiveContains("1st Edition") }) {
                return (other, facts)
            }
        }
        return nil
    }

    // MARK: Text match (fallback for non-English cards, or when the picture library is missing)

    private func matchByText(reading: CardReading, art: ArtPrint?, nameHint: String?, progress: @Sendable (String) async -> Void) async -> MatchOutcome {
        var queries = searchQueries(reading)
        if let nameHint, !reading.number.isEmpty {
            queries.insert("\(nameHint) \(reading.number)", at: 0)
        }
        guard !queries.isEmpty else {
            return MatchOutcome(matches: [], message: "Not enough was read to search. Type the card name or number above, then press Search again.")
        }
        await progress("Searching TCGPlayer…")
        var pool: [RemoteCard] = []
        var failures = 0
        for query in queries {
            do {
                let (_, page) = try await api.search(query: query, limit: 30)
                pool.append(contentsOf: page.data)
            } catch {
                failures += 1
            }
        }
        if failures == queries.count {
            return MatchOutcome(matches: [], message: "Couldn’t reach TCGPlayer. Check your internet connection, then press Search again.")
        }
        var seen = Set<String>()
        pool = pool.filter { seen.insert($0.id).inserted }
        guard !pool.isEmpty else {
            return MatchOutcome(matches: [], message: "TCGPlayer had no card that fits what was read. Check the name and number above, then press Search again.")
        }

        let weights = reading.isJapanese ? MatchWeights.japanese : MatchWeights.english
        let shortlist = pool
            .map { ($0, quickScore($0, reading: reading, weights: weights)) }
            .sorted { $0.1 > $1.1 }
            .prefix(6)
            .map(\.0)

        await progress("Comparing \(shortlist.count) possible cards…")
        var scored: [CardMatch] = []
        for card in shortlist {
            let facts = await TCGFacts.facts(productID: card.id)
            let artDistance = await artDistance(card, to: art)
            scored.append(score(card, facts: facts, artDistance: artDistance, reading: reading, weights: weights))
        }
        scored.sort { $0.score > $1.score }
        var top = Array(scored.prefix(3))

        for index in top.indices {
            let card = top[index].card
            let twins = top.filter { other in
                other.id != card.id && other.card.set.name != card.set.name
                    && numberMatch(other.card.number.map { n in other.card.set.printedTotal.map { "\(n)/\($0)" } ?? n } ?? "", card) >= 1
                    && nameMatch(other.card.name, card) >= 1
            }
            if !twins.isEmpty {
                let sets = Self.list(twins.map(\.card.set.name), joiner: "and")
                top[index].unverified.insert("The same card is also listed in \(sets). Reprints look almost the same, so check the set symbol and any anniversary stamp.", at: 0)
            }
        }

        await progress("Loading TCGPlayer prices…")
        for index in top.indices {
            top[index].versions = await TCGFacts.versions(card: top[index].card, facts: top[index].facts)
            top[index].fetchedAt = .now
            top[index].suggestedVersion = suggestedVersion(top[index].versions.map(\.printing), reading: reading)
        }
        return MatchOutcome(matches: top, message: nil)
    }

    // MARK: Searching

    // TCGPlayer lists every card, Japanese ones included, under its English name.
    private func listedName(_ reading: CardReading) -> String {
        reading.isForeign ? reading.englishName : reading.name
    }

    func searchQueries(_ reading: CardReading) -> [String] {
        let name = cleanName(listedName(reading))
        let number = reading.number
        var queries: [String] = []
        if !name.isEmpty && !number.isEmpty { queries.append("\(name) \(number)") }
        if !number.isEmpty {
            if !reading.setCode.isEmpty { queries.append("\(reading.setCode) \(number)") }
            queries.append(number)
        }
        if !name.isEmpty { queries.append(name) }
        var seen = Set<String>()
        return queries.filter { seen.insert($0.lowercased()).inserted }
    }

    private func cleanName(_ name: String) -> String {
        name.replacingOccurrences(of: "[^\\p{L}\\p{N}' -]", with: " ", options: .regularExpression)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private func quickScore(_ card: RemoteCard, reading: CardReading, weights: MatchWeights) -> Double {
        var total = numberMatch(reading.number, card) * Double(weights.number)
        total += nameMatch(listedName(reading), card) * Double(max(weights.name, 10))
        if !reading.setCode.isEmpty, card.set.name.lowercased().hasPrefix(reading.setCode.lowercased()) {
            total += Double(weights.setCode)
        }
        if reading.isJapanese == (card.set.series == "Japan") { total += 5 }
        return total
    }

    // MARK: Scoring

    private func score(_ card: RemoteCard, facts: ProductFacts?, artDistance: Float?, reading: CardReading, weights: MatchWeights) -> CardMatch {
        var points = 0.0
        var hits: [(String, Int)] = []
        var misses: [String] = []
        var clues: [String] = []
        var unverified: [String] = []
        let facts = facts ?? ProductFacts()

        func clue(_ label: String, weight: Int, credit: Double, detail: String) {
            guard weight != 0 else { return }
            let earned = Double(weight) * credit
            points += earned
            clues.append("\(label): \(Int(earned.rounded()))/\(weight) · \(detail)")
            if credit >= 0.99 { hits.append((label == "HP" ? label : label.lowercased(), weight)) }
        }

        let number = numberMatch(reading.number, card)
        let listedNumber = card.number.map { number in card.set.printedTotal.map { "\(number)/\($0)" } ?? number } ?? "none"
        if reading.number.isEmpty {
            clue("Number", weight: weights.number, credit: 0, detail: "not read")
        } else {
            clue("Number", weight: weights.number, credit: number, detail: "read \(reading.number), listing \(listedNumber)")
            if number < 0.5 { misses.append("the number is different") }
        }

        if weights.name > 0 {
            let readName = listedName(reading)
            let name = nameMatch(readName, card)
            if readName.isEmpty {
                clue("Name", weight: weights.name, credit: 0, detail: reading.name.isEmpty ? "not read" : "couldn’t translate “\(reading.name)”")
            } else {
                clue("Name", weight: weights.name, credit: name, detail: reading.isForeign ? "read “\(reading.name)” = \(readName)" : "read “\(reading.name)”")
                if name < 0.5 { misses.append("the name doesn’t match") }
                else if name < 0.99 { hits.append(("name (allowing for a small misread)", weights.name / 2)) }
            }
        }

        if !reading.setCode.isEmpty {
            let credit = setCodeMatch(reading.setCode, facts.setCode)
            clue("Set code", weight: weights.setCode, credit: credit, detail: "read \(reading.setCode), listing \(facts.setCode.isEmpty ? "unknown" : facts.setCode)")
            if credit == 0 && !facts.setCode.isEmpty { misses.append("the set code is different") }
        } else if reading.hasFirstEdition {
            let has = facts.printings.contains { $0.localizedCaseInsensitiveContains("1st Edition") }
            clue("1st Edition stamp", weight: weights.setCode, credit: has ? 1 : 0, detail: has ? "this listing has a 1st Edition version" : "this listing has no 1st Edition version")
            if !has { misses.append("this listing has no 1st Edition version") }
        } else {
            clue("Set code", weight: weights.setCode, credit: 0, detail: "none printed or not readable")
        }

        let era = copyrightMatch(reading, releaseYear: facts.releaseYear)
        clue("Copyright line", weight: weights.copyright, credit: era.credit, detail: era.detail)

        if let artDistance {
            let credit = artCredit(artDistance)
            clue("Artwork", weight: weights.artwork, credit: credit, detail: String(format: "difference %.2f", artDistance))
            if credit < 0.3 { misses.append("the artwork looks different") }
        } else {
            clue("Artwork", weight: weights.artwork, credit: 0, detail: "couldn’t compare")
        }

        if !reading.hp.isEmpty && !facts.hp.isEmpty {
            clue("HP", weight: weights.hp, credit: reading.hp == facts.hp ? 1 : 0, detail: "read \(reading.hp), listing \(facts.hp)")
            if reading.hp != facts.hp { misses.append("the HP is different") }
        } else {
            clue("HP", weight: weights.hp, credit: 0, detail: reading.hp.isEmpty ? "not read" : "not listed")
        }

        if weights.moves > 0 {
            let moves = movesMatch(reading, facts: facts)
            clue("Attacks", weight: weights.moves, credit: moves.credit, detail: moves.detail)
        }

        if let stage = reading.subtypes.first(where: { ["Basic", "Stage 1", "Stage 2"].contains($0) }), !facts.stage.isEmpty {
            let same = stage.caseInsensitiveCompare(facts.stage) == .orderedSame
            clue("Stage", weight: weights.stage, credit: same ? 1 : 0, detail: "read \(stage), listing \(facts.stage)")
        } else {
            clue("Stage", weight: weights.stage, credit: 0, detail: "not compared")
        }

        let listingJapanese = card.set.series == "Japan"
        if !reading.language.isEmpty, reading.isJapanese != listingJapanese {
            points += Double(weights.languageMismatch)
            clues.append("Language: \(weights.languageMismatch) · photo looks \(reading.language), listing is \(listingJapanese ? "Japanese" : "English")")
            misses.append("the language is different")
        }

        unverified.append(contentsOf: notes(card: card, facts: facts, reading: reading))
        let final = Int(min(100, max(0, points)).rounded())
        return CardMatch(
            card: card,
            facts: facts,
            score: final,
            reason: reason(hits: hits, misses: misses, score: final),
            clues: clues,
            unverified: unverified,
            versions: [],
            suggestedVersion: nil,
            fetchedAt: .now
        )
    }

    private func reason(hits: [(String, Int)], misses: [String], score: Int) -> String {
        let named = hits.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
        var text: String
        if named.isEmpty {
            text = "Few printed details line up with this listing"
        } else if named.count == 1 {
            text = "The \(named[0]) matches"
        } else {
            text = "The \(named.dropLast().joined(separator: ", ")) and \(named.last!) match"
        }
        if let miss = misses.first {
            text += ", but \(miss)"
        }
        return text + "."
    }

    private func notes(card: RemoteCard, facts: ProductFacts, reading: CardReading) -> [String] {
        var notes: [String] = []
        if facts.printings.count > 1 {
            notes.append("The photo can’t show whether it’s \(Self.list(facts.printings, joiner: "or")). Pick the version that matches your card.")
        }
        if facts.printings.contains(where: { $0.localizedCaseInsensitiveContains("1st Edition") }) && !reading.hasFirstEdition {
            notes.append("No 1st Edition stamp was found. It sits on the left, under the artwork. Check for it in hand.")
        }
        if card.set.name.localizedCaseInsensitiveContains("Base Set") && !card.set.name.contains("2") {
            notes.append("Shadowless and Unlimited Base Set look almost the same. Shadowless has no drop shadow on the right edge of the art box.")
        }
        if let special = card.name.range(of: "\\(([^)]+)\\)", options: .regularExpression) {
            let label = card.name[special].trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            notes.append("This listing is a special version (\(label)). Check your card has that marking.")
        }
        var notListed: [String] = []
        if !reading.illustrator.isEmpty { notListed.append("illustrator (\(reading.illustrator))") }
        if !reading.regulationMark.isEmpty { notListed.append("corner letter (\(reading.regulationMark))") }
        if !notListed.isEmpty {
            notes.append("TCGPlayer doesn’t list the \(notListed.joined(separator: " or ")), so that wasn’t checked.")
        }
        if reading.isJapanese || (!reading.language.isEmpty && reading.language != "English") {
            notes.append("Matched on number, set code, and artwork. TCGPlayer mostly lists English cards and doesn’t sell every \(reading.language.isEmpty ? "non-English" : reading.language) printing.")
        }
        return notes
    }

    static func list(_ items: [String], joiner: String) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " \(joiner) " + items.last!
    }

    private func suggestedVersion(_ printings: [String], reading: CardReading) -> String? {
        if printings.count == 1 { return printings.first }
        if reading.hasFirstEdition, let first = printings.first(where: { $0.localizedCaseInsensitiveContains("1st Edition") }) {
            return first
        }
        let finish = reading.finish
        if finish.localizedCaseInsensitiveContains("reverse"),
           let reverse = printings.first(where: { $0.localizedCaseInsensitiveContains("reverse") }) {
            return reverse
        }
        if finish.localizedCaseInsensitiveContains("holo"),
           let holo = printings.first(where: { $0.localizedCaseInsensitiveContains("holo") && !$0.localizedCaseInsensitiveContains("reverse") }) {
            return holo
        }
        return nil
    }

    // MARK: Clue checks

    struct NumberKey: Equatable {
        var collector: String
        var total: String?

        init?(_ raw: String) {
            let parts = raw.split(separator: "/", maxSplits: 1).map { Self.key(String($0)) }
            guard let first = parts.first, !first.isEmpty else { return nil }
            collector = first
            total = parts.count > 1 ? parts[1] : nil
        }

        private static func key(_ text: String) -> String {
            var result = ""
            var digits = ""
            for character in text.lowercased() where character.isLetter || character.isNumber {
                if character.isNumber {
                    digits.append(character)
                } else {
                    if !digits.isEmpty {
                        result += String(Int(digits) ?? 0)
                        digits = ""
                    }
                    result.append(character)
                }
            }
            if !digits.isEmpty { result += String(Int(digits) ?? 0) }
            return result
        }
    }

    func numberMatch(_ read: String, _ card: RemoteCard) -> Double {
        guard let raw = card.number, !raw.isEmpty else { return 0 }
        return numberMatch(read, listed: card.set.printedTotal.map { "\(raw)/\($0)" } ?? raw)
    }

    func numberMatch(_ read: String, listed: String) -> Double {
        guard let mine = NumberKey(read), let theirs = NumberKey(listed) else { return 0 }
        guard mine.collector == theirs.collector else { return 0 }
        if mine.total == theirs.total { return 1 }
        if theirs.total == nil { return 0.9 }
        return 0.6
    }

    func nameMatch(_ read: String, _ card: RemoteCard) -> Double {
        nameMatch(read, listed: card.name)
    }

    func nameMatch(_ read: String, listed name: String) -> Double {
        let mine = Fuzzy.fold(read)
        guard !mine.isEmpty else { return 0 }
        var listed = name
        if let dash = listed.range(of: "\\s+-\\s+[A-Za-z]*\\d.*$", options: .regularExpression) {
            listed.removeSubrange(dash)
        }
        listed = listed.replacingOccurrences(of: "\\s*\\([^)]*\\)", with: "", options: .regularExpression)
        let theirs = Fuzzy.fold(listed)
        let similarity = Fuzzy.similarity(mine, theirs)
        if similarity >= 0.99 { return 1 }
        return similarity >= 0.75 ? similarity : 0
    }

    private func setCodeMatch(_ read: String, _ listed: String) -> Double {
        guard !listed.isEmpty else { return 0 }
        func fold(_ text: String) -> String {
            String(text.lowercased().map { character -> Character in
                switch character {
                case "o": return "0"
                case "i", "l": return "1"
                default: return character
                }
            })
        }
        let mine = fold(read)
        let theirs = fold(listed)
        if mine == theirs { return 1 }
        if mine.count >= 3 && Fuzzy.distance(mine, theirs) <= 1 { return 0.7 }
        return 0
    }

    private func copyrightMatch(_ reading: CardReading, releaseYear: Int?) -> (credit: Double, detail: String) {
        guard let release = releaseYear else { return (0, "release year not listed") }
        if reading.mentionsWizards {
            return release <= 2003 ? (1, "Wizards of the Coast print, listing from \(release)") : (0, "Wizards print, but listing is from \(release)")
        }
        guard let year = Int(reading.copyrightYear) else { return (0, "not read") }
        if abs(release - year) <= 1 { return (1, "©\(year), listing from \(release)") }
        if year >= 2004 { return (0, "©\(year), listing from \(release)") }
        if release >= 2004 { return (0.7, "©\(year) with no Wizards line can be a later reprint, listing from \(release)") }
        return (0.3, "©\(year) with no Wizards line, but the listing is a \(release) original")
    }

    private func movesMatch(_ reading: CardReading, facts: ProductFacts) -> (credit: Double, detail: String) {
        guard !facts.moves.isEmpty else { return (0, "none listed") }
        let read = (reading.attacks + reading.abilities).map(Fuzzy.fold)
        let text = Fuzzy.fold(reading.rawText.joined(separator: " "))
        let found = facts.moves.filter { move in
            let folded = Fuzzy.fold(move)
            guard folded.count >= 3 else { return false }
            return text.contains(folded) || read.contains { Fuzzy.similarity($0, folded) >= 0.75 }
        }
        let credit = Double(found.count) / Double(facts.moves.count)
        return (credit, found.isEmpty ? "listing has \(facts.moves.joined(separator: ", "))" : "found \(found.joined(separator: ", "))")
    }

    // Feature print distances: about 0.5 or less for the same art, 0.9 and up for different art.
    func artCredit(_ distance: Float) -> Double {
        let best: Float = 0.45
        let worst: Float = 0.95
        if distance <= best { return 1 }
        if distance >= worst { return 0 }
        return Double((worst - distance) / (worst - best))
    }

    private func artDistance(_ card: RemoteCard, to art: ArtPrint?) async -> Float? {
        guard let art, let raw = card.images?.large ?? card.images?.small, let url = URL(string: raw) else { return nil }
        guard let data = await TCGFacts.data(url) else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let theirs = PhotoReader.artPrint(image) else { return nil }
        return art.distance(to: theirs)
    }
}

// MARK: Library card to TCGPlayer product

// pokemontcg.io redirects each card id to its TCGPlayer product. Answers are kept so each card is only looked up once.
enum TCGLink {
    private final class StopRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func productID(for card: IndexedCard) async -> String? {
        let key = "photoID.tcgplayer.\(card.id)"
        if let cached = UserDefaults.standard.string(forKey: key) { return cached }
        guard let escaped = card.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://prices.pokemontcg.io/tcgplayer/\(escaped)") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        for attempt in 0..<2 {
            if let (_, response) = try? await URLSession.shared.data(for: request, delegate: StopRedirects()),
               let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
               let range = location.range(of: "product/(\\d+)", options: .regularExpression) {
                let id = String(location[range].dropFirst("product/".count))
                UserDefaults.standard.set(id, forKey: key)
                return id
            }
            try? await Task.sleep(for: .milliseconds(600 * (attempt + 1)))
        }
        return nil
    }
}

// MARK: TCGPlayer product details and prices

enum TCGFacts {
    private static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"

    static func data(_ url: URL, method: String = "GET", body: Data? = nil) async -> Data? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 30
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.tcgplayer.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.tcgplayer.com/", forHTTPHeaderField: "Referer")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for attempt in 0..<3 {
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse {
                if (200..<300).contains(http.statusCode) { return data }
                if ![429, 500, 502, 503, 504].contains(http.statusCode) { return nil }
            }
            try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
        }
        return nil
    }

    static func facts(productID: String) async -> ProductFacts? {
        guard let url = URL(string: "https://mp-search-api.tcgplayer.com/v2/product/\(productID)/details"),
              let data = await data(url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let attributes = object["customAttributes"] as? [String: Any] ?? [:]
        var facts = ProductFacts()
        facts.setCode = object["setCode"] as? String ?? ""
        facts.hp = (attributes["hp"] as? String) ?? (attributes["hp"] as? NSNumber).map { $0.stringValue } ?? ""
        facts.stage = attributes["stage"] as? String ?? ""
        if let date = attributes["releaseDate"] as? String, let year = Int(date.prefix(4)) {
            facts.releaseYear = year
        }
        var moves: [String] = []
        for key in ["attack1", "attack2", "attack3", "attack4"] {
            if let raw = attributes[key] as? String, let move = attackName(raw) { moves.append(move) }
        }
        if let description = attributes["description"] as? String {
            moves.append(contentsOf: strongNames(description))
        }
        var seen = Set<String>()
        facts.moves = moves.filter { seen.insert($0.lowercased()).inserted }
        let skus = object["skus"] as? [[String: Any]] ?? []
        var printings: [String] = []
        var languages: [String] = []
        for sku in skus {
            if let variant = sku["variant"] as? String, !printings.contains(variant) { printings.append(variant) }
            if let language = sku["language"] as? String, !languages.contains(language) { languages.append(language) }
        }
        let language = languages.first ?? "English"
        for sku in skus where (sku["condition"] as? String) == "Near Mint" && (sku["language"] as? String) == language {
            if let variant = sku["variant"] as? String, let id = positive(sku["sku"]) {
                facts.nearMintSKUs[variant] = Int(id)
            }
        }
        facts.printings = printings
        facts.languages = languages
        return facts
    }

    private static func attackName(_ raw: String) -> String? {
        var text = raw
        while let range = text.range(of: "^\\s*[\\[(][^\\])]*[\\])]\\s*", options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let stop = text.range(of: "\\s*(\\(|<br|\\r|\\n)", options: .regularExpression) {
            text = String(text[..<stop.lowerBound])
        }
        let name = text.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 30, name.split(separator: " ").count <= 4, !name.contains(".") else { return nil }
        return name
    }

    private static func strongNames(_ description: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "<strong>(.*?)</strong>") else { return [] }
        let range = NSRange(description.startIndex..., in: description)
        return regex.matches(in: description, range: range).compactMap { match in
            guard let inner = Range(match.range(at: 1), in: description) else { return nil }
            var name = String(description[inner])
            for prefix in ["Pokémon Power:", "Pokemon Power:", "Poké-Power:", "Poke-Power:", "Poké-Body:", "Poke-Body:", "Ability:"] {
                name = name.replacingOccurrences(of: prefix, with: "", options: .caseInsensitive)
            }
            name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.count <= 30, name.split(separator: " ").count <= 4, !name.contains(".") else { return nil }
            return name
        }
    }

    // Market is TCGPlayer's Near Mint market price for that printing, with the time TCGPlayer calculated it.
    // Low and mid are the lowest and median Near Mint listings for that printing right now, before shipping.
    static func versions(card: RemoteCard, facts: ProductFacts) async -> [VersionPrice] {
        var printings = facts.printings
        if printings.isEmpty {
            printings = card.priceMap.keys.map { $0 == "holofoil" ? "Holofoil" : "Normal" }
        }
        let markets = await skuMarkets(Array(facts.nearMintSKUs.values))
        let language = facts.languages.first ?? (card.set.series == "Japan" ? "Japanese" : "English")
        var versions: [VersionPrice] = []
        for printing in printings {
            var version = VersionPrice(printing: printing)
            if let sku = facts.nearMintSKUs[printing], let market = markets[sku] {
                version.market = market.price
                version.marketUpdated = market.calculated
            }
            let first = await listing(productID: card.id, printing: printing, language: language, from: 0)
            version.low = first.price
            version.listings = first.total
            if first.total > 2 {
                version.mid = await listing(productID: card.id, printing: printing, language: language, from: first.total / 2).price
            } else {
                version.mid = first.price
            }
            versions.append(version)
        }
        return versions
    }

    private static func skuMarkets(_ skus: [Int]) async -> [Int: (price: Double, calculated: Date?)] {
        guard !skus.isEmpty,
              let url = URL(string: "https://mpgateway.tcgplayer.com/v1/pricepoints/marketprice/skus/search"),
              let payload = try? JSONSerialization.data(withJSONObject: ["skuIds": skus]),
              let data = await data(url, method: "POST", body: payload),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result: [Int: (price: Double, calculated: Date?)] = [:]
        for row in rows {
            guard let sku = positive(row["skuId"]), let price = positive(row["marketPrice"]) else { continue }
            let calculated = (row["calculatedAt"] as? String).flatMap { parser.date(from: $0) }
            result[Int(sku)] = (price, calculated)
        }
        return result
    }

    private static func listing(productID: String, printing: String, language: String, from: Int) async -> (price: Double?, total: Int) {
        let body: [String: Any] = [
            "filters": [
                "term": [
                    "sellerStatus": "Live",
                    "channelId": 0,
                    "language": [language],
                    "condition": ["Near Mint"],
                    "printing": [printing]
                ],
                "range": ["quantity": ["gte": 1]],
                "exclude": ["channelExclusion": [0]]
            ],
            "from": from,
            "size": 1,
            "sort": ["field": "price", "order": "asc"],
            "context": ["shippingCountry": "US", "cart": [String: String]()]
        ]
        guard let url = URL(string: "https://mp-search-api.tcgplayer.com/v1/product/\(productID)/listings"),
              let payload = try? JSONSerialization.data(withJSONObject: body),
              let data = await data(url, method: "POST", body: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]],
              let bucket = results.first else { return (nil, 0) }
        let total = positive(bucket["totalResults"]).map { Int($0) } ?? 0
        let rows = bucket["results"] as? [[String: Any]] ?? []
        return (rows.first.flatMap { positive($0["price"]) }, total)
    }

    private static func positive(_ value: Any?) -> Double? {
        let number: Double?
        switch value {
        case let double as Double: number = double
        case let int as Int: number = Double(int)
        case let string as String: number = Double(string)
        case let ns as NSNumber: number = ns.doubleValue
        default: number = nil
        }
        guard let number, number > 0 else { return nil }
        return number
    }
}
