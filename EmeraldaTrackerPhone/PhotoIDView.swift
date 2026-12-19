import UIKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// The Photo ID page: drop in photos, see the top 3 TCGPlayer matches with real prices, fix any misread and search again.

struct PhotoItem: Identifiable {
    enum Status: Equatable {
        case waiting
        case working(String)
        case done
        case failed(String)
    }

    let id = UUID()
    var url: URL
    var status: Status = .waiting
    var photo: UIImage?
    // Cards cut out of a bulk photo: the photo they came from, their place in it, and the cut-out card.
    var groupID: UUID?
    var cardNumber = 0
    /// Where the identifier saw this card, such as “top row, 1st from left”.
    var place = ""
    var input: CGImage?
    var forceSingle = false
    var crop: CGImage?
    var art: ArtPrint?
    var issues: [PhotoIssue] = []
    var condition: ConditionEstimate?
    var reading = CardReading()
    var matches: [CardMatch] = []
    var equivalents: [CardMatch] = []
    var message: String?
    var chosenMatchID: String?
    var chosenVersion: [String: String] = [:]
    /// Plain-language note when a similar photo you already corrected filled in this read.
    var memoryNote: String?
    /// Search again uses the fields on screen. A late identifier result must not replace them.
    var ignoreIdentifier = false
    /// Auto sent this whole photo and expects a list of cards back.
    var sentWholePhoto = false
    var identifyStage: IdentifyStage?
    var identifyStageStarted: Date?
    var intake: PhotoIntake = .library

    var name: String {
        let file = intake == .bot ? "BOT SENT" : url.deletingPathExtension().lastPathComponent
        if groupID == nil { return file }
        if !place.isEmpty { return "\(file) · \(place)" }
        return "\(file) · card \(cardNumber)"
    }
    var chosenMatch: CardMatch? {
        (matches + equivalents).first { $0.id == chosenMatchID } ?? matches.first ?? equivalents.first
    }

    /// TCGPlayer / listing art once a card is identified; nil until then.
    var listingImageURL: String? {
        guard status == .done else { return nil }
        return chosenMatch?.card.images?.large ?? chosenMatch?.card.images?.small
    }

    func version(for match: CardMatch) -> String? {
        chosenVersion[match.id] ?? match.suggestedVersion
    }

    /// The chosen card, printing and TCGPlayer market for the bundle. Nil until the card is identified on TCGPlayer.
    var bundlePick: (card: RemoteCard, printing: String?, market: Double?)? {
        guard let match = chosenMatch, match.onTCGPlayer else { return nil }
        let printing = version(for: match) ?? match.versions.first?.printing
        return (match.card, printing, match.versions.first { $0.printing == printing }?.market)
    }
}

/// A photo with several cards in it. Each card is its own PhotoItem with this group's id.
struct PhotoGroup: Identifiable {
    let id = UUID()
    var url: URL
    var photo: UIImage?
    var image: CGImage
    var boxes: [CGRect]
    var summary: String
    /// The identifier named these cards. The photo was not cut up on this Mac.
    var fromIdentifier = false
    var intake: PhotoIntake = .library
    var name: String { intake == .bot ? "BOT SENT" : url.lastPathComponent }
}

enum PhotoIntake: String {
    case library, camera, bot
}

enum ScanMode: String, CaseIterable, Identifiable {
    case auto, single, bulk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Auto"
        case .single: "1 card"
        case .bulk: "Several"
        }
    }
    var help: String {
        switch self {
        case .auto: "Sends each photo to the card identifier and lists the cards it sends back."
        case .single: "Every photo is one card."
        case .bulk: "Every photo has several cards, such as a binder page or cards laid out on a table."
        }
    }
}

enum ListEntry: Identifiable {
    case group(PhotoGroup)
    case item(PhotoItem)
    var id: UUID {
        switch self {
        case .group(let group): group.id
        case .item(let item): item.id
        }
    }
}

@MainActor
@Observable
final class PhotoIDStore {
    static let shared = PhotoIDStore()

