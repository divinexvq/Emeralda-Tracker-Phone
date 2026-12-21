import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Model

struct ScanPhoto: Identifiable {
    enum Status: Equatable {
        case queued
        case looking
        case reading
        case matching
        case done
        case failed(String)

        var label: String {
            switch self {
            case .queued: "Waiting"
            case .looking: "Recognising cards…"
            case .reading: "Claude is reading…"
            case .matching: "Finding on TCGplayer…"
            case .done: "Done"
            case .failed(let message): message
            }
        }

        var busy: Bool { self == .queued || self == .looking || self == .reading || self == .matching }
    }

    enum Method { case offline, claude }

    let id = UUID()
    var url: URL
    var name: String
    var preview: PlatformImage?
    var full: CGImage?
    var status: Status = .queued
    var cardIDs: [UUID] = []
    var notes: String?
    var tokens = 0
    var addedAt = Date()
    var method: Method?
}

struct ScanCard: Identifiable {
    let id = UUID()
    var photoID: UUID
    var read: CardRead
    var crop: PlatformImage?
    var candidates: [RemoteCard] = []
    var chosenID: String?
    var matching = true
    var actions: Set<String> = []
    var matches: [CardRecognizer.Match]?
    var corners: CardQuad?
    var photoPaths: [String] = []

    var chosen: RemoteCard? {
        guard let chosenID else { return nil }
        return candidates.first { $0.id == chosenID }
    }

    var price: Double? {
        guard let chosen else { return nil }
        let variant = read.variantKey.flatMap { chosen.priceMap[$0] != nil ? $0 : nil }
            ?? VariantName.preferred(in: chosen.priceMap, rarity: chosen.rarity)
        return variant.flatMap { chosen.priceMap[$0]?.best }
    }
}

enum ScanSelection: Hashable {
    case photo(UUID)
    case card(UUID)
}

@MainActor
@Observable
final class CardScanStore {
    static let shared = CardScanStore()

    var photos: [ScanPhoto] = []
    var cards: [UUID: ScanCard] = [:]
    var selection: ScanSelection?

    @ObservationIgnored private var running = 0
    @ObservationIgnored private let api = PokemonAPI()
    private let concurrency = 2

    private init() {}

    var allCards: [ScanCard] {
        photos.flatMap { photo in photo.cardIDs.compactMap { cards[$0] } }
    }

    var busy: Bool { photos.contains { $0.status.busy } }

    var selectedCard: ScanCard? {
        if case .card(let id) = selection { return cards[id] }
        return nil
    }

    var selectedPhoto: ScanPhoto? {
        switch selection {
        case .photo(let id): photos.first { $0.id == id }
        case .card(let id): cards[id].flatMap { card in photos.first { $0.id == card.photoID } }
        case nil: nil
        }
    }

    // MARK: Adding photos

    func add(_ urls: [URL]) {
        let images = urls.filter { url in
            let type = UTType(filenameExtension: url.pathExtension.lowercased())
            return type?.conforms(to: .image) ?? false
        }
        guard !images.isEmpty else { return }
        for url in images {
            var photo = ScanPhoto(url: url, name: url.deletingPathExtension().lastPathComponent)
            if let thumb = ClaudeCardID.loadImage(url, maxPixel: 240) {
                photo.preview = PlatformImage.from(thumb)
            }
            photos.insert(photo, at: 0)
            if selection == nil { selection = .photo(photo.id) }
        }
        SoundFX.shared.play(.whoosh)
        pump()
    }

    /// An image on the clipboard.
    func paste() {
        #if canImport(UIKit)
        guard let image = UIPasteboard.general.image, let data = image.jpegData(compressionQuality: 0.92) else { return }
        let url = Self.tempFolder.appendingPathComponent("Pasted \(UUID().uuidString.prefix(6)).jpg")
        if (try? data.write(to: url)) != nil { add([url]) }
        #endif
    }

    /// Writes picked photo data to a temporary file and identifies it.
    func add(data: Data, name: String) {
        let url = Self.tempFolder.appendingPathComponent("\(name) \(UUID().uuidString.prefix(6)).jpg")
        if (try? data.write(to: url)) != nil { add([url]) }
    }

