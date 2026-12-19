import Foundation

/// Every Pokémon set TCGplayer lists (English and Japanese) with its code, so search can read
/// "evs", "151", "base set", "SV2a" or "Prismatic" and filter to the right sets locally,
/// without extra round trips.
struct CatalogSet: Codable, Hashable, Sendable {
    var name: String
    var abbreviation: String
    var releaseDate: String?
    var japanese: Bool
}

actor SetCatalog {
    static let shared = SetCatalog()

    private var sets: [CatalogSet] = []
    private var index: SetIndex?
    private var loadedAt: Date?
    private var loading: Task<[CatalogSet], Never>?

    private static let fileURL: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("PokemonTracker", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("sets.json")
    }()

    func all() async -> [CatalogSet] {
        if !sets.isEmpty, let loadedAt, Date().timeIntervalSince(loadedAt) < 3 * 86_400 { return sets }
        if let loading { return await loading.value }
        let task = Task<[CatalogSet], Never> {
            let disk = Self.readDisk()
            if let disk, Date().timeIntervalSince(disk.date) < 3 * 86_400, !disk.sets.isEmpty {
                return disk.sets
            }
            if let fresh = await Self.fetch(), !fresh.isEmpty {
                Self.writeDisk(fresh)
                return fresh
            }
            return disk?.sets ?? []
        }
        loading = task
        let result = await task.value
        loading = nil
        if !result.isEmpty {
            sets = result
            index = SetIndex(sets: result)
            loadedAt = .now
        }
        return result
    }

    func matcher() async -> SetIndex? {
        _ = await all()
        return index
    }

    /// Set names that start with or contain the typed text, for search suggestions.
    func suggestions(for text: String, limit: Int = 4) async -> [CatalogSet] {
        let folded = SetIndex.tokens(text).joined(separator: " ")
        guard folded.count >= 2 else { return [] }
        let list = await all()
        let scored: [(CatalogSet, Int)] = list.compactMap { set in
            let name = SetIndex.tokens(set.name).joined(separator: " ")
            let core = SetIndex.tokens(SetIndex.coreName(set.name)).joined(separator: " ")
            if set.abbreviation.lowercased() == folded { return (set, 0) }
            if core.hasPrefix(folded) { return (set, 1) }
            if name.contains(folded) { return (set, 2) }
            return nil
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                return (lhs.0.releaseDate ?? "") > (rhs.0.releaseDate ?? "")
            }
            .prefix(limit)
            .map(\.0)
    }

    private struct DiskFile: Codable {
        var date: Date
        var sets: [CatalogSet]
    }

    private static func readDisk() -> DiskFile? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(DiskFile.self, from: data)
    }

    private static func writeDisk(_ sets: [CatalogSet]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(DiskFile(date: .now, sets: sets)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func fetch() async -> [CatalogSet]? {
        async let english = fetch(category: 3, japanese: false)
        async let japanese = fetch(category: 85, japanese: true)
        let (left, right) = await (english, japanese)
        guard left != nil || right != nil else { return nil }
        return (left ?? []) + (right ?? [])
    }

    private static func fetch(category: Int, japanese: Bool) async -> [CatalogSet]? {
        guard let url = URL(string: "https://mpapi.tcgplayer.com/v2/Catalog/SetNames?categoryId=\(category)") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return nil }
        return (envelope.results ?? []).compactMap { row in
            guard let name = row.name, !name.isEmpty else { return nil }
            return CatalogSet(
                name: name,
                abbreviation: row.abbreviation ?? "",
                releaseDate: row.releaseDate.map { String($0.prefix(10)) },
                japanese: japanese
            )
        }
    }

    private struct Envelope: Decodable { var results: [Row]? }
    private struct Row: Decodable {
        var name: String?
        var abbreviation: String?
        var releaseDate: String?
    }
}

/// Matches the words of a query against set names and codes.
struct SetIndex: Sendable {
    struct Entry: Sendable {
        var set: CatalogSet
        var meaningful: [String]
        var prefixCode: String?
        var abbreviation: String
    }