    var items: [PhotoItem] = []
    var groups: [PhotoGroup] = []
    var selectedID: UUID?
    var selectedGroupID: UUID?
    var mode = ScanMode(rawValue: UserDefaults.standard.string(forKey: "photoID.scanMode") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "photoID.scanMode") }
    }
    private var queue: [UUID] = []
    private var running = false
    /// Bumped by Clear all so a scan already in progress does not put cards back.
    private var scanGeneration = 0
    private let matcher = CardMatcher()
    var rememberedCount = CardMemory.shared.count
    var bundleCondition: CardCondition = .nearMint
    var lastJobAvailable = CardIdentifier.hasLastJob()
    var callbackURL = ""
    var listening = false
    var packetNote = ""
    private var ingestedBotKeys: Set<String> = []

    var selected: PhotoItem? { selectedGroupID == nil ? items.first { $0.id == selectedID } : nil }
    var selectedGroup: PhotoGroup? { groups.first { $0.id == selectedGroupID } }
    var isBusy: Bool { running || !queue.isEmpty }

    func children(of groupID: UUID) -> [PhotoItem] {
        items.filter { $0.groupID == groupID }
    }

    /// Submitted photos only. Identified cards live on the photo’s own screen.
    var entries: [ListEntry] {
        var result: [ListEntry] = []
        var shown = Set<UUID>()
        for item in items {
            if let groupID = item.groupID {
                guard !shown.contains(groupID), let group = groups.first(where: { $0.id == groupID }) else { continue }
                shown.insert(groupID)
                result.append(.group(group))
            } else {
                result.append(.item(item))
            }
        }
        return result
    }

    func select(item id: UUID) {
        selectedGroupID = nil
        selectedID = id
    }

    func select(group id: UUID) {
        selectedID = nil
        selectedGroupID = id
    }

    func add(_ urls: [URL], intake: PhotoIntake = .library) {
        let images = urls.filter { url in
            (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image)) ?? true
        }
        for url in images {
            var item = PhotoItem(url: url, photo: UIImage(contentsOfFile: url.path))
            item.intake = intake
            items.append(item)
            queue.append(item.id)
        }
        if selectedID == nil && selectedGroupID == nil { selectedID = items.first?.id }
        runQueue()
    }

    func importOpened(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentTypeKey], options: [.skipsHiddenFiles])) ?? []
            for file in files { importOpened(file) }
            return
        }
        if url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url), let parsed = CardIdentifier.parse(data), !parsed.cards.isEmpty {
                CardIdentifier.saveLastJob(parsed)
                Task { await restoreIdentifierResult(parsed) }
            } else {
                ingestPacket(url)
            }
            return
        }
        if let copied = copyForImport(url) {
            add([copied], intake: .bot)
        }
    }

    func ingestBotInbox() {
        let inbox = TrackerStore.botInboxDirectory()
        let processed = inbox.appendingPathComponent("processed", isDirectory: true)
        try? FileManager.default.createDirectory(at: processed, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: inbox,
            includingPropertiesForKeys: [.contentTypeKey, .isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in files {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey, .fileSizeKey])
            if values?.isDirectory == true { continue }
            let key = "\(url.lastPathComponent):\(values?.fileSize ?? 0)"
            guard !ingestedBotKeys.contains(key) else { continue }
            let type = values?.contentType
            if type?.conforms(to: .json) == true || url.pathExtension.lowercased() == "json" {
                ingestedBotKeys.insert(key)
                if let data = try? Data(contentsOf: url), let parsed = CardIdentifier.parse(data), !parsed.cards.isEmpty {
                    CardIdentifier.saveLastJob(parsed)
                    Task { await restoreIdentifierResult(parsed) }
                } else {
                    ingestPacket(url)
                }
                try? FileManager.default.moveItem(at: url, to: uniqueProcessed(url, in: processed))
                continue
            }
            let isImage = type?.conforms(to: .image) == true
                || ["jpg", "jpeg", "png", "heic", "webp", "gif"].contains(url.pathExtension.lowercased())
            guard isImage else { continue }
            ingestedBotKeys.insert(key)
            if let copied = copyForImport(url) {
                add([copied], intake: .bot)
            }
            try? FileManager.default.moveItem(at: url, to: uniqueProcessed(url, in: processed))
        }
    }

    func restoreLastJob() async {
        guard let parsed = CardIdentifier.loadLastJob(), !parsed.cards.isEmpty else { return }
        await restoreIdentifierResult(parsed)
    }

    func restoreIdentifierResult(_ result: CardIdentifier.ParsedResult) async {
        lastJobAvailable = true
        await finishUnmatched(cards: result.cards, partial: result.status == "partial", error: result.error)
    }

    func setFirstEdition(_ on: Bool, itemIDs: Set<UUID>? = nil) {
        let targets = items.filter { itemIDs?.contains($0.id) ?? true }
        for item in targets {
            let wasOn = item.reading.hasFirstEdition
            update(item.id) { photo in
                photo.reading.stamps.removeAll { $0.hasPrefix("1st Edition") }
                if on { photo.reading.stamps.append("1st Edition") }
            }
            if wasOn != on, items.first(where: { $0.id == item.id })?.status == .done {
                searchAgain(item.id)
            }
        }
    }

    func ingestBotPacket(files: [URL], cards: [CardIdentifier.ParsedCard], partial: Bool, error: String) async {
        lastJobAvailable = CardIdentifier.hasLastJob()
        if files.isEmpty {
            await finishUnmatched(cards: cards, partial: partial, error: error)
            return
        }
        var added: [UUID] = []
        for url in files {
            var item = PhotoItem(url: url, photo: UIImage(contentsOfFile: url.path))
            item.intake = .bot
            item.sentWholePhoto = true
            item.input = PhotoReader.loadImage(url)
            items.append(item)
            added.append(item.id)
        }
        if selectedID == nil && selectedGroupID == nil { selectedID = added.first }
        if cards.isEmpty {
            queue.append(contentsOf: added)
            runQueue()
            return
        }
        if added.count == 1, let id = added.first {
            await finishIdentifierList(id, generation: scanGeneration, cards: cards, partial: partial, error: error)
            return
        }
        var buckets: [Int: [CardIdentifier.ParsedCard]] = [:]
        for card in cards { buckets[card.imageIndex, default: []].append(card) }
        let oneBased = buckets[0] == nil && buckets[1] != nil
        for (offset, id) in added.enumerated() {
            let slice = buckets[oneBased ? offset + 1 : offset] ?? []
            if slice.isEmpty {
                queue.append(id)
                continue
            }
            await finishIdentifierList(id, generation: scanGeneration, cards: slice, partial: partial, error: error)
        }
        runQueue()
    }

    private func ingestPacket(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        Task {
            let photos = CardIdentifier.photos(in: data)
            var files: [URL] = []
            for (index, photo) in photos.enumerated() {
                if let data = photo.data, data.count > 20 {
                    let name = photo.name.isEmpty ? "BOT SENT \(index + 1).jpg" : photo.name
                    let dest = FileManager.default.temporaryDirectory.appendingPathComponent("bot-sent-\(UUID().uuidString)-\(name)")
                    try? data.write(to: dest)
                    files.append(dest)
                } else if !photo.url.isEmpty, let remote = URL(string: photo.url) {
                    files.append(remote)
                }
            }
            let parsed = CardIdentifier.parse(data)
            await ingestBotPacket(files: files, cards: parsed?.cards ?? [], partial: parsed?.status == "partial", error: parsed?.error ?? "")
        }
    }

    private func copyForImport(_ url: URL) -> URL? {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dest = folder.appendingPathComponent("bot-sent-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "jpg" : url.pathExtension)")
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private func uniqueProcessed(_ url: URL, in folder: URL) -> URL {
        var dest = folder.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(UUID().uuidString.prefix(6)).\(url.pathExtension)")
        }
        return dest
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        queue.removeAll { $0 == id }
        if selectedID == id { selectedID = items.first?.id }
    }

    func removeGroup(_ groupID: UUID) {
        let ids = Set(children(of: groupID).map(\.id))
        items.removeAll { ids.contains($0.id) }
        queue.removeAll { ids.contains($0) }
        groups.removeAll { $0.id == groupID }
        if selectedGroupID == groupID { selectedGroupID = nil }
        if let selectedID, ids.contains(selectedID) { self.selectedID = items.first?.id }
    }

    func clear() {
        scanGeneration += 1
        items.removeAll()
        groups.removeAll()
        queue.removeAll()
        selectedID = nil
        selectedGroupID = nil
        running = false
    }

    // MARK: Bulk photos

    /// Splits a photo into its cards when it has several. Returns true if it was split.
    private func splitIfBulk(_ id: UUID) async -> Bool {
        let generation = scanGeneration
        guard mode != .single, let item = items.first(where: { $0.id == id }), item.groupID == nil, !item.forceSingle else { return false }
        update(id) { $0.status = .working("Counting the cards…") }
        let url = item.url
        let borderline = mode == .bulk
        let found = await Task.detached(priority: .userInitiated) { () -> (CGImage, CardSearch)? in
            guard let image = PhotoReader.loadImage(url) else { return nil }
            return (image, CardFinder.findCards(in: image, keepBorderline: borderline))
        }.value
        guard generation == scanGeneration, items.contains(where: { $0.id == id }) else { return false }
        guard let (image, search) = found, search.cards.count >= 2 || (mode == .bulk && search.cards.count == 1) else { return false }
        var group = PhotoGroup(url: url, photo: item.photo, image: image, boxes: search.cards.map(\.box), summary: search.summary)
        group.intake = item.intake
        groups.append(group)
        let position = items.firstIndex { $0.id == id } ?? items.count
        items.remove(at: position)
        insertCards(search.cards, group: group, at: position)
        if selectedID == id { selectedGroupID = group.id }
        return true
    }

    private func insertCards(_ cards: [FoundCard], group: PhotoGroup, at position: Int) {
        let children = cards.enumerated().map { index, card in
            var child = PhotoItem(url: group.url, photo: UIImage(cgImage: card.crop), groupID: group.id, cardNumber: index + 1, input: card.crop)
            child.intake = group.intake
            return child
        }
        items.insert(contentsOf: children, at: min(position, items.count))
        queue.insert(contentsOf: children.map(\.id), at: 0)
    }

    /// Re-cuts a bulk photo, either by finding card edges again or as an even rows × columns grid.
    func rescan(_ groupID: UUID, rows: Int? = nil, columns: Int? = nil) {
        guard let group = groups.first(where: { $0.id == groupID }) else { return }
        let position = items.firstIndex { $0.groupID == groupID } ?? items.count
        let old = Set(children(of: groupID).map(\.id))
        items.removeAll { old.contains($0.id) }
        queue.removeAll { old.contains($0) }
        if let selectedID, old.contains(selectedID) { self.selectedID = nil }
        let image = group.image
        let borderline = mode == .bulk
        let generation = scanGeneration
        Task {
            let search = await Task.detached(priority: .userInitiated) {
                if let rows, let columns { return CardFinder.grid(image, rows: rows, columns: columns) }
                return CardFinder.findCards(in: image, keepBorderline: borderline)
            }.value
            guard generation == scanGeneration, let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
            groups[index].boxes = search.cards.map(\.box)
            groups[index].summary = search.summary
            insertCards(search.cards, group: groups[index], at: position)
            runQueue()
        }
    }

    /// Undo a split: read the whole photo as a single card.
    func treatAsOne(_ groupID: UUID) {
        guard let group = groups.first(where: { $0.id == groupID }) else { return }
        let position = items.firstIndex { $0.groupID == groupID } ?? items.count
        removeGroup(groupID)
        var item = PhotoItem(url: group.url, photo: group.photo, forceSingle: true)
        item.intake = group.intake
        items.insert(item, at: min(position, items.count))
        queue.insert(item.id, at: 0)
        select(item: item.id)
        runQueue()
    }

    // MARK: Bundle

    /// Adds identified cards to the bundle with their chosen printing. Returns how many were added.
    @discardableResult
    func addToBundle(_ list: [PhotoItem], session: Session) -> Int {
        var added = 0
        for item in list {
            guard let pick = item.bundlePick, let match = item.chosenMatch else { continue }
            session.addToBundle(
                pick.card,
                variant: Self.variantKey(pick.printing, card: pick.card),
                market: pick.market,
                condition: bundleCondition
            )
            rememberConfirmed(item, match: match, pickedFromSearch: false)
            added += 1
        }
        return added
    }

    func forgetSavedPhotos() {
        CardMemory.shared.forgetAll()
        rememberedCount = 0
    }

    /// Stores this crop against the card you confirmed. Embedding failure is ignored.
    func rememberConfirmed(_ item: PhotoItem, match: CardMatch, pickedFromSearch: Bool) {
        let crop = item.crop ?? item.input
        let fromBulk = item.groupID != nil
        let printing = item.version(for: match)
        let card = match.card
        let libraryID = CardMemory.libraryID(for: card)
        Task.detached(priority: .utility) {
            guard let crop, let vector = CardIndex.shared?.embed(crop) else { return }
            let count = CardMemory.shared.rememberCard(
                libraryID: libraryID, productID: card.id, name: card.name, setName: card.set.name,
                number: card.numberLabel, printing: printing, fromBulk: fromBulk,
                pickedFromSearch: pickedFromSearch, embedding: vector
            )
            await MainActor.run { PhotoIDStore.shared.rememberedCount = count }
        }
    }

    /// Stores text you changed, or typed into a blank, against this crop.
    func rememberCorrections(before: CardReading, after: CardReading, crop: CGImage?, fromBulk: Bool) {
        let fields = CardMemory.fieldChanges(before: before, after: after)
        guard !fields.isEmpty, let crop else { return }
        Task.detached(priority: .utility) {
            guard let vector = CardIndex.shared?.embed(crop) else { return }
            let count = CardMemory.shared.rememberFields(fields, fromBulk: fromBulk, embedding: vector)
            await MainActor.run { PhotoIDStore.shared.rememberedCount = count }
        }
    }

    /// Loads real TCGPlayer prices for a card you picked from search, then remembers the crop.
    func useSearchedCard(_ card: RemoteCard, on id: UUID) {
        update(id) { $0.status = .working("Loading TCGPlayer prices…") }
        Task {
            let match = await Self.pricedPick(card)
            guard items.contains(where: { $0.id == id }) else { return }
            update(id) { item in
                item.matches.removeAll { $0.card.id == match.card.id }
                item.matches.insert(match, at: 0)
                item.chosenMatchID = match.id
                item.status = .done
                item.message = "You picked this card. This photo is remembered for next time."
            }
            if let item = items.first(where: { $0.id == id }) {
                rememberConfirmed(item, match: match, pickedFromSearch: true)
            }
        }
    }

    private static func pricedPick(_ card: RemoteCard) async -> CardMatch {
        let facts = await TCGFacts.facts(productID: card.id) ?? ProductFacts()
        let versions = await TCGFacts.versions(card: card, facts: facts)
        let printing = versions.count == 1 ? versions.first?.printing : nil
        return CardMatch(
            card: card, facts: facts, score: 0, reason: "You picked this card.",
            clues: ["Chosen from search. Prices come from TCGPlayer."], unverified: [],
            versions: versions, suggestedVersion: printing, fetchedAt: .now, onTCGPlayer: true, badge: "Your pick"
        )
    }

    /// The app's printing key ("reverseHolofoil") for a TCGPlayer printing name ("Reverse Holofoil").
    static func variantKey(_ printing: String?, card: RemoteCard) -> String {
        guard let printing, let first = printing.split(separator: " ").first.map(String.init) else {
            return VariantName.preferred(in: card.priceMap, rarity: card.rarity) ?? "normal"
        }
        let words = printing.split(separator: " ").map(String.init)
        let camel = first.prefix(1).lowercased() + first.dropFirst() + words.dropFirst().joined()
        let candidates = [camel, camel + "Normal", camel.replacingOccurrences(of: "Holofoil", with: "Holo")]
        return candidates.first { card.priceMap[$0] != nil } ?? camel
    }

    func searchAgain(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].matches = []
        items[index].equivalents = []
        items[index].message = nil
        items[index].chosenMatchID = nil
        items[index].chosenVersion = [:]
        items[index].memoryNote = nil
        items[index].ignoreIdentifier = true
        Task { await match(id, useIdentifier: false) }
    }

    func update(_ id: UUID, _ change: (inout PhotoItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        switch items[index].status {
        case .failed, .done:
            items[index].identifyStage = nil
            items[index].identifyStageStarted = nil
        default:
            break
        }
    }

    func setIdentifyStage(_ id: UUID, _ stage: IdentifyStage) {
        update(id) {
            if $0.identifyStage == stage { return }
            $0.identifyStage = stage
            $0.identifyStageStarted = Date()
            $0.status = .working(stage.title)
        }
    }

    private func runQueue() {
        guard !running else { return }
        running = true
        let generation = scanGeneration
        Task {
            while generation == scanGeneration, !queue.isEmpty {
                let id = queue.removeFirst()
                if mode == .auto {
                    await identifyPhoto(id)
                    continue
                }
                if await splitIfBulk(id) { continue }
                guard generation == scanGeneration else { break }
                await read(id)
                guard generation == scanGeneration else { break }
                await match(id)
            }
            if generation == scanGeneration { running = false }
        }
    }

    /// Auto sends the whole photo. No counting, no cutting, no read on this Mac.
    private func identifyPhoto(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let generation = scanGeneration
        let url = item.url
        setIdentifyStage(id, .identifying)
        let image = await Task.detached(priority: .userInitiated) { PhotoReader.loadImage(url) }.value
        guard generation == scanGeneration, items.contains(where: { $0.id == id }) else { return }
        guard let image else {
            update(id) { $0.status = .failed("This file couldn’t be opened as a photo.") }
            return
        }
        update(id) { item in
            item.input = image
            item.sentWholePhoto = true
        }
        if await adoptHeldResult(id) { return }
        guard CardIdentifier.isConfigured() else {
            update(id) { $0.status = .failed("The card identifier is not set up. Put card-webhook.json in iCloud Drive → PokemonTracker, the same folder as the Mac.") }
            return
        }
        guard await CardIdentifier.shared.submit(itemID: id, generation: generation, image: image, language: "", expectsList: true) else {
            let detail = CardIdentifier.shared.failure.isEmpty ? "The card identifier could not be reached." : "The card identifier could not be reached (\(CardIdentifier.shared.failure))."
            update(id) { $0.status = .failed(detail) }
            return
        }
    }

    /// One photo came back as several cards. Each card is searched on TCGPlayer.
    func finishIdentifierList(_ id: UUID, generation: Int, cards: [CardIdentifier.ParsedCard], partial: Bool, error: String) async {
        guard generation == scanGeneration, let source = items.first(where: { $0.id == id }), !source.ignoreIdentifier else { return }
        setIdentifyStage(id, .received)
        guard !cards.isEmpty else {
            let reason = error.isEmpty ? "The identifier could not read this photo." : error
            update(id) { $0.status = .failed(reason) }
            return
        }
        if cards.count == 1, let card = cards.first {
            await finishIdentifier(id, generation: generation, card: card, partial: partial || !error.isEmpty, usePhoto: false)
            return
        }
        guard let image = source.input ?? PhotoReader.loadImage(source.url) else {
            update(id) { $0.status = .failed("This file couldn’t be opened as a photo.") }
            return
        }
        var summary = "Found \(cards.count) cards."
        if partial { summary += " Part of the photo could not be identified." }
        if !error.isEmpty { summary += " \(error)" }
        var group = PhotoGroup(url: source.url, photo: source.photo ?? UIImage(cgImage: image), image: image, boxes: [], summary: summary, fromIdentifier: true)
        group.intake = source.intake
        let position = items.firstIndex { $0.id == id } ?? items.count
        items.removeAll { $0.id == id }
        groups.append(group)
        let children = cards.enumerated().map { index, card in
            var child = PhotoItem(url: source.url, photo: group.photo, groupID: group.id, cardNumber: index + 1, place: card.position, input: nil)
            child.intake = source.intake
            return child
        }
        items.insert(contentsOf: children, at: min(position, items.count))
        if selectedID == id { select(group: group.id) }
        for (child, card) in zip(children, cards) {
            guard generation == scanGeneration, items.contains(where: { $0.id == child.id }) else { return }
            await searchIdentified(child.id, card: card, partial: false)
        }
    }

    /// A result that arrived before the photo was on screen, kept for a short while.
    private var heldResult: (cards: [CardIdentifier.ParsedCard], partial: Bool, error: String, at: Date)?

    /// The identifier already sent an answer for the photo that is waiting.
    func finishUnmatched(cards: [CardIdentifier.ParsedCard], partial: Bool, error: String) async {
        let waiting = items.filter { isIdentifying($0) && !$0.ignoreIdentifier }
        if let item = waiting.last {
            heldResult = nil
            if cards.isEmpty {
                let reason = error.isEmpty ? "The identifier could not read this photo." : error
                update(item.id) { $0.status = .failed(reason) }
            } else {
                await finishIdentifierList(item.id, generation: scanGeneration, cards: cards, partial: partial, error: error)
            }
            return
        }
        guard !cards.isEmpty else { return }
        if let item = items.last(where: { $0.groupID == nil }) {
            await finishIdentifierList(item.id, generation: scanGeneration, cards: cards, partial: partial, error: error)
            return
        }
        heldResult = (cards, partial, error, Date())
    }

    /// Uses a saved answer when Auto is about to send this photo.
    private func adoptHeldResult(_ id: UUID) async -> Bool {
        guard mode == .auto, let held = heldResult, Date().timeIntervalSince(held.at) < 20 * 60, !held.cards.isEmpty else { return false }
        heldResult = nil
        await finishIdentifierList(id, generation: scanGeneration, cards: held.cards, partial: held.partial, error: held.error)
        return true
    }

    /// The return address changed. Photos still waiting are sent again.
    func resendIdentifying() async {
        let generation = scanGeneration
        let waiting = items.filter { isIdentifying($0) && !$0.ignoreIdentifier }
        for item in waiting {
            guard generation == scanGeneration, items.contains(where: { $0.id == item.id }) else { return }
            let image = item.input ?? item.crop ?? PhotoReader.loadImage(item.url)
            guard let image else { continue }
            update(item.id) {
                $0.input = image
                $0.message = "The return address changed. Sending the photo again."
            }
            setIdentifyStage(item.id, .identifying)
            let language = item.sentWholePhoto ? "" : item.reading.language
            guard await CardIdentifier.shared.submit(itemID: item.id, generation: generation, image: image, language: language, expectsList: item.sentWholePhoto) else {
                let detail = CardIdentifier.shared.failure.isEmpty ? "The card identifier could not be reached." : "The card identifier could not be reached (\(CardIdentifier.shared.failure))."
                update(item.id) { $0.status = .failed(detail) }
                continue
            }
        }
    }

    private func isIdentifying(_ item: PhotoItem) -> Bool {
        if let stage = item.identifyStage {
            return stage == .identifying || stage == .sending || stage == .waiting || stage == .received
        }
        if case .working(let text) = item.status {
            switch text {
            case "Identifying…", "Identifying", "Sending to AI bot", "Waiting on results", "Received results":
                return true
            default:
                return false
            }
        }
        return false
    }

    /// The identifier names the card. TCGPlayer search then uses that name and number.
    /// If the identifier cannot be reached, the photo is matched on this Mac as before.
    func finishIdentifier(_ id: UUID, generation: Int, card: CardIdentifier.ParsedCard, partial: Bool, usePhoto: Bool = true) async {
        guard generation == scanGeneration, let item = items.first(where: { $0.id == id }), !item.ignoreIdentifier else { return }
        setIdentifyStage(id, .received)
        if !card.position.isEmpty { update(id) { $0.place = card.position } }
        await searchIdentified(id, card: card, partial: partial, photo: usePhoto ? (item.crop ?? item.input) : nil, art: usePhoto ? item.art : nil)
    }

    private func searchIdentified(_ id: UUID, card: CardIdentifier.ParsedCard, partial: Bool, photo: CGImage? = nil, art: ArtPrint? = nil) async {
        let reading = card.asReading()
        update(id) { $0.reading = reading }
        setIdentifyStage(id, .processing)
        let outcome = await matcher.match(reading: reading, art: art, photo: photo) { text in
            await PhotoIDStore.shared.update(id) { $0.status = .working(text) }
        }
        apply(outcome, to: id, note: card.reviewNote(partial: partial), needsReview: card.needsReview)
    }

    func identifierMissed(_ id: UUID, generation: Int, reason: String, scanLocally: Bool = true) async {
        guard generation == scanGeneration, let item = items.first(where: { $0.id == id }), !item.ignoreIdentifier else { return }
        if !scanLocally {
            update(id) { $0.status = .failed(reason) }
            return
        }
        await match(id, useIdentifier: false)
        update(id) { item in
            let prefix = reason
            if let message = item.message, !message.isEmpty {
                item.message = "\(prefix) \(message)"
            } else {
                item.message = prefix
            }
        }
    }

    private func read(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let url = item.url
        let input = item.input
        update(id) { $0.status = .working("Reading the card…") }
        let analysis = await Task.detached(priority: .userInitiated) {
            input.map { PhotoReader.analyze(image: $0, alreadyCropped: true) } ?? PhotoReader.analyze(url: url)
        }.value
        guard let analysis else {
            update(id) { $0.status = .failed("This file couldn’t be opened as a photo.") }
            return
        }
        update(id) { item in
            item.crop = analysis.crop
            item.art = analysis.art
            item.issues = analysis.issues
            item.condition = analysis.condition
            item.reading = analysis.reading
        }
        await applySavedReading(id)
    }

    /// Reuses a name, number, or other text you corrected on a photo that looks like this one.
    private func applySavedReading(_ id: UUID) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let crop = item.crop ?? item.input
        let reading = item.reading
        guard let crop else { return }
        let applied = await Task.detached(priority: .userInitiated) { () -> CardMemory.AppliedReading? in
            guard let vector = CardIndex.shared?.embed(crop) else { return nil }
            return CardMemory.shared.apply(to: reading, vector: vector)
        }.value
        guard let applied, applied.note != nil else { return }
        update(id) {
            $0.reading = applied.reading
            $0.memoryNote = applied.note
        }
    }

    private func match(_ id: UUID, useIdentifier: Bool = true) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if case .failed = item.status { return }
        guard item.crop != nil || !item.reading.number.isEmpty || !item.reading.name.isEmpty else {
            update(id) { $0.status = .done; $0.message = item.issues.first(where: { $0.kind == .noCard })?.message ?? "No card was found in this photo." }
            return
        }
        if useIdentifier, !item.ignoreIdentifier, CardIdentifier.isConfigured(), let image = item.crop ?? item.input {
            setIdentifyStage(id, .identifying)
            let language = item.reading.language
            let generation = scanGeneration
            if await CardIdentifier.shared.submit(itemID: id, generation: generation, image: image, language: language) {
                return
            }
            let detail = CardIdentifier.shared.failure.isEmpty ? "" : " (\(CardIdentifier.shared.failure))"
            update(id) { $0.message = "The card identifier could not be reached\(detail). Matching from the photo on this Mac." }
        }
        setIdentifyStage(id, .processing)
        let reading = item.reading
        let art = item.art
        let crop = item.crop
        let matcher = matcher
        let outcome = await Task.detached(priority: .userInitiated) {
            await matcher.match(reading: reading, art: art, photo: crop) { text in
                await PhotoIDStore.shared.update(id) { $0.status = .working(text) }
            }
        }.value
        apply(outcome, to: id, note: nil, needsReview: false)
    }

    private func apply(_ outcome: MatchOutcome, to id: UUID, note: String?, needsReview: Bool) {
        update(id) { item in
            item.matches = outcome.matches
            item.equivalents = outcome.equivalents
            item.message = outcome.message
            if !outcome.englishName.isEmpty && item.reading.englishName.isEmpty {
                item.reading.englishName = outcome.englishName
                item.reading.englishNameSource = outcome.englishNameSource
            }
            if item.matches.isEmpty && !item.equivalents.isEmpty {
                item.message = "TCGPlayer doesn’t seem to list this exact \(item.reading.language) card. The English printings of the same Pokémon are shown below."
            }
            if !outcome.matches.isEmpty, item.issues.contains(where: { $0.kind == .noCard }) {
                item.issues.removeAll { $0.kind == .noCard }
                item.message = "The printed text couldn’t be read, so these matches are based on the artwork alone. Check the number on your card."
            }
            if let note {
                item.message = item.message.map { "\(note) \($0)" } ?? note
            }
            if needsReview, !item.matches.isEmpty {
                item.matches[0].badge = "Review"
            }
            item.chosenMatchID = (item.matches.first ?? item.equivalents.first)?.id
            item.status = .done
        }
    }

    // MARK: Spreadsheet

    func spreadsheet() -> String {
        let currency = CurrencyStore.shared.displayCode
        var header = ["Photo", "Name", "Set", "Number", "Version", "TCGPlayer link", "Market (USD)", "Market updated", "Low (USD)", "Mid (USD)", "Confidence"]
        if currency != "USD" { header.insert("Market (\(currency))", at: 7) }
        var rows = [header]
        let dates = DateFormatter()
        dates.dateFormat = "yyyy-MM-dd HH:mm"
        for item in items {
            guard let match = item.chosenMatch else {
                rows.append([item.groupID == nil ? item.url.lastPathComponent : "\(item.url.lastPathComponent) #\(item.cardNumber)", "Not identified", "", "", "", "", "", "", "", "", ""] + (currency != "USD" ? [""] : []))
                continue
            }
            let chosen = item.version(for: match)
            let price = match.versions.first { $0.printing == chosen }
            let versionText = chosen ?? "Not chosen: \(match.versions.map(\.printing).joined(separator: " / "))"
            func money(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "" }
            var row = [
                item.groupID == nil ? item.url.lastPathComponent : "\(item.url.lastPathComponent) #\(item.cardNumber)", match.card.name, match.card.set.name, match.card.numberLabel, versionText, match.url,
                money(price?.market), price?.marketUpdated.map { dates.string(from: $0) } ?? "", money(price?.low), money(price?.mid), match.badge ?? "\(match.score)/100"
            ]
            if currency != "USD" {
                row.insert(price?.market.map { String(format: "%.2f", CurrencyStore.shared.fromUSD($0)) } ?? "", at: 7)
            }
            rows.append(row)
        }
        return rows.map { row in
            row.map { cell in
                cell.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"\(cell.replacingOccurrences(of: "\"", with: "\"\""))\"" : cell
            }.joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }
}