    static let tempFolder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoID", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    func retry(_ photoID: UUID, method: ScanPhoto.Method? = nil) {
        guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
        for id in photos[index].cardIDs { cards[id] = nil }
        photos[index].cardIDs = []
        photos[index].notes = nil
        photos[index].method = method
        photos[index].status = .queued
        pump()
    }

    /// Sends one photo to Claude whatever the offline recognizer thought.
    func askClaude(_ photoID: UUID) { retry(photoID, method: .claude) }

    func remove(_ photoID: UUID) {
        guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
        for id in photos[index].cardIDs { cards[id] = nil }
        photos.remove(at: index)
        if selectedPhoto == nil {
            selection = photos.first.map { .photo($0.id) }
        }
    }

    func clear() {
        photos.removeAll { !$0.status.busy }
        let keep = Set(photos.flatMap(\.cardIDs))
        cards = cards.filter { keep.contains($0.key) }
        selection = photos.first.map { .photo($0.id) }
    }

    // MARK: Identify

    private func pump() {
        while running < concurrency, let index = photos.lastIndex(where: { $0.status == .queued }) {
            let id = photos[index].id
            photos[index].status = photos[index].method == .claude ? .reading : .looking
            running += 1
            Task {
                await identify(id)
                running -= 1
                pump()
            }
        }
    }

    private func identify(_ photoID: UUID) async {
        guard let photo = photos.first(where: { $0.id == photoID }) else { return }
        var offlineNote: String?
        if photo.method != .claude {
            if await identifyOffline(photoID) { return }
            offlineNote = CardIndexStore.shared.state == .failed ? "Offline recognizer: \(CardIndexStore.shared.message)" : "The offline recognizer wasn’t sure about this photo."
        }
        guard ClaudeCardID.shared.hasKey else {
            if let index = photos.firstIndex(where: { $0.id == photoID }), photos[index].cardIDs.isEmpty {
                photos[index].status = .failed("\(offlineNote ?? "No cards recognised.") Add a Claude API key in Settings to ask Claude about hard photos.")
                SoundFX.shared.play(.error)
            }
            return
        }
        if let index = photos.firstIndex(where: { $0.id == photoID }) {
            for id in photos[index].cardIDs { cards[id] = nil }
            photos[index].cardIDs = []
            photos[index].method = .claude
            photos[index].status = .reading
        }
        await identifyWithClaude(photoID)
    }

    /// The Card Identifier's way, on the phone: find each card, fingerprint it, check it against TCGplayer's pictures.
    /// Returns true when the results are worth keeping (at least one card it's reasonably sure of).
    private func identifyOffline(_ photoID: UUID) async -> Bool {
        guard let photo = photos.first(where: { $0.id == photoID }) else { return true }
        let store = CardIndexStore.shared
        await store.load()
        guard let data = store.data, let index = photos.firstIndex(where: { $0.id == photoID }) else { return false }
        photos[index].status = .looking
        photos[index].method = .offline
        let url = photo.url
        let result: (CGImage, [CardRecognizer.FoundCard])? = await Task.detached(priority: .userInitiated) {
            guard let image = ClaudeCardID.loadImage(url, maxPixel: 1800) else { return nil }
            return (image, await CardRecognizer.identify(photo: image, index: data))
        }.value
        guard let (image, found) = result, let i = photos.firstIndex(where: { $0.id == photoID }) else { return false }
        photos[i].full = image
        let fronts = found.filter { !$0.isBack && !$0.matches.isEmpty }
        let sure = fronts.filter { $0.matches[0].confidence == .high || $0.matches[0].confidence == .medium }
        if sure.isEmpty && (ClaudeCardID.shared.hasKey || fronts.isEmpty) { return false }
        var ids: [UUID] = []
        let w = Double(image.width), h = Double(image.height)
        for f in fronts {
            let m = f.matches[0]
            let box = f.corners.map { q -> CardRead.Box in
                let xs = q.map { Double($0.x) / w }, ys = q.map { Double($0.y) / h }
                return CardRead.Box(x: max(0, xs.min()!), y: max(0, ys.min()!), width: min(1, xs.max()!) - max(0, xs.min()!), height: min(1, ys.max()!) - max(0, ys.min()!))
            }
            let read = CardRead(name: m.card.name, language: m.card.japanese ? "Japanese" : "English", setName: m.card.set, number: m.card.number, rarity: m.card.rarity,
                                confidence: m.confidence == .alternative ? "low" : m.confidence.rawValue, box: box,
                                notes: "Recognised offline\(m.featureDistance.map { String(format: " (picture distance %.2f)", $0) } ?? "").")
            var card = ScanCard(photoID: photoID, read: read, crop: f.view.cgImage().map { PlatformImage.from($0) })
            card.matches = f.matches
            card.corners = f.corners
            cards[card.id] = card
            ids.append(card.id)
        }
        photos[i].cardIDs = ids
        photos[i].status = .matching
        let skipped = found.count - fronts.count
        if skipped > 0 { photos[i].notes = "\(skipped) card \(skipped == 1 ? "back" : "backs") skipped." }
        if ids.count == 1, selection == .photo(photoID) { selection = .card(ids[0]) }
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { @MainActor in await self.matchOffline(id) } }
        }
        if let i = photos.firstIndex(where: { $0.id == photoID }) { photos[i].status = .done }
        SoundFX.shared.play(.success)
        return true
    }

    /// TCGplayer details for the recognised card and its look-alikes (the index uses the same product IDs).
    private func matchOffline(_ cardID: UUID) async {
        guard let matches = cards[cardID]?.matches else { return }
        var found: [RemoteCard] = []
        await withTaskGroup(of: (Int, RemoteCard?).self) { group in
            for (i, m) in matches.prefix(6).enumerated() {
                group.addTask { (i, try? await PokemonAPI().card(id: m.card.id)) }
            }
            var got: [(Int, RemoteCard)] = []
            for await (i, card) in group { if let card { got.append((i, card)) } }
            found = got.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard cards[cardID] != nil else { return }
        if found.isEmpty { await match(cardID); return }
        cards[cardID]?.candidates = found
        cards[cardID]?.chosenID = found[0].id
        cards[cardID]?.matching = false
        ImageCache.shared.prefetch(found.prefix(4).compactMap { URL(string: $0.images?.large ?? "") })
    }

    private func identifyWithClaude(_ photoID: UUID) async {
        guard let photo = photos.first(where: { $0.id == photoID }) else { return }
        do {
            let url = photo.url
            let (result, image) = try await Task.detached(priority: .userInitiated) {
                try await ClaudeCardID.shared.identify(photo: url)
            }.value
            guard let index = photos.firstIndex(where: { $0.id == photoID }) else { return }
            photos[index].full = image
            photos[index].notes = result.photoNotes
            photos[index].tokens = result.inputTokens + result.outputTokens
            if result.cards.isEmpty {
                photos[index].status = .failed(result.photoNotes?.isEmpty == false ? "No cards found: \(result.photoNotes!)" : "No Pokémon cards found in this photo.")
                SoundFX.shared.play(.error)
                return
            }
            photos[index].status = .matching
            var ids: [UUID] = []
            for read in result.cards {
                let crop = ClaudeCardID.crop(image, box: read.box).map { PlatformImage.from($0) }
                let card = ScanCard(photoID: photoID, read: read, crop: crop)
                cards[card.id] = card
                ids.append(card.id)
            }
            photos[index].cardIDs = ids
            if ids.count == 1, selection == .photo(photoID) { selection = .card(ids[0]) }

            await withTaskGroup(of: Void.self) { group in
                for id in ids {
                    group.addTask { @MainActor in await self.match(id) }
                }
            }
            if let index = photos.firstIndex(where: { $0.id == photoID }) {
                photos[index].status = .done
            }
            SoundFX.shared.play(.success)
        } catch {
            if let index = photos.firstIndex(where: { $0.id == photoID }) {
                photos[index].status = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            SoundFX.shared.play(.error)
        }
    }

    // MARK: Matching

    func match(_ cardID: UUID, query override: String? = nil) async {
        guard let scan = cards[cardID] else { return }
        cards[cardID]?.matching = true
        let read = scan.read
        var options = SearchOptions.standard
        if read.isJapanese {
            options.language = .japanese
        } else if (read.language ?? "").localizedCaseInsensitiveContains("english") {
            options.language = .english
        }
        options.kind = read.isSealed == true ? .sealed : .cards

        var queries: [String] = []
        if let override, !override.trimmingCharacters(in: .whitespaces).isEmpty {
            queries = [override]
            options = SearchOptions.standard
        } else {
            let number = (read.number ?? "").trimmingCharacters(in: .whitespaces)
            queries = [read.searchQuery ?? "", number.isEmpty ? "" : "\(read.name) \(number)", read.name]
        }
        var seen = Set<String>()
        queries = queries.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }

        var pool: [RemoteCard] = []
        for query in queries {
            guard let (_, page) = try? await api.search(query: query, limit: 36, options: options) else { continue }
            for card in page.data where !pool.contains(where: { $0.id == card.id }) {
                pool.append(card)
            }
            if let best = pool.map({ Self.score($0, read: read) }).max(), best >= 18, override == nil { break }
        }
        let ranked = override == nil
            ? pool.enumerated()
                .sorted { Self.score($0.element, read: read) - Double($0.offset) * 0.01 > Self.score($1.element, read: read) - Double($1.offset) * 0.01 }
                .map(\.element)
            : pool
        guard cards[cardID] != nil else { return }
        cards[cardID]?.candidates = Array(ranked.prefix(18))
        cards[cardID]?.chosenID = ranked.first?.id
        cards[cardID]?.matching = false
        ImageCache.shared.prefetch(ranked.prefix(8).compactMap { URL(string: $0.images?.large ?? "") })
    }

    func choose(_ remote: RemoteCard, for cardID: UUID) {
        guard cards[cardID] != nil else { return }
        if !(cards[cardID]?.candidates.contains(where: { $0.id == remote.id }) ?? false) {
            cards[cardID]?.candidates.insert(remote, at: 0)
        }
        cards[cardID]?.chosenID = remote.id
        SoundFX.shared.play(.select)
    }

    func mark(_ cardID: UUID, _ action: String) {
        cards[cardID]?.actions.insert(action)
    }

    /// How well a TCGplayer product fits what Claude read.
    static func score(_ card: RemoteCard, read: CardRead) -> Double {
        var score = 0.0
        if let wanted = read.number, !wanted.isEmpty {
            let a = numberParts(wanted)
            let b = numberParts(card.number ?? "")
            if !a.head.isEmpty && a.head == b.head {
                score += 12
                if !a.total.isEmpty && a.total == b.total { score += 3 }
            } else if !a.head.isEmpty && !b.head.isEmpty {
                score -= 4
            }
        }
        if let code = read.setCode?.lowercased().filter({ $0.isLetter || $0.isNumber }), !code.isEmpty {
            let mine = (card.set.code ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
            let setName = card.set.name.lowercased().filter { $0.isLetter || $0.isNumber }
            if mine == code || setName.hasPrefix(code) { score += 8 }
        }
        if let setName = read.setName, !setName.isEmpty {
            let wanted = Set(SetIndex.tokens(SetIndex.coreName(setName))).subtracting(SetIndex.stopwords)
            let have = Set(SetIndex.tokens(card.set.name))
            if !wanted.isEmpty {
                score += 6 * Double(wanted.intersection(have).count) / Double(wanted.count)
            }
        }
        let nameTokens = SetIndex.tokens(read.name).filter { $0.count > 1 || $0 == "v" }
        if !nameTokens.isEmpty {
            let have = Set(SetIndex.tokens(card.name))
            let hit = nameTokens.filter { have.contains($0) }.count
            score += 6 * Double(hit) / Double(nameTokens.count)
        }
        if let rarity = read.rarity, !rarity.isEmpty, let mine = card.rarity,
           mine.localizedCaseInsensitiveContains(rarity) || rarity.localizedCaseInsensitiveContains(mine) {
            score += 2
        }
        if read.isJapanese == (card.set.series == "Japan") { score += 1.5 }
        return score
    }

    static func numberParts(_ text: String) -> (head: String, total: String) {
        let cleaned = text.lowercased().replacingOccurrences(of: " ", with: "")
        let pieces = cleaned.split(separator: "/", maxSplits: 1).map(String.init)
        func strip(_ part: String) -> String {
            var out = ""
            var digits = ""
            for character in part {
                if character.isNumber {
                    digits.append(character)
                } else {
                    if !digits.isEmpty { out += String(Int(digits) ?? 0); digits = "" }
                    if character.isLetter { out.append(character) }
                }
            }
            if !digits.isEmpty { out += String(Int(digits) ?? 0) }
            return out
        }
        return (strip(pieces.first ?? ""), pieces.count > 1 ? strip(pieces[1]) : "")
    }

    // MARK: Export

    func spreadsheet() -> String {
        func cell(_ text: String?) -> String {
            let value = text ?? ""
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var lines = ["Photo,Position,Name,Printed name,Language,Set,Set code,Number,Rarity,Finish,Condition,Graded,Confidence,TCGplayer product,TCGplayer name,Market USD,Link"]
        for photo in photos {
            for id in photo.cardIDs {
                guard let card = cards[id] else { continue }
                let read = card.read
                let graded = read.graded.map { [$0.company, $0.grade].compactMap { $0 }.joined(separator: " ") }
                lines.append([
                    cell(photo.name), cell(read.position), cell(read.name), cell(read.namePrinted), cell(read.language),
                    cell(read.setName), cell(read.setCode), cell(read.number), cell(read.rarity), cell(read.variant),
                    cell(read.condition?.grade), cell(graded), cell(read.confidence),
                    cell(card.chosen?.id), cell(card.chosen?.name), cell(card.price.map { String(format: "%.2f", $0) }),
                    cell(card.chosen?.tcgplayer?.url)
                ].joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n")
    }
}


// MARK: - Page

struct PhotoIDView: View {
    @Environment(Session.self) private var session
    @State private var store = CardScanStore.shared
    @State private var showingCamera = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var hasKey = ClaudeCardID.shared.hasKey
    @State private var keyDraft = ""
    @State private var index = CardIndexStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if index.state == .loading || index.state == .failed {
                    HStack(spacing: 8) {
                        if index.state == .loading { ProgressView() } else { Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.down) }
                        Text(index.state == .loading ? index.message : "The offline card index couldn’t load: \(index.message)")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        if index.state == .failed { Button("Retry") { Task { await index.load(force: true) } } }
                    }
                }
                if !hasKey && index.state == .failed { keyCard }
                if store.photos.isEmpty {
                    emptyState
                } else {
                    ForEach(store.photos) { photo in
                        PhotoCard(store: store, photo: photo)
                            .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .animation(Motion.smooth, value: store.photos.map(\.id))
        }
        .background(ScreenBackground())
        .navigationTitle("Scan")
        .navigationSubtitle(scanSubtitle)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .sheet(isPresented: $showingCamera) {
            CameraPicker { url in store.add([url]) }
                .ignoresSafeArea()
        }
        .sheet(item: Binding(
            get: { store.selection.map(PhotoSheet.init) },
            set: { if $0 == nil { store.selection = nil } }
        )) { sheet in
            NavigationStack {
                Group {
                    switch sheet.selection {
                    case .card(let id):
                        if let card = store.cards[id] {
                            ScanCardDetail(store: store, scan: card)
                        }
                    case .photo(let id):
                        if let photo = store.photos.first(where: { $0.id == id }) {
                            ScanPhotoDetail(store: store, photo: photo)
                        }
                    }
                }
                .background(ScreenBackground())
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { store.selection = nil }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            let batch = items
            picks = []
            Task {
                for item in batch {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        store.add(data: data, name: "Photo")
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .claudeKeyChanged)) { _ in
            hasKey = ClaudeCardID.shared.hasKey
        }
        .onAppear {
            hasKey = ClaudeCardID.shared.hasKey
            // Photo ID opens its sheets itself; don't reopen an old one.
            store.selection = nil
        }
        .task { await CardIndexStore.shared.load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                SoundFX.shared.play(.press)
                showingCamera = true
            } label: {
                Label("Camera", systemImage: "camera.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.gold)
            PhotosPicker(selection: $picks, maxSelectionCount: 20, matching: .images) {
                Label("Photos", systemImage: "photo.on.rectangle")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glass)
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Paste photo", systemImage: "doc.on.clipboard") { store.paste() }
            ShareLink(item: spreadsheetFile(), preview: SharePreview("Photo ID results.csv")) {
                Label("Share spreadsheet", systemImage: "tablecells")
            }
            .disabled(store.photos.isEmpty)
            Button("Clear finished photos", systemImage: "trash", role: .destructive) {
                withAnimation(Motion.smooth) { store.clear() }
            }
            .disabled(store.photos.isEmpty)
            Divider()
            Button("Label maker", systemImage: "tag") { LabelStore.shared.showDesigner = true }
            Button("eBay list (\(ListingStore.shared.drafts.count))", systemImage: "bag") { ListingStore.shared.showList = true }
            Divider()
            Button("Photo ID settings", systemImage: "gearshape") {
                session.settingsOpen = true
            }
        } label: {
            Image(systemName: "ellipsis")
        }
    }

    private var keyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Add a Claude API key (optional)", systemImage: "key.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.premium)
            Text("Cards are recognised on this iPhone first. With a key, Claude reads the ones it isn’t sure about. Get a key at console.anthropic.com; it’s billed by Anthropic and stored in this iPhone’s Keychain.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SecureField("sk-ant-…", text: $keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save") {
                    ClaudeCardID.shared.saveKey(keyDraft)
                    keyDraft = ""
                    hasKey = ClaudeCardID.shared.hasKey
                    NotificationCenter.default.post(name: .claudeKeyChanged, object: nil)
                    SoundFX.shared.play(.success)
                }
                .buttonStyle(GoldButtonStyle(enabled: !keyDraft.isEmpty))
                .disabled(keyDraft.isEmpty)
            }
        }
        .padding(12)
        .background(Theme.premium.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.premium.opacity(0.3), lineWidth: 1))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accentGradient)
                .symbolEffect(.pulse)
            Text("Snap a card, a binder page or a slab")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
            Text("Claude reads every card in the photo, then each one is matched to its TCGplayer listing and price. English and Japanese.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.lineStrong, style: StrokeStyle(lineWidth: 1.5, dash: [8, 7]))
        )
    }

    private var scanSubtitle: String {
        let busy = store.photos.filter { $0.status.busy }.count
        if busy > 0 { return "Identifying \(busy) \(busy == 1 ? "photo" : "photos")…" }
        let cards = store.allCards
        guard !cards.isEmpty else { return "Claude identifies every card" }
        return "\(cards.count) cards · \(Money.usd(cards.compactMap(\.price).reduce(0, +)))"
    }

    private func spreadsheetFile() -> URL {
        let url = CardScanStore.tempFolder.appendingPathComponent("Photo ID results.csv")
        try? store.spreadsheet().write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

private struct PhotoSheet: Identifiable {
    var selection: ScanSelection
    var id: ScanSelection { selection }
}

extension Notification.Name {
    static let claudeKeyChanged = Notification.Name("PokemonTracker.claudeKeyChanged")
}

/// One photo and the cards found in it.
private struct PhotoCard: View {
    var store: CardScanStore
    var photo: ScanPhoto

    var body: some View {
        let cards = photo.cardIDs.compactMap { store.cards[$0] }
        VStack(alignment: .leading, spacing: 10) {
            Button {
                SoundFX.shared.play(.select)
                store.selection = .photo(photo.id)
            } label: {
                HStack(spacing: 12) {
                    Group {
                        if let preview = photo.preview {
                            Image(platformImage: preview).resizable().scaledToFill()
                        } else {
                            Theme.surface2
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        if photo.status.busy {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.4))
                            ProgressView()
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(photo.status == .done ? "\(cards.count) \(cards.count == 1 ? "card" : "cards") · \(Money.usd(cards.compactMap(\.price).reduce(0, +)))" : photo.status.label)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(photo.status.busy ? Theme.gold : Theme.text)
                            .lineLimit(2)
                        Text(photo.addedAt.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if case .failed(let message) = photo.status {
                HStack {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.down)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Retry") { store.retry(photo.id) }
                        .buttonStyle(QuietButtonStyle())
                }
            }

            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                Button {
                    SoundFX.shared.play(.select)
                    store.selection = .card(card.id)
                } label: {
                    HStack(spacing: 10) {
                        CardThumb(urlString: card.chosen?.images?.small, width: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.chosen?.name ?? card.read.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text([card.read.number, card.chosen?.set.name ?? card.read.setName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.faint)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if card.matching {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(card.price.map(Money.usd) ?? "No match")
                                .figure(14, weight: .bold)
                                .foregroundStyle(card.price == nil ? Theme.down : Theme.text)
                        }
                        Circle().fill(confidenceColor(card.read.confidence)).frame(width: 7, height: 7)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .appear(index, step: 0.04)
            }
        }
        .cardSurface(padding: 12, radius: 18)
        .contextMenu {
            Button("Identify again", systemImage: "arrow.clockwise") { store.retry(photo.id) }
                .disabled(photo.status.busy)
            if photo.method == .offline, ClaudeCardID.shared.hasKey {
                Button("Ask Claude", systemImage: "sparkles") { store.askClaude(photo.id) }
                    .disabled(photo.status.busy)
            }
            Button("Remove photo", systemImage: "trash", role: .destructive) { store.remove(photo.id) }
        }
    }
}

// MARK: - Shared detail views

func confidenceColor(_ confidence: String?) -> Color {
    switch (confidence ?? "").lowercased() {
    case "high": Theme.up
    case "medium": Theme.premium
    default: Theme.down
    }
}

// MARK: - Photo detail

struct ScanPhotoDetail: View {
    var store: CardScanStore
    var photo: ScanPhoto
    @Environment(Session.self) private var session
    @State private var hoveredCard: UUID?

    var body: some View {
        let cards = photo.cardIDs.compactMap { store.cards[$0] }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(photo.name)
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.text)
                        Text(photo.status == .done ? "\(cards.count) \(cards.count == 1 ? "card" : "cards") found" : photo.status.label)
                            .font(.system(size: 12))
                            .foregroundStyle(photo.status.busy ? Theme.gold : Theme.muted)
                    }
                    Spacer()
                    if !photo.status.busy, photo.method == .offline, ClaudeCardID.shared.hasKey {
                        Button {
                            store.askClaude(photo.id)
                        } label: {
                            Label("Ask Claude", systemImage: "sparkles")
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                    if !photo.status.busy {
                        Button {
                            store.retry(photo.id)
                        } label: {
                            Label("Identify again", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                    if cards.count > 1 {
                        Button {
                            var added = 0
                            for card in cards {
                                if let chosen = card.chosen {
                                    session.addToBundle(chosen, variant: card.read.variantKey.flatMap { chosen.priceMap[$0] != nil ? $0 : nil })
                                    store.mark(card.id, "bundle")
                                    added += 1
                                }
                            }
                            session.showBanner("Added \(added) \(added == 1 ? "card" : "cards") to the bundle.", sound: .coin)
                        } label: {
                            Label("Add all to bundle", systemImage: "square.stack.3d.up")
                        }
                        .buttonStyle(GoldButtonStyle(enabled: cards.contains { $0.chosen != nil }))
                        .disabled(!cards.contains { $0.chosen != nil })
                    }
                }

                photoWithBoxes(cards)

                if let notes = photo.notes, !notes.isEmpty {
                    Label(notes, systemImage: "text.bubble")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }

                if !cards.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            Button {
                                SoundFX.shared.play(.select)
                                withAnimation(Motion.snappy) { store.selection = .card(card.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CardThumb(urlString: card.chosen?.images?.large ?? card.chosen?.images?.small, width: 134)
                                        .frame(maxWidth: .infinity)
                                    Text(card.chosen?.name ?? card.read.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    HStack {
                                        Text(card.price.map(Money.usd) ?? (card.matching ? "…" : "No match"))
                                            .figure(13, weight: .bold)
                                            .foregroundStyle(card.price == nil ? Theme.faint : Theme.text)
                                        Spacer()
                                        Circle().fill(confidenceColor(card.read.confidence)).frame(width: 6, height: 6)
                                    }
                                }
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(hoveredCard == card.id ? Theme.goldDim : Color.white.opacity(0.03))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hoveredCard = $0 ? card.id : (hoveredCard == card.id ? nil : hoveredCard) }
                            .appear(index, step: 0.03)
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    @ViewBuilder
    private func photoWithBoxes(_ cards: [ScanCard]) -> some View {
        if let full = photo.full {
            let aspect = CGFloat(full.width) / CGFloat(max(full.height, 1))
            Image(decorative: full, scale: 1)
                .resizable()
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxHeight: 420)
                .overlay {
                    GeometryReader { geometry in
                        ForEach(cards) { card in
                            if let box = card.read.box {
                                let highlighted = hoveredCard == card.id
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(highlighted ? Theme.gold : Theme.gold.opacity(0.55), lineWidth: highlighted ? 3 : 1.5)
                                    .background(highlighted ? Theme.gold.opacity(0.12) : Color.clear)
                                    .frame(width: box.width * geometry.size.width, height: box.height * geometry.size.height)
                                    .position(
                                        x: (box.x + box.width / 2) * geometry.size.width,
                                        y: (box.y + box.height / 2) * geometry.size.height
                                    )
                                    .onTapGesture {
                                        SoundFX.shared.play(.select)
                                        store.selection = .card(card.id)
                                    }
                                    .onHover { hoveredCard = $0 ? card.id : nil }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity)
                .animation(Motion.quick, value: hoveredCard)
        } else if let preview = photo.preview {
            Image(platformImage: preview)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    if photo.status.busy {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.4))
                            VStack(spacing: 10) {
                                ProgressView()
                                Text(photo.status.label)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Theme.text)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Card detail

struct ScanCardDetail: View {
    var store: CardScanStore
    var scan: ScanCard
    @Environment(Session.self) private var session
    @State private var variant: String?
    @State private var query = ""

    private var artWidth: CGFloat { Device.isPhone ? 128 : 150 }

    var body: some View {
        let chosen = scan.chosen
        let read = scan.read
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 18) {
                    VStack(spacing: 6) {
                        Group {
                            if let crop = scan.crop {
                                Image(platformImage: crop).resizable().scaledToFit()
                            } else if let photo = store.photos.first(where: { $0.id == scan.photoID })?.preview {
                                Image(platformImage: photo).resizable().scaledToFit()
                            } else {
                                Theme.surface2
                            }
                        }
                        .frame(width: artWidth, height: artWidth * 1.4)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Text("Your photo")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    Image(systemName: "arrow.right")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.faint)
                    VStack(spacing: 6) {
                        if let chosen {
                            HoloCard(maxTilt: 10) {
                                RemoteImage(url: URL(string: chosen.images?.large ?? chosen.images?.small ?? "")) {
                                    RoundedRectangle(cornerRadius: 10).fill(Theme.surface2).shimmer()
                                }
                            }
                            .frame(width: artWidth, height: artWidth * 1.4)
                        } else {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Theme.surface2)
                                .frame(width: artWidth, height: artWidth * 1.4)
                                .overlay {
                                    if scan.matching { ProgressView() } else {
                                        Text("No match").font(.system(size: 12)).foregroundStyle(Theme.faint)
                                    }
                                }
                        }
                        Text("TCGplayer")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(chosen?.name ?? read.name)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.text)
                        Tag(text: "\((read.confidence ?? "unknown").capitalized) confidence", color: confidenceColor(read.confidence))
                    }
                    if let chosen {
                        Text(chosen.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                    if read.needsReview {
                        Label("Claude wasn’t sure about this one. Check the match below.", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.premium)
                    }
                }

                if let chosen {
                    pricesAndActions(chosen, read: read)
                }

                readPanel(read)

                alternatives

                if let chosen, Int(chosen.id) != nil {
                    PriceHistoryPanel(
                        cardID: chosen.id,
                        variantKey: currentVariant(chosen, read: read),
                        condition: read.conditionEstimate,
                        japanese: chosen.set.series == "Japan",
                        currentPrice: currentVariant(chosen, read: read).flatMap { chosen.priceMap[$0]?.best }
                    )
                }
            }
            .padding(22)
        }
        .onAppear { query = read.searchQuery ?? read.name }
    }

    private func currentVariant(_ card: RemoteCard, read: CardRead) -> String? {
        if let variant, card.priceMap[variant] != nil { return variant }
        if let key = read.variantKey, card.priceMap[key] != nil { return key }
        return VariantName.preferred(in: card.priceMap, rarity: card.rarity) ?? VariantName.sorted(Array(card.priceMap.keys)).first
    }

    private func pricesAndActions(_ card: RemoteCard, read: CardRead) -> some View {
        let selected = currentVariant(card, read: read)
        return VStack(alignment: .leading, spacing: 12) {
            WrapLayout(spacing: 8) {
                ForEach(VariantName.sorted(Array(card.priceMap.keys)), id: \.self) { key in
                    let active = key == selected
                    Button {
                        SoundFX.shared.play(.select)
                        withAnimation(Motion.snappy) { variant = key }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(VariantName.display(key))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(active ? Theme.ink : Theme.muted)
                            Text(card.priceMap[key]?.best.map(Money.usd) ?? "—")
                                .figure(15, weight: .bold)
                                .foregroundStyle(active ? Theme.ink : Theme.text)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accentGradient)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface2)
                            }
                        }
                    }
                    .buttonStyle(TapButtonStyle(sound: nil))
                }
            }
            WrapLayout(spacing: 8) {
                Button {
                    var request = AddRequest(card: card, variant: selected ?? "normal")
                    request.condition = read.conditionEstimate
                    request.grade = read.slab
                    session.detailCache[card.id] = card
                    store.mark(scan.id, "collection")
                    handOff { session.addRequest = request }
                } label: {
                    Label("Add to collection…", systemImage: "plus")
                }
                .buttonStyle(GoldButtonStyle())
                Button {
                    session.addToBundle(card, variant: selected)
                    store.mark(scan.id, "bundle")
                    session.showBanner("Added \(card.name) to the bundle.", sound: .coin)
                } label: {
                    Label("Add to bundle", systemImage: "square.stack.3d.up")
                }
                .buttonStyle(QuietButtonStyle())
                Button {
                    store.mark(scan.id, "trade")
                    handOff { session.addToTrade(card) }
                } label: {
                    Label("Take in trade", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(QuietButtonStyle())
                Button {
                    let item = PriceLabelItem(title: "\(card.name) · \(card.set.name)", fields: LabelStore.fields(card: card, variant: selected))
                    handOff { LabelStore.shared.request = PriceLabelRequest(items: [item]) }
                } label: {
                    Label("Price label", systemImage: "printer")
                }
                .buttonStyle(QuietButtonStyle())
                Button {
                    ListingStore.shared.add(card: card, variant: selected, condition: read.slab == .raw ? read.conditionEstimate.rawValue : nil,
                                            photoPaths: scan.photoPaths.isEmpty ? ListingPhotos.save(scan.crop?.cg, name: card.name) : scan.photoPaths)
                    store.mark(scan.id, "ebay")
                    session.showBanner("Added \(card.name) to the eBay list.", sound: .coin)
                } label: {
                    Label(scan.actions.contains("ebay") ? "On eBay list" : "List on eBay", systemImage: "bag")
                }
                .buttonStyle(QuietButtonStyle())
                if let raw = card.tcgplayer?.url, let url = URL(string: raw) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.muted)
                    }
                    .help("Open on TCGplayer")
                }
            }
            if !scan.actions.isEmpty {
                Text("Already used: " + scan.actions.sorted().map { $0 == "collection" ? "added to collection" : ($0 == "bundle" ? "added to bundle" : "taken in trade") }.joined(separator: ", "))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
            }
        }
    }

    private func readPanel(_ read: CardRead) -> some View {
        let graded = read.graded.flatMap { grading -> String? in
            let text = [grading.company, grading.grade].compactMap { $0 }.joined(separator: " ")
            guard !text.isEmpty else { return nil }
            return grading.certNumber.map { "\(text) · cert \($0)" } ?? text
        }
        let rows: [(String, String?)] = [
            ("Name", read.name),
            ("Printed", read.namePrinted),
            ("Language", read.language),
            ("Set", read.setName),
            ("Set code", read.setCode),
            ("Number", read.number),
            ("Rarity", read.rarity),
            ("Finish", read.variant),
            ("Graded", graded),
            ("Position", read.position)
        ]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Eyebrow(text: "What Claude read")
                Spacer()
                Text(ClaudeCardID.shared.model.title.components(separatedBy: " — ").first ?? "")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.faint)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(rows.filter { !($0.1 ?? "").isEmpty }, id: \.0) { row in
                    GridRow {
                        Text(row.0)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                        Text(row.1 ?? "")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .textSelection(.enabled)
                    }
                }
            }
            if let condition = read.condition, read.graded == nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Tag(text: condition.grade ?? "NM", color: Theme.gold)
                    Text(condition.notes ?? "Condition estimate from the photo.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let notes = read.notes, !notes.isEmpty {
                Text(notes)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardSurface(padding: 14, radius: 16)
    }

    private var alternatives: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(text: "Not the right card?")
            HStack(spacing: 8) {
                TextField("Search TCGplayer", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(research)
                Button("Search", action: research)
                    .buttonStyle(QuietButtonStyle())
            }
            if scan.matching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Searching…").font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
            } else if scan.candidates.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(scan.candidates) { candidate in
                            let active = candidate.id == scan.chosenID
                            Button {
                                withAnimation(Motion.snappy) {
                                    store.choose(candidate, for: scan.id)
                                    variant = nil
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    CardThumb(urlString: candidate.images?.small, width: 76)
                                    Text(candidate.name)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Text("\(candidate.numberLabel) · \(candidate.set.code ?? "")")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(Theme.faint)
                                        .lineLimit(1)
                                }
                                .frame(width: 84)
                                .padding(6)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(active ? Theme.goldDim : Color.white.opacity(0.03))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(active ? Theme.gold.opacity(0.7) : Color.clear, lineWidth: 1.2)
                                )
                            }
                            .buttonStyle(.plain)
                            .hoverLift(scale: 1.04, lift: 2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if !scan.matching && scan.candidates.isEmpty {
                Text("Nothing on TCGplayer matched. Try searching with the name and number.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }
        }
        .cardSurface(padding: 14, radius: 16)
    }

    /// On iPhone the details are a sheet, so close it before another sheet opens.
    private func handOff(_ action: @escaping () -> Void) {
        #if os(iOS)
        store.selection = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { action() }
        #else
        action()
        #endif
    }

    private func research() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        SoundFX.shared.play(.press)
        Task { await store.match(scan.id, query: text) }
    }
}

