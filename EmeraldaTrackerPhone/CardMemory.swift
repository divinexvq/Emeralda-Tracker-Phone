import Accelerate
import Foundation

// Photos you confirm, and text you correct, stay next to the library (iCloud Drive when it is on).
// The CLIP weights are not changed. Each saved photo is the crop's embedding, compared with later photos.
// Files are photo-examples.json + photo-examples.f16, not library.json.
// A self-check library path keeps its own copies beside that file, so the real collection is never touched.

final class CardMemory: @unchecked Sendable {
    static let shared = CardMemory()
    static let dimension = 512
    static let cap = 400

    // How close a new photo must be to a saved crop before that crop can beat the official library image.
    // The same card photographed again is usually 0.90 or higher. A different card of the same Pokémon
    // is often nearer 0.85, so anything under minimumExample is ignored.
    static let minimumExample: Float = 0.86
    // The saved photo wins when it is this much nearer than the closest official image.
    static let beatsLibraryBy: Float = 0.03
    // Or when the official image is a weak match (Japanese art against an English scan) and the saved photo is still sure.
    static let weakLibrary: Float = 0.88
    static let sureExample: Float = 0.90

    // A blank you filled in (missing number, set code, English name) is reused from this closeness.
    static let useFilledInFields: Float = 0.91
    // Replacing a value the reader already produced needs a closer photo, so a lookalike does not overwrite a good read.
    static let useOverrides: Float = 0.94
    // The same crop saved again updates the old example instead of adding another.
    static let sameCrop: Float = 0.97

    struct FieldNote: Codable, Sendable, Equatable {
        var value: String
        /// True when the reader left this blank and you typed it. False when you changed what was read.
        var filledEmpty: Bool
    }

    struct Example: Codable, Sendable, Identifiable {
        var id: UUID
        var savedAt: Date
        var fromBulk: Bool
        var libraryID: String?
        var productID: String?
        var name: String
        var setName: String
        var number: String
        var printing: String?
        var pickedFromSearch: Bool
        var fields: [String: FieldNote]
    }

    struct Hit: Sendable {
        var example: Example
        var similarity: Float

        var sentence: String {
            let similarityText = String(format: "%.2f", similarity)
            if example.pickedFromSearch {
                return "This matches a card you picked before (similarity \(similarityText))."
            }
            return "This matches a card you confirmed before (similarity \(similarityText))."
        }
    }

    struct AppliedReading: Sendable {
        var reading: CardReading
        var note: String?
    }

    private struct StoreFile: Codable {
        var version: Int
        var examples: [Example]
    }

    private let lock = NSLock()
    private var examples: [Example] = []
    private var vectors: [[Float]] = []
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let fieldOrder = ["name", "number", "hp", "setCode", "copyrightYear", "illustrator", "language", "rarity", "englishName", "dexNumber", "firstEdition"]
    private static let fieldLabels = [
        "name": "name",
        "number": "number",
        "hp": "HP",
        "setCode": "set code",
        "copyrightYear": "copyright year",
        "illustrator": "illustrator",
        "language": "language",
        "rarity": "rarity",
        "englishName": "English name",
        "dexNumber": "Pokédex number",
        "firstEdition": "1st Edition stamp"
    ]

    private init() {
        lock.lock()
        loadUnlocked()
        lock.unlock()
    }

    func reload() {
        lock.lock()
        loadUnlocked()
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return examples.count
    }

    // MARK: Saving

    @discardableResult
    func rememberCard(libraryID: String?, productID: String?, name: String, setName: String, number: String, printing: String?, fromBulk: Bool, pickedFromSearch: Bool, embedding: [Float]) -> Int {
        guard let vector = unit(embedding) else { return count }
        guard (productID?.isEmpty == false) || (libraryID?.isEmpty == false) else { return count }
        lock.lock()
        defer { lock.unlock() }
        if let index = nearestUnlocked(to: vector), index.similarity >= Self.sameCrop {
            var example = examples[index.index]
            if let libraryID, !libraryID.isEmpty { example.libraryID = libraryID }
            if let productID, !productID.isEmpty { example.productID = productID }
            if !name.isEmpty { example.name = name }
            if !setName.isEmpty { example.setName = setName }
            if !number.isEmpty { example.number = number }
            if let printing, !printing.isEmpty { example.printing = printing }
            example.savedAt = .now
            example.fromBulk = fromBulk || example.fromBulk
            example.pickedFromSearch = pickedFromSearch
            examples[index.index] = example
            vectors[index.index] = vector
        } else {
            examples.append(Example(
                id: UUID(), savedAt: .now, fromBulk: fromBulk, libraryID: libraryID, productID: productID,
                name: name, setName: setName, number: number, printing: printing, pickedFromSearch: pickedFromSearch, fields: [:]
            ))
            vectors.append(vector)
        }
        trimUnlocked()
        saveUnlocked()
        return examples.count
    }