struct PhotoIDView: View {
    @Environment(Session.self) private var session
    @State private var store = PhotoIDStore.shared
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showingCamera = false
    @State private var selecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var listenAddress = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                controls
                if store.items.isEmpty && store.groups.isEmpty {
                    emptyState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    PhotoIDList(store: store, selecting: selecting, selectedIDs: $selectedIDs)
                }
            }
            .background(Theme.bg)
            .toolbarBackground(Theme.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationTitle("Photo ID")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: pickerItems) { _, items in
            Task { await importPicks(items) }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPicker { url in
                PhotoIDStore.shared.add([url], intake: .camera)
            }
            .ignoresSafeArea()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(store.mode.help)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                if !store.callbackURL.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(store.callbackURL)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                            .textSelection(.enabled)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button("Copy") {
                            UIPasteboard.general.string = store.callbackURL
                            session.showBanner("Copied the listen address.")
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                    Text(store.listening ? "Listening for packets." : "Not connected yet. Keep Photo ID open.")
                        .font(.system(size: 11))
                        .foregroundStyle(store.listening ? Theme.muted : Theme.down)
                    if !store.packetNote.isEmpty {
                        Text(store.packetNote)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                    }
                }
                HStack(spacing: 8) {
                    TextField("Listen on smee URL", text: $listenAddress)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Listen") {
                        let url = listenAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !url.isEmpty else { return }
                        Task {
                            let ok = await CardIdentifier.shared.adoptCallback(url)
                            session.showBanner(ok ? "Listening on that address. Send the result again." : "Could not listen on that address.", error: !ok)
                        }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(listenAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Picker("How many cards per photo", selection: Binding(get: { store.mode }, set: { store.mode = $0 })) {
                ForEach(ScanMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 12, matching: .images) {
                    Text("Add photos")
                }
                .buttonStyle(GoldButtonStyle())
                Button("Camera") { showingCamera = true }
                    .buttonStyle(QuietButtonStyle())
            }
            let identifiable = store.items.filter { $0.status == .done || $0.reading.hasFirstEdition }
            let ready = store.items.filter { $0.bundlePick != nil }
            let visibleIDs = Set(store.items.map(\.id))
            let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedIDs)
            if !store.items.isEmpty {
                HStack {
                    if selecting {
                        Button(allSelected ? "Deselect" : "Select all") {
                            if allSelected { selectedIDs.removeAll() } else { selectedIDs = visibleIDs }
                        }
                        .buttonStyle(QuietButtonStyle())
                        Button("Cancel") {
                            selecting = false
                            selectedIDs.removeAll()
                        }
                        .buttonStyle(QuietButtonStyle())
                    } else {
                        Button("Select") { selecting = true }
                            .buttonStyle(QuietButtonStyle())
                    }
                    if identifiable.contains(where: { $0.reading.hasFirstEdition }) {
                        Button("1st Edition off") {
                            store.setFirstEdition(false, itemIDs: selecting && !selectedIDs.isEmpty ? selectedIDs : nil)
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                }
            }
            if !ready.isEmpty {
                ConditionChooser(value: store.bundleCondition) { store.bundleCondition = $0 }
                Button(selecting ? "Add selected to bundle" : "Add identified to bundle") {
                    let list = selecting ? ready.filter { selectedIDs.contains($0.id) } : ready
                    let added = store.addToBundle(list, session: session)
                    session.showBanner(added == 0 ? "Identify a card first, then add it to the bundle." : "Added \(added) card\(added == 1 ? "" : "s") to the bundle.", error: added == 0)
                }
                .buttonStyle(GoldButtonStyle())
            }
            HStack {
                if store.lastJobAvailable {
                    Button("Restore last job") {
                        Task { await store.restoreLastJob() }
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                Button("Spreadsheet") { shareSpreadsheet() }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(store.items.isEmpty)
                if store.rememberedCount > 0 {
                    Button("Forget saved photos") {
                        store.forgetSavedPhotos()
                        session.showBanner("Forgot the saved photos.")
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                if !store.items.isEmpty {
                    Button("Clear all") { store.clear() }
                        .buttonStyle(QuietButtonStyle())
                }
            }
        }
        .padding(16)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.viewfinder").font(.system(size: 48)).foregroundStyle(Theme.gold)
            Text("Identify cards from a photo").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
            Text("Take a photo or add one from your library. Auto, one card, or several. Matches go to TCGPlayer so you can add them to inventory or a bundle.")
                .multilineTextAlignment(.center)
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .padding(.horizontal, 20)
            PhotosPicker(selection: $pickerItems, maxSelectionCount: 12, matching: .images) {
                Text("Add photos")
            }
            .buttonStyle(GoldButtonStyle())
            Button("Camera") { showingCamera = true }
                .buttonStyle(QuietButtonStyle())
        }
        .padding(16)
    }

    private func importPicks(_ items: [PhotosPickerItem]) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoID", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let url = folder.appendingPathComponent("photo \(Date().timeIntervalSince1970)-\(index).jpg")
            try? data.write(to: url)
            urls.append(url)
        }
        await MainActor.run {
            pickerItems = []
            if !urls.isEmpty { PhotoIDStore.shared.add(urls, intake: .library) }
        }
    }

    private func shareSpreadsheet() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Photo ID results.csv")
        do {
            try store.spreadsheet().write(to: url, atomically: true, encoding: .utf8)
            let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }?
                .rootViewController?
                .present(av, animated: true)
            session.showBanner("Saved \(url.lastPathComponent).")
        } catch {
            session.showBanner("Couldn’t save the spreadsheet: \(error.localizedDescription)", error: true)
        }
    }
}