    struct Match: Sendable {
        var sets: [CatalogSet]
        var consumed: Set<String>
    }

    let entries: [Entry]
    let tokenFrequency: [String: Int]
    let abbreviationFrequency: [String: Int]
    let vocabulary: Set<String>

    static let stopwords: Set<String> = ["the", "of", "and", "pokemon", "pokémon", "card", "cards", "tcg", "a", "an", "s"]
    static let commonCodes: Set<String> = ["ex", "gx", "v", "art", "box", "pop", "pr", "promo", "set", "sea", "for", "fan", "red", "ash", "jp", "en", "the", "tin", "etb", "sv", "me", "sm", "xy", "bw", "dp", "hs"]

    init(sets: [CatalogSet]) {
        var entries: [Entry] = []
        var frequency: [String: Int] = [:]
        var codes: [String: Int] = [:]
        var vocabulary = Set<String>()
        for set in sets {
            let core = Self.tokens(Self.coreName(set.name))
            let meaningful = core.filter { ($0.count > 1 || $0.allSatisfy(\.isNumber)) && !Self.stopwords.contains($0) }
            let prefix = Self.prefixCode(set.name)
            let abbreviation = set.abbreviation.lowercased()
            for token in Set(meaningful) { frequency[token, default: 0] += 1 }
            if !abbreviation.isEmpty { codes[abbreviation, default: 0] += 1 }
            vocabulary.formUnion(Self.tokens(set.name))
            entries.append(Entry(set: set, meaningful: meaningful, prefixCode: prefix, abbreviation: abbreviation))
        }
        self.entries = entries
        tokenFrequency = frequency
        abbreviationFrequency = codes
        self.vocabulary = vocabulary
    }

    /// `raw` keeps the user's capitals so "MEW" can mean 151 while "mew" means the Pokémon.
    func match(tokens: [String], raw: String, language: SearchOptions.Language, pokemon: Set<String>) -> Match {
        let query = tokens
        let present = Set(query)
        let upperTokens = Set(raw.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0 == $0.uppercased() && $0.contains(where: \.isLetter) })
        var scored: [(entry: Entry, score: Int, consumed: [String])] = []

        for entry in entries {
            if language == .english && entry.set.japanese { continue }
            if language == .japanese && !entry.set.japanese { continue }
            let words = entry.meaningful
            var best = 0
            var used: [String] = []

            // Every word of the set's own name is in the query: "evolving skies", "base set".
            let numericOnly = !words.isEmpty && words.allSatisfy { $0.allSatisfy(\.isNumber) }
            let allPokemon = !words.isEmpty && words.allSatisfy { pokemon.contains($0) }
            if !words.isEmpty, !numericOnly, !allPokemon, words.allSatisfy({ present.contains($0) }) {
                best = 10 + words.count * 3
                used = words
            }
            // Its code before the colon: "swsh07", "sv2a", "me02".
            if let code = entry.prefixCode, present.contains(code), best < 9 {
                best = 9
                used = [code]
            }
            // Its abbreviation: "evs", "obf", "pre", "MEW".
            let code = entry.abbreviation
            if !code.isEmpty, present.contains(code), best < 8,
               (abbreviationFrequency[code] ?? 0) <= 3,
               (code.count >= 3 || code.contains(where: \.isNumber)) {
                let typedUpper = upperTokens.contains(entry.set.abbreviation) && entry.set.abbreviation.count >= 2
                let safe = !Self.commonCodes.contains(code) && !pokemon.contains(code) && !vocabularyOutsideSets(code)
                if typedUpper || safe {
                    best = 8
                    used = [code]
                }
            }
            // A run of two or more of its words, or one word only a few sets share: "prismatic", "151".
            if best < 5 {
                let run = Self.longestRun(words, in: query)
                if run.count >= 2, !run.allSatisfy({ pokemon.contains($0) }) {
                    best = 5 + run.count
                    used = run
                } else if let single = words.first(where: { word in
                    present.contains(word)
                        && (tokenFrequency[word] ?? 99) <= 3
                        && !pokemon.contains(word)
                        && !Self.stopwords.contains(word)
                        && (word.count >= 5 || (word.count >= 3 && word.allSatisfy(\.isNumber)))
                        && !SearchLexicon.cardWords.contains(word)
                }) {
                    best = 4
                    used = [single]
                }
            }
            if best > 0 {
                scored.append((entry, best, used))
            }
        }