    @discardableResult
    func rememberFields(_ fields: [String: FieldNote], fromBulk: Bool, embedding: [Float]) -> Int {
        guard !fields.isEmpty, let vector = unit(embedding) else { return count }
        lock.lock()
        defer { lock.unlock() }
        if let index = nearestUnlocked(to: vector), index.similarity >= Self.sameCrop {
            var example = examples[index.index]
            for (key, note) in fields { example.fields[key] = note }
            example.savedAt = .now
            example.fromBulk = fromBulk || example.fromBulk
            examples[index.index] = example
            vectors[index.index] = vector
        } else {
            examples.append(Example(
                id: UUID(), savedAt: .now, fromBulk: fromBulk, libraryID: nil, productID: nil,
                name: "", setName: "", number: "", printing: nil, pickedFromSearch: false, fields: fields
            ))
            vectors.append(vector)
        }
        trimUnlocked()
        saveUnlocked()
        return examples.count
    }

    func forgetAll() {
        lock.lock()
        examples = []
        vectors = []
        let json = Self.jsonURL()
        let raw = Self.vectorURL()
        lock.unlock()
        try? FileManager.default.removeItem(at: json)
        try? FileManager.default.removeItem(at: raw)
    }

    static func fieldChanges(before: CardReading, after: CardReading) -> [String: FieldNote] {
        var changes: [String: FieldNote] = [:]
        func take(_ key: String, _ old: String, _ new: String) {
            let previous = old.trimmingCharacters(in: .whitespacesAndNewlines)
            let updated = new.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !updated.isEmpty, updated != previous else { return }
            changes[key] = FieldNote(value: updated, filledEmpty: previous.isEmpty)
        }
        take("name", before.name, after.name)
        take("number", before.number, after.number)
        take("hp", before.hp, after.hp)
        take("setCode", before.setCode, after.setCode)
        take("copyrightYear", before.copyrightYear, after.copyrightYear)
        take("illustrator", before.illustrator, after.illustrator)
        take("language", before.language, after.language)
        take("rarity", before.rarity, after.rarity)
        take("englishName", before.englishName, after.englishName)
        take("dexNumber", before.dexNumber, after.dexNumber)
        if before.hasFirstEdition != after.hasFirstEdition {
            changes["firstEdition"] = FieldNote(value: after.hasFirstEdition ? "yes" : "no", filledEmpty: false)
        }
        return changes
    }

    static func libraryID(for card: RemoteCard) -> String? {
        guard let index = CardIndex.shared else { return nil }
        let name = Fuzzy.fold(card.name)
        let set = Fuzzy.fold(card.set.name)
        let number = CardMatcher.NumberKey(card.numberLabel)
        return index.cards.first { item in
            guard Fuzzy.fold(item.name) == name else { return false }
            guard Fuzzy.similarity(Fuzzy.fold(item.set), set) >= 0.8 else { return false }
            guard let number else { return true }
            guard let theirs = CardMatcher.NumberKey(item.numberLabel) else { return false }
            return theirs.collector == number.collector
        }?.id
    }

    // MARK: Matching

    /// The saved photo to rank first, when it is clearly nearer than the best official image.
    func bestCard(for vector: [Float], libraryBest: Float) -> Hit? {
        guard let vector = unit(vector) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let nearest = nearestCardUnlocked(to: vector) else { return nil }
        let beats = nearest.similarity >= libraryBest + Self.beatsLibraryBy
        let weakOfficial = libraryBest < Self.weakLibrary && nearest.similarity >= Self.sureExample
        guard nearest.similarity >= Self.minimumExample, beats || weakOfficial else { return nil }
        return nearest
    }

    /// Fills or replaces read fields when this crop is close to a photo you corrected.
    func apply(to reading: CardReading, vector: [Float]) -> AppliedReading {
        guard let vector = unit(vector) else { return AppliedReading(reading: reading, note: nil) }
        lock.lock()
        let examples = examples
        let vectors = vectors
        lock.unlock()
        var best: [String: (similarity: Float, note: FieldNote)] = [:]
        for (index, example) in examples.enumerated() where index < vectors.count {
            let similarity = dot(vectors[index], vector)
            for (key, note) in example.fields {
                let needed = note.filledEmpty ? Self.useFilledInFields : Self.useOverrides
                guard similarity >= needed else { continue }
                if let existing = best[key], existing.similarity >= similarity { continue }
                best[key] = (similarity, note)
            }
        }
        var reading = reading
        var applied: [(String, Bool)] = []
        var closest: Float = 0
        for key in Self.fieldOrder {
            guard let winner = best[key] else { continue }
            guard write(key, winner.note.value, into: &reading) else { continue }
            applied.append((Self.fieldLabels[key] ?? key, winner.note.filledEmpty))
            closest = max(closest, winner.similarity)
        }
        guard !applied.isEmpty else { return AppliedReading(reading: reading, note: nil) }
        let typed = applied.allSatisfy(\.1)
        let labels = applied.map(\.0)
        let verb = typed ? "typed" : "corrected"
        return AppliedReading(reading: reading, note: "Using the \(Self.list(labels)) you \(verb) on a similar photo (similarity \(String(format: "%.2f", closest))).")
    }

    // MARK: Storage

    static func jsonURL() -> URL {
        directory().appendingPathComponent("photo-examples.json")
    }