private struct PhotoIDList: View {
    var store: PhotoIDStore
    var selecting: Bool
    @Binding var selectedIDs: Set<UUID>

    var body: some View {
        List {
            ForEach(store.entries) { entry in
                PhotoIDEntryRow(entry: entry, store: store, selecting: selecting, selectedIDs: $selectedIDs)
                    .listRowBackground(Theme.surface.opacity(0.5))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .safeAreaPadding(.bottom, 88)
    }
}

private struct PhotoIDEntryRow: View {
    var entry: ListEntry
    var store: PhotoIDStore
    var selecting: Bool
    @Binding var selectedIDs: Set<UUID>

    var body: some View {
        switch entry {
        case .group(let group):
            PhotoIDGroupRow(group: group, store: store, selecting: selecting, selectedIDs: $selectedIDs)
        case .item(let item):
            PhotoIDItemRow(item: item, store: store, selecting: selecting, selectedIDs: $selectedIDs)
        }
    }
}

private struct PhotoIDGroupRow: View {
    var group: PhotoGroup
    var store: PhotoIDStore
    var selecting: Bool
    @Binding var selectedIDs: Set<UUID>

    private var cards: [PhotoItem] { store.children(of: group.id) }
    private var ids: Set<UUID> { Set(cards.map(\.id)) }
    private var selected: Bool { !ids.isEmpty && ids.isSubset(of: selectedIDs) }

    var body: some View {
        if selecting {
            Button(action: toggle) {
                GroupRow(group: group, cards: cards, selected: selected)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                BulkPhotoView(group: group, store: store)
            } label: {
                GroupRow(group: group, cards: cards, selected: false)
            }
        }
    }

    private func toggle() {
        if selected {
            selectedIDs.subtract(ids)
        } else {
            selectedIDs.formUnion(ids)
        }
    }
}

private struct PhotoIDItemRow: View {
    var item: PhotoItem
    var store: PhotoIDStore
    var selecting: Bool
    @Binding var selectedIDs: Set<UUID>

    var body: some View {
        if selecting {
            Button {
                if selectedIDs.contains(item.id) {
                    selectedIDs.remove(item.id)
                } else {
                    selectedIDs.insert(item.id)
                }
            } label: {
                PhotoRow(item: item, selected: selectedIDs.contains(item.id))
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                PhotoResultView(itemID: item.id, store: store)
            } label: {
                PhotoRow(item: item, selected: false)
            }
        }
    }
}

private struct GroupRow: View {
    var group: PhotoGroup
    var cards: [PhotoItem]
    var selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let photo = group.photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFit()
                } else {
                    Theme.surface2.aspectRatio(4 / 3, contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack {
                Text("\(identified) of \(cards.count) identified")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                if group.intake == .bot {
                    Text("BOT SENT")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.gold)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(8)
        .background(selected ? Theme.surface2 : Theme.surface.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var identified: Int {
        cards.filter { $0.bundlePick != nil }.count
    }
}

private struct PhotoItemPreview: View {
    var item: PhotoItem
    var width: CGFloat

    var body: some View {
        Group {
            if let url = item.listingImageURL {
                CardThumb(urlString: url, width: width)
            } else if let photo = item.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: width * 1.4)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.surface2)
                    .frame(width: width, height: width * 1.4)
            }
        }
        .frame(width: width, height: width * 1.4, alignment: .center)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

private struct PhotoRow: View {
    var item: PhotoItem
    var selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            PhotoItemPreview(item: item, width: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.chosenMatch?.card.name ?? item.name)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    if item.intake == .bot {
                        Text("BOT SENT")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.gold)
                            .clipShape(Capsule())
                    }
                }
                status
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(selected ? Theme.surface2 : Theme.surface.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var status: some View {
        switch item.status {
        case .waiting:
            Text("Waiting…").font(.system(size: 11)).foregroundStyle(Theme.faint)
        case .working(let text):
            if let stage = item.identifyStage, let started = item.identifyStageStarted {
                IdentifyProgressBar(stage: stage, started: started, compact: true)
            } else {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(text).lineLimit(1)
                }
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        case .failed(let text):
            Text(text).font(.system(size: 11)).foregroundStyle(Theme.down).lineLimit(2)
        case .done:
            if let match = item.chosenMatch {
                Text("\(match.card.set.name) · \(match.score)/100 · tap to review")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            } else {
                Text("Not identified").font(.system(size: 11)).foregroundStyle(Theme.down)
            }
        }
    }
}

// MARK: Bulk photo

private struct BulkPhotoView: View {
    var group: PhotoGroup
    var store: PhotoIDStore
    @Environment(Session.self) private var session
    @State private var rows = 3
    @State private var columns = 3

    private var cards: [PhotoItem] { store.children(of: group.id) }
    private var ready: [PhotoItem] { cards.filter { $0.bundlePick != nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(group.name).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                preview
                Text(group.summary)
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                Text("\(ready.count) of \(cards.count) identified")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                HStack {
                    if !group.fromIdentifier {
                        Button("Find cards again") { store.rescan(group.id) }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(store.isBusy)
                        Button("Treat as one card") { store.treatAsOne(group.id) }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(store.isBusy)
                    }
                    Spacer()
                }
                if cards.contains(where: { $0.reading.hasFirstEdition }) {
                    Button("1st Edition off") {
                        store.setFirstEdition(false, itemIDs: Set(cards.map(\.id)))
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                if !ready.isEmpty {
                    ConditionChooser(value: store.bundleCondition) { store.bundleCondition = $0 }
                    Button("Add identified to bundle") { addBundle() }
                        .buttonStyle(GoldButtonStyle())
                }
                if !group.fromIdentifier {
                    HStack {
                        Stepper("Rows \(rows)", value: $rows, in: 1...9)
                        Stepper("Columns \(columns)", value: $columns, in: 1...9)
                        Button("Split as \(rows)×\(columns) grid") { store.rescan(group.id, rows: rows, columns: columns) }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(store.isBusy)
                    }
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Text("If the count is wrong, type the rows and columns of the layout (for a binder page, try 3×3) and split as a grid. Empty pockets are skipped.")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                Text("Identified cards")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 4)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                    ForEach(cards) { item in
                        NavigationLink {
                            PhotoResultView(itemID: item.id, store: store)
                        } label: {
                            VStack(spacing: 4) {
                                PhotoItemPreview(item: item, width: 64)
                                Text(item.chosenMatch?.card.name ?? statusText(item))
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(20)
        }
        .background(Theme.bg)
        .toolbarBackground(Theme.bg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private var preview: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let photo = group.photo {
                    Image(uiImage: photo).resizable().scaledToFit()
                }
                let size = fittedSize(in: geo.size)
                ForEach(Array(group.boxes.enumerated()), id: \.offset) { index, box in
                    let frame = CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height)
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(Theme.gold, lineWidth: 1.5)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                    Text("\(index + 1)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Theme.gold).foregroundStyle(Theme.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .offset(x: frame.minX + 3, y: frame.minY + 3)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
    }

    private func fittedSize(in size: CGSize) -> CGSize {
        let photo = group.photo?.size ?? CGSize(width: group.image.width, height: group.image.height)
        guard photo.width > 0, photo.height > 0 else { return size }
        let scale = min(size.width / photo.width, size.height / photo.height)
        return CGSize(width: photo.width * scale, height: photo.height * scale)
    }

    private func statusText(_ item: PhotoItem) -> String {
        switch item.status {
        case .waiting: "Waiting…"
        case .working(let text): item.identifyStage?.title ?? text
        case .failed(let text): text
        case .done: "Not identified"
        }
    }

    private func addBundle() {
        let added = store.addToBundle(ready, session: session)
        session.showBanner(added == 0 ? "Identify a card first, then add it to the bundle." : "Added \(added) card\(added == 1 ? "" : "s") to the bundle.", error: added == 0)
    }
}

// MARK: Results for one photo

private struct PhotoResultView: View {
    var itemID: UUID
    var store: PhotoIDStore
    @Environment(Session.self) private var session
    @State private var reading = CardReading()
    @State private var cardQuery = ""
    @State private var cardResults: [RemoteCard] = []
    @State private var searchingCards = false
    @State private var cardSearchNote: String?
    @State private var pickingID: String?

    private var item: PhotoItem {
        store.items.first { $0.id == itemID } ?? PhotoItem(url: URL(fileURLWithPath: "/dev/null"))
    }

    var body: some View {
        resultBody
            .background(Theme.bg)
            .toolbarBackground(Theme.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { reading = item.reading }
            .onChange(of: item.reading) { _, new in reading = new }
            .onChange(of: item.status) { _, new in
                if new == .done || new == .waiting { pickingID = nil }
            }
    }

    private var resultBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(item.name).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    if case .working = item.status, item.identifyStage == nil {
                        ProgressView().controlSize(.small)
                    } else if item.bundlePick != nil {
                        Button("Add to bundle") {
                            addBundle([item])
                        }
                        .buttonStyle(GoldButtonStyle())
                    }
                }
                if let stage = item.identifyStage, let started = item.identifyStageStarted {
                    IdentifyProgressBar(stage: stage, started: started)
                }
                if case .failed(let text) = item.status {
                    notice(text, symbol: "xmark.octagon", color: Theme.down)
                }
                ForEach(item.issues) { issue in
                    notice(issue.message, symbol: "exclamationmark.triangle", color: .orange)
                }
                readingCard
                if item.reading.isForeign {
                    notice(foreignNotice, symbol: "globe", color: Theme.gold)
                }
                if let message = item.message {
                    notice(message, symbol: "info.circle", color: Theme.gold)
                }
                if let note = item.memoryNote {
                    notice(note, symbol: "photo", color: Theme.gold)
                }
                if item.reading.isForeign && !item.matches.isEmpty {
                    sectionTitle("Your \(item.reading.language) card on TCGPlayer")
                }
                ForEach(Array(item.matches.enumerated()), id: \.element.id) { rank, match in
                    MatchCard(rank: rank + 1, match: match, item: item, store: store)
                }
                if !item.equivalents.isEmpty {
                    sectionTitle("English version")
                    Text("English printings of \(item.reading.englishName.isEmpty ? "this Pokémon" : item.reading.englishName), closest artwork first. They are different cards with their own prices.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    ForEach(Array(item.equivalents.enumerated()), id: \.element.id) { rank, match in
                        MatchCard(rank: rank + 1, match: match, item: item, store: store)
                    }
                }
                if let condition = item.condition, !(item.matches.isEmpty && item.equivalents.isEmpty) {
                    conditionCard(condition)
                }
                if item.status == .done || isFailed || !cardResults.isEmpty {
                    cardSearch
                }
            }
            .padding(20)
        }
    }

    private func addBundle(_ list: [PhotoItem]) {
        let added = store.addToBundle(list, session: session)
        if added == 0 {
            session.showBanner("Identify the card first, then add it to the bundle.", error: true)
        } else {
            session.showBanner(added == 1 ? "Added to the bundle." : "Added \(added) cards to the bundle.")
        }
    }

    private var cardSearch: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Not these? Search for the card")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Text("Pick the right card if it is not in the matches above. This photo is remembered for next time.")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
            HStack(spacing: 8) {
                TextField("Name, set, or number", text: $cardQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { runCardSearch() }
                Button("Search") { runCardSearch() }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(searchingCards || cardQuery.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                if searchingCards { ProgressView().controlSize(.small) }
            }
            if let cardSearchNote {
                Text(cardSearchNote).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            ForEach(cardResults) { card in
                Button { store.useSearchedCard(card, on: item.id); pickingID = card.id } label: {
                    HStack(spacing: 10) {
                        CardThumb(urlString: card.images?.small, width: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                            Text(card.subtitle).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if pickingID == card.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Use this card")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Theme.gold)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(6)
                    .background(Theme.surface2.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(pickingID != nil)
            }
        }
        .cardSurface()
    }

    private func runCardSearch() {
        let query = cardQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return }
        searchingCards = true
        cardSearchNote = nil
        cardResults = []
        Task {
            do {
                let (_, page) = try await PokemonAPI().search(query: query, limit: 8)
                cardResults = Array(page.data.prefix(8))
                cardSearchNote = cardResults.isEmpty ? "No cards matched that search." : nil
            } catch {
                cardSearchNote = error.localizedDescription
            }
            searchingCards = false
        }
    }

    private var readingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("What was read").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Button("Search again") {
                    var edited = reading
                    if edited.isForeign, edited.englishName.isEmpty, let dex = Int(edited.dexNumber), let name = PokemonNames.english(dex: dex) {
                        edited.englishName = name
                        edited.englishNameSource = "from Pokédex number \(dex)"
                    } else if edited.englishName != item.reading.englishName {
                        edited.englishNameSource = "typed in"
                    }
                    let before = item.reading
                    let crop = item.crop ?? item.input
                    let fromBulk = item.groupID != nil
                    store.update(item.id) { $0.reading = edited }
                    store.rememberCorrections(before: before, after: edited, crop: crop, fromBulk: fromBulk)
                    store.searchAgain(item.id)
                }
                .buttonStyle(GoldButtonStyle())
                .disabled(item.status != .done && !isFailed)
            }
            Text("Fix anything that was misread, or fill in a blank, then press Search again. Remember this photo: those corrections are used the next time a similar photo is read.")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    field("Name", $reading.name)
                    field("Number", $reading.number, hint: "e.g. 4/102")
                    field("HP", $reading.hp)
                }
                GridRow {
                    field("Set code", $reading.setCode, hint: "e.g. MEW")
                    field("Copyright year", $reading.copyrightYear)
                    field("Illustrator", $reading.illustrator)
                }
                if reading.isForeign {
                    GridRow {
                        field("English name", $reading.englishName, hint: "e.g. Pikachu")
                        field("Pokédex number", $reading.dexNumber, hint: "e.g. 25")
                        Text(reading.englishNameSource.isEmpty ? "" : "Name \(reading.englishNameSource)")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                }
                GridRow {
                    field("Language", $reading.language)
                    field("Rarity", $reading.rarity)
                    Toggle("1st Edition stamp", isOn: Binding(
                        get: { reading.hasFirstEdition },
                        set: { on in
                            reading.stamps.removeAll { $0.hasPrefix("1st Edition") }
                            if on { reading.stamps.append("1st Edition") }
                        }
                    ))
                    .toggleStyle(.switch)
                    .foregroundStyle(Theme.muted)
                }
            }
            if !item.reading.unclear.isEmpty {
                DisclosureGroup("Unclear in the photo (\(item.reading.unclear.count))") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(item.reading.unclear, id: \.self) { Text("• \($0)") }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
        .cardSurface()
    }

    private var foreignNotice: String {
        var text = "This looks like a \(item.reading.language) card."
        if !item.reading.englishName.isEmpty {
            text += " The Pokémon is \(item.reading.englishName) (\(item.reading.englishNameSource))."
        }
        return text + " TCGPlayer mostly lists English cards and doesn’t sell every \(item.reading.language) printing. The name, number, set, and rarity are searched the same way as Research."
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 4)
    }

    private var isFailed: Bool {
        if case .failed = item.status { return true }
        return false
    }

    private func field(_ label: String, _ text: Binding<String>, hint: String = "unclear") -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.faint)
            TextField(hint, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func conditionCard(_ condition: ConditionEstimate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Condition notes · photo estimate only, not a real grade")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Group {
                Text("Centering: \(condition.centering)")
                Text("Edges: \(condition.edges)")
                Text("Corners: \(condition.corners)")
                Text("Surface: \(condition.surface)")
            }
            .font(.system(size: 12)).foregroundStyle(Theme.muted)
            Text("TCGPlayer prices depend on condition (Near Mint, Lightly Played, and so on). Check the card in hand before you rely on a condition price.")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .cardSurface()
    }
}

private func notice(_ text: String, symbol: String, color: Color) -> some View {
    HStack(alignment: .top, spacing: 8) {
        Image(systemName: symbol).foregroundStyle(color)
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.text)
        Spacer(minLength: 0)
    }
    .padding(10)
    .background(color.opacity(0.12))
    .clipShape(RoundedRectangle(cornerRadius: 8))
}

private struct MatchCard: View {
    var rank: Int
    var match: CardMatch
    var item: PhotoItem
    var store: PhotoIDStore
    @Environment(Session.self) private var session
    @State private var showClues = false

    private var chosen: Bool { item.chosenMatch?.id == match.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    pictures
                    matchDetails
                }
                VStack(alignment: .leading, spacing: 12) {
                    pictures
                    matchDetails
                }
            }
            if !match.unverified.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What I couldn’t verify").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                    ForEach(match.unverified, id: \.self) { note in
                        Text("• \(note)").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                }
            }
            DisclosureGroup("How the score was worked out", isExpanded: $showClues) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(match.clues, id: \.self) { Text($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 11)).foregroundStyle(Theme.faint)
            ViewThatFits(in: .horizontal) {
                matchActions
                VStack(alignment: .leading, spacing: 8) { matchActions }
            }
        }
        .cardSurface()
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(chosen ? Theme.gold.opacity(0.7) : .clear, lineWidth: 1.5))
    }