        guard let top = scored.map(\.score).max() else { return Match(sets: [], consumed: []) }
        let winners = scored.filter { $0.score == top }
        guard winners.count <= 8 else { return Match(sets: [], consumed: []) }
        var consumed = Set<String>()
        for winner in winners { consumed.formUnion(winner.consumed) }
        return Match(sets: winners.map(\.entry.set), consumed: consumed)
    }

    private func vocabularyOutsideSets(_ token: String) -> Bool {
        SearchLexicon.cardWords.contains(token)
    }

    static func coreName(_ name: String) -> String {
        if let colon = name.firstIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        if let range = name.range(of: " - ") {
            return String(name[range.upperBound...])
        }
        return name
    }

    static func prefixCode(_ name: String) -> String? {
        guard let colon = name.firstIndex(of: ":") else { return nil }
        let code = name[..<colon].lowercased().filter { $0.isLetter || $0.isNumber }
        guard code.count >= 3, code.contains(where: \.isNumber), code.contains(where: \.isLetter) else { return nil }
        return code
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    static func longestRun(_ words: [String], in query: [String]) -> [String] {
        guard !words.isEmpty, !query.isEmpty else { return [] }
        var best: [String] = []
        for start in words.indices {
            for end in (start + 1)...words.count {
                let slice = Array(words[start..<end])
                guard slice.count > best.count else { continue }
                if contains(query, slice) { best = slice }
            }
        }
        return best
    }

    private static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
        guard needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count) where Array(haystack[start..<(start + needle.count)]) == needle {
            return true
        }
        return false
    }
}

enum SearchLexicon {
    /// Words that appear in card names and should never be read as a set or "corrected".
    static let cardWords: Set<String> = [
        "ex", "gx", "vmax", "vstar", "v", "break", "prime", "lv", "legend", "star", "delta", "full", "art", "alt",
        "alternate", "secret", "rainbow", "gold", "shiny", "holo", "reverse", "promo", "trainer", "energy",
        "supporter", "item", "stadium", "tool", "booster", "box", "pack", "packs", "elite", "etb", "tin", "collection",
        "premium", "bundle", "deck", "build", "battle", "league", "special", "illustration", "rare", "ultra",
        "hyper", "double", "radiant", "amazing", "character", "japanese", "english", "sealed", "first", "edition",
        "1st", "shadowless", "unlimited", "dark", "light", "team", "rocket", "mega", "tera", "stellar", "ancient",
        "future", "paldean", "alolan", "galarian", "hisuian", "shining", "crystal", "gym", "leader", "professor",
        "research", "orders", "boss", "ball", "poke", "great", "master", "case", "display", "blister", "figure",
        "pin", "binder", "sleeves", "playmat", "code", "jumbo", "oversized", "stamped", "staff", "prerelease",
        "championship", "world", "worlds", "trophy", "cosmos", "cracked", "ice", "galaxy", "foil", "normal",
        "black", "white", "red", "blue", "green", "yellow", "silver", "ruby", "sapphire", "emerald", "pearl",
        "diamond", "platinum", "heartgold", "soulsilver", "sun", "moon", "sword", "shield", "scarlet", "violet"
    ]

    static let japaneseWords: Set<String> = ["japanese", "jp", "jpn", "japan"]
    static let englishWords: Set<String> = ["english", "eng"]
    static let sealedWords: Set<String> = ["sealed"]
}