    static func vectorURL() -> URL {
        directory().appendingPathComponent("photo-examples.f16")
    }

    static func directory() -> URL {
        TrackerStore.dataDirectory()
    }

    private func loadUnlocked() {
        examples = []
        vectors = []
        guard let data = try? Data(contentsOf: Self.jsonURL()),
              let file = try? decoder.decode(StoreFile.self, from: data),
              file.version == 1 else { return }
        guard let raw = try? Data(contentsOf: Self.vectorURL()) else { return }
        let count = file.examples.count * Self.dimension
        guard raw.count == count * MemoryLayout<Float16>.size, let flat = Self.floats(from: raw, count: count) else { return }
        examples = file.examples
        vectors = stride(from: 0, to: flat.count, by: Self.dimension).map { start in
            Array(flat[start..<(start + Self.dimension)])
        }
        if vectors.count != examples.count {
            examples = []
            vectors = []
        }
    }

    private func saveUnlocked() {
        let file = StoreFile(version: 1, examples: examples)
        guard let data = try? encoder.encode(file) else { return }
        try? data.write(to: Self.jsonURL(), options: .atomic)
        var halves: [Float16] = []
        halves.reserveCapacity(vectors.count * Self.dimension)
        for vector in vectors {
            halves.append(contentsOf: vector.map { Float16($0) })
        }
        let raw = halves.withUnsafeBufferPointer { Data(buffer: $0) }
        try? raw.write(to: Self.vectorURL(), options: .atomic)
    }

    private func trimUnlocked() {
        while examples.count > Self.cap {
            guard let index = examples.enumerated().min(by: { $0.element.savedAt < $1.element.savedAt })?.offset else { break }
            examples.remove(at: index)
            if index < vectors.count { vectors.remove(at: index) }
        }
    }

    func reloadFromDisk() {
        lock.lock()
        loadUnlocked()
        lock.unlock()
    }

    // MARK: Vectors

    private func nearestUnlocked(to vector: [Float]) -> (index: Int, similarity: Float)? {
        var best: (index: Int, similarity: Float)?
        for index in vectors.indices {
            let similarity = dot(vectors[index], vector)
            if similarity > (best?.similarity ?? -2) { best = (index, similarity) }
        }
        return best
    }

    private func nearestCardUnlocked(to vector: [Float]) -> Hit? {
        var best: Hit?
        for (index, example) in examples.enumerated() where index < vectors.count {
            let hasCard = (example.productID?.isEmpty == false) || (example.libraryID?.isEmpty == false)
            guard hasCard else { continue }
            let similarity = dot(vectors[index], vector)
            if similarity > (best?.similarity ?? -2) {
                best = Hit(example: example, similarity: similarity)
            }
        }
        return best
    }

    private func unit(_ vector: [Float]) -> [Float]? {
        guard vector.count == Self.dimension else { return nil }
        var sum: Float = 0
        vDSP_svesq(vector, 1, &sum, vDSP_Length(vector.count))
        let norm = sqrt(sum)
        guard norm > 0.001 else { return nil }
        var scale = 1 / norm
        var result = [Float](repeating: 0, count: vector.count)
        vDSP_vsmul(vector, 1, &scale, &result, 1, vDSP_Length(vector.count))
        return result
    }

    private func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    private static func floats(from data: Data, count: Int) -> [Float]? {
        guard data.count == count * 2 else { return nil }
        var output = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for index in 0..<count {
                let half = base.loadUnaligned(fromByteOffset: index * 2, as: Float16.self)
                output[index] = Float(half)
            }
        }
        return output
    }

    @discardableResult
    private func write(_ key: String, _ value: String, into reading: inout CardReading) -> Bool {
        switch key {
        case "name":
            guard reading.name != value else { return false }
            reading.name = value
        case "number":
            guard reading.number != value else { return false }
            reading.number = value
        case "hp":
            guard reading.hp != value else { return false }
            reading.hp = value
        case "setCode":
            guard reading.setCode != value else { return false }
            reading.setCode = value
        case "copyrightYear":
            guard reading.copyrightYear != value else { return false }
            reading.copyrightYear = value
        case "illustrator":
            guard reading.illustrator != value else { return false }
            reading.illustrator = value
        case "language":
            guard reading.language != value else { return false }
            reading.language = value
        case "rarity":
            guard reading.rarity != value else { return false }
            reading.rarity = value
        case "englishName":
            guard reading.englishName != value else { return false }
            reading.englishName = value
            reading.englishNameSource = "from a similar photo you corrected"
        case "dexNumber":
            guard reading.dexNumber != value else { return false }
            reading.dexNumber = value
        case "firstEdition":
            let on = value == "yes"
            guard reading.hasFirstEdition != on else { return false }
            reading.stamps.removeAll { $0.hasPrefix("1st Edition") }
            if on { reading.stamps.append("1st Edition") }
        default:
            return false
        }
        return true
    }

    private static func list(_ labels: [String]) -> String {
        guard labels.count > 1 else { return labels.first ?? "" }
        if labels.count == 2 { return "\(labels[0]) and \(labels[1])" }
        return labels.dropLast().joined(separator: ", ") + ", and " + labels.last!
    }
}