    private var matchActions: some View {
        HStack {
            Button(chosen ? "This is my card ✓" : "This is my card") {
                store.update(item.id) { $0.chosenMatchID = match.id }
                var picked = item
                picked.chosenMatchID = match.id
                store.rememberConfirmed(picked, match: match, pickedFromSearch: false)
                session.showBanner("Remembered this photo.")
            }
            .buttonStyle(QuietButtonStyle())
            if match.onTCGPlayer {
                Button("Add to bundle") { addToBundle() }
                    .buttonStyle(QuietButtonStyle())
                Button("Add to collection…") { addToCollection() }
                    .buttonStyle(GoldButtonStyle())
            }
        }
    }

    private var matchDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("#\(rank)").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.faint)
                Text(match.card.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                Spacer(minLength: 8)
                scoreBadge
            }
            Text([match.card.set.name, match.card.numberLabel, match.card.rarity ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
            Text(match.reason).font(.system(size: 12)).foregroundStyle(Theme.text)
            if let url = URL(string: match.url) {
                Link(match.onTCGPlayer ? "Open on TCGPlayer" : "Search TCGPlayer", destination: url)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.gold)
            }
            versions
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var pictures: some View {
        HStack(spacing: 8) {
            VStack(spacing: 4) {
                CardThumb(urlString: match.card.images?.large ?? match.card.images?.small, width: 130)
                Text("TCGPlayer").font(.system(size: 10)).foregroundStyle(Theme.faint)
            }
            VStack(spacing: 4) {
                Group {
                    if let crop = item.crop {
                        Image(decorative: crop, scale: 1).resizable().scaledToFit()
                    } else if let photo = item.photo {
                        Image(uiImage: photo).resizable().scaledToFit()
                    }
                }
                .frame(width: 88, height: 123)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                Text("Your photo").font(.system(size: 10)).foregroundStyle(Theme.faint)
            }
        }
    }

    private var scoreBadge: some View {
        let label = match.badge ?? "\(match.score)/100"
        let color = match.badge != nil ? Theme.gold : (match.score >= 80 ? Theme.up : (match.score >= 55 ? Theme.gold : Theme.down))
        return Text(label)
            .font(.system(size: 13, weight: .bold)).monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18)).foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var versions: some View {
        if match.versions.isEmpty {
            if match.onTCGPlayer {
                Text("TCGPlayer didn’t return prices for this card. Try again in a minute.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(match.versions.count > 1 && item.version(for: match) == nil ? "Pick your version:" : "Version")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint)
                ForEach(match.versions) { version in
                    versionRow(version)
                }
                Text("Near Mint prices from TCGPlayer, checked \(match.fetchedAt.formatted(date: .abbreviated, time: .shortened)). Low and mid are current listings before shipping.")
                    .font(.system(size: 10)).foregroundStyle(Theme.faint)
            }
            .padding(.top, 4)
        }
    }

    private func versionRow(_ version: VersionPrice) -> some View {
        let picked = item.version(for: match) == version.printing
        return Button {
            store.update(item.id) { $0.chosenVersion[match.id] = version.printing }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: picked ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(picked ? Theme.gold : Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(version.printing).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                    if let market = version.market {
                        Text("Market \(Money.usd(market))").figure(12, weight: .semibold).foregroundStyle(Theme.text)
                        if let updated = version.marketUpdated {
                            Text("updated \(updated.formatted(date: .abbreviated, time: .omitted))").font(.system(size: 10)).foregroundStyle(Theme.faint)
                        }
                    } else {
                        Text("No recent TCGPlayer sales for this version").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                    Text("Low \(version.low.map(Money.usd) ?? "—") · Mid \(version.mid.map(Money.usd) ?? "—") · \(version.listings) listed")
                        .figure(10).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4).padding(.horizontal, 8)
            .background(picked ? Theme.surface2 : .clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func addToBundle() {
        store.update(item.id) { $0.chosenMatchID = match.id }
        var picked = item
        picked.chosenMatchID = match.id
        let added = store.addToBundle([picked], session: session)
        session.showBanner(added == 0 ? "Couldn’t add this card to the bundle." : "Added to the bundle.", error: added == 0)
    }

    private func addToCollection() {
        store.update(item.id) { $0.chosenMatchID = match.id }
        var picked = item
        picked.chosenMatchID = match.id
        store.rememberConfirmed(picked, match: match, pickedFromSearch: false)
        let printing = item.version(for: match) ?? match.versions.first?.printing
        let key = printing.flatMap(variantKey)
        if let key, match.card.priceMap[key] != nil {
            session.beginAdd(match.card, variant: key)
        } else {
            session.beginAdd(match.card)
        }
    }

    private func variantKey(_ printing: String) -> String? {
        let words = printing.split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }
        let camel = first.prefix(1).lowercased() + first.dropFirst() + words.dropFirst().joined()
        let candidates = [camel, camel + "Normal", camel.replacingOccurrences(of: "Holofoil", with: "Holo")]
        return candidates.first { match.card.priceMap[$0] != nil } ?? camel
    }
}
