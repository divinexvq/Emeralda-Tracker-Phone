import Foundation
import ImageIO
import UniformTypeIdentifiers

// Photo ID asks the card identifier (a webhook) what the card is, then searches TCGPlayer.
// The webhook address and key live in iCloud Drive → PokemonTracker (card-webhook.json), same as the Mac copy.
// The photo is uploaded to imgdb.io when that host answers, otherwise it is sent as base64.
// The result is posted back to a short-lived public address this phone listens on.

final class CardIdentifier: @unchecked Sendable {
    static let shared = CardIdentifier()

    struct ParsedCard: Sendable {
        var imageIndex = 0
        var position = ""
        var name = ""
        var nameOriginal = ""
        var setName = ""
        var setCode = ""
        var number = ""
        var rarity = ""
        var language = ""
        var variant = ""
        var hp: Int?
        var confidence = ""
        var notes = ""

        var needsReview: Bool { confidence.caseInsensitiveCompare("low") == .orderedSame }

        func asReading() -> CardReading {
            var reading = CardReading()
            let english = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let original = nameOriginal.trimmingCharacters(in: .whitespacesAndNewlines)
            var spoken = language.trimmingCharacters(in: .whitespacesAndNewlines)
            if spoken.isEmpty, original.contains(where: { !$0.isASCII }) { spoken = "Japanese" }
            reading.language = spoken
            if spoken.isEmpty || spoken.caseInsensitiveCompare("English") == .orderedSame {
                reading.name = english.isEmpty ? original : english
                reading.englishName = reading.name
            } else {
                reading.englishName = english
                reading.name = original.isEmpty ? english : original
                reading.englishNameSource = "from the card identifier"
            }
            reading.number = number.trimmingCharacters(in: .whitespacesAndNewlines)
            reading.setCode = setCode.trimmingCharacters(in: .whitespacesAndNewlines)
            reading.setName = setName.trimmingCharacters(in: .whitespacesAndNewlines)
            reading.rarity = rarity.trimmingCharacters(in: .whitespacesAndNewlines)
            reading.hp = hp.map(String.init) ?? ""
            reading.finish = variant.trimmingCharacters(in: .whitespacesAndNewlines)
            if reading.finish.localizedCaseInsensitiveContains("1st") {
                reading.stamps = ["1st Edition"]
            }
            return reading
        }

        func reviewNote(partial: Bool) -> String? {
            var parts: [String] = []
            if partial { parts.append("Part of the photo could not be identified.") }
            if needsReview { parts.append("Needs a look. The identifier was not sure.") }
            if !position.isEmpty { parts.append(position) }
            if !variant.isEmpty { parts.append(variant) }
            if !notes.isEmpty { parts.append(notes) }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
    }

    struct ParsedResult: Sendable {
        var jobID = ""
        var status = ""
        var cards: [ParsedCard] = []
        var error = ""

        var primary: ParsedCard? {
            let mine = cards.filter { $0.imageIndex == 0 }
            let pool = mine.isEmpty ? cards : mine
            return pool.min { Self.rank($0.confidence) < Self.rank($1.confidence) }
        }

        var hasWork: Bool { !cards.isEmpty || status == "failed" || !jobID.isEmpty }

        private static func rank(_ confidence: String) -> Int {
            switch confidence.lowercased() {
            case "high": 0
            case "medium": 1
            case "low": 2
            default: 3
            }
        }
    }

    struct PacketPhoto: Sendable {
        var name = ""
        var data: Data?
        var url = ""
    }

    enum Decision {
        case unknown, reject, duplicate, accept
    }

    static func isConfigured() -> Bool { config() != nil }

    static func lastJobFile() -> URL {
        TrackerStore.dataDirectory().appendingPathComponent("card-last-job.json")
    }

    static func hasLastJob() -> Bool {
        FileManager.default.fileExists(atPath: lastJobFile().path)
    }

    static func loadLastJob() -> ParsedResult? {
        guard let data = try? Data(contentsOf: lastJobFile()) else { return nil }
        return parse(data)
    }

    static func saveLastJob(_ result: ParsedResult) {
        guard !result.cards.isEmpty else { return }
        let cards: [[String: Any]] = result.cards.map { card in
            var row: [String: Any] = [
                "image_index": card.imageIndex,
                "position": card.position,
                "name": card.name,
                "name_original": card.nameOriginal,
                "set": card.setName,
                "set_code": card.setCode,
                "number": card.number,
                "rarity": card.rarity,
                "language": card.language,
                "variant": card.variant,
                "confidence": card.confidence,
                "notes": card.notes
            ]
            if let hp = card.hp { row["hp"] = hp }
            return row
        }
        let payload: [String: Any] = [
            "job_id": result.jobID,
            "status": result.status.isEmpty ? "completed" : result.status,
            "error": result.error,
            "cards": cards,
            "saved_at": ISO8601DateFormatter().string(from: Date())
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: lastJobFile(), options: .atomic)
        Task { @MainActor in
            PhotoIDStore.shared.lastJobAvailable = true
        }
    }

    var failure: String { lastFailure }

    var callbackURL: String { readBase() ?? "" }

    func adoptCallback(_ raw: String) async -> Bool {
        let inbox = Self.callbackAddress(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard URL(string: inbox)?.host != nil else { return false }
        writeBase(inbox)
        Self.saveCallback(inbox)
        wantsInbox = true
        listenTask?.cancel()
        let opened = OpenWait()
        listenTask = Task { await self.listen(inbox, onOpen: { opened.succeed() }) }
        let ready = await opened.wait(seconds: 12)
        if ready {
            await MainActor.run {
                PhotoIDStore.shared.callbackURL = inbox
                PhotoIDStore.shared.listening = true
            }
            return true
        }
        lastFailure = "callback"
        return false
    }

    static func decide(storedToken: String?, providedToken: String?, pending: Bool) -> Decision {
        guard let storedToken else { return .unknown }
        guard let providedToken, !providedToken.isEmpty, providedToken == storedToken else { return .reject }
        return pending ? .accept : .duplicate
    }

    static func timedOut(since: Date, now: Date = .now) -> Bool {
        now.timeIntervalSince(since) >= 15 * 60
    }

    static func parse(_ data: Data) -> ParsedResult? {
        for json in objects(from: data) {
            if let parsed = parseObject(json), parsed.hasWork { return parsed }
        }
        return nil
    }

    static func token(in data: Data, header: String = "") -> String {
        if !header.isEmpty { return header }
        for json in objects(from: data) {
            let nested = (json["headers"] as? [String: Any]) ?? [:]
            let fromHeader = headerValue(nested, "x-card-callback-token")
            if !fromHeader.isEmpty { return fromHeader }
            let fromRoot = headerValue(json, "x-card-callback-token")
            if !fromRoot.isEmpty { return fromRoot }
            let fromBody = firstText(json, ["callback_token", "callbackToken"])
            if !fromBody.isEmpty { return fromBody }
        }
        return ""
    }

    private static func parseObject(_ json: [String: Any]) -> ParsedResult? {
        let root = unwrap(json)
        var result = ParsedResult()
        result.jobID = firstText(root, ["job_id", "jobId", "jobID"])
        if result.jobID.isEmpty {
            let id = text(root["id"])
            if UUID(uuidString: id) != nil { result.jobID = id.lowercased() }
        }
        result.status = text(root["status"])
        result.cards = cards(in: root)
        if result.cards.isEmpty {
            for nested in objects(in: json) {
                let found = cards(in: nested)
                if !found.isEmpty {
                    result.cards = found
                    if result.jobID.isEmpty { result.jobID = firstText(nested, ["job_id", "jobId", "jobID"]) }
                    if result.status.isEmpty { result.status = text(nested["status"]) }
                    break
                }
            }
        }
        if let errors = root["errors"] as? [Any] {
            result.error = errors.compactMap { item -> String? in
                guard let fields = item as? [String: Any] else { return nil }
                let message = text(fields["message"])
                return message.isEmpty ? nil : message
            }.first ?? ""
        }
        if result.error.isEmpty { result.error = text(root["error"]) }
        guard result.hasWork else { return nil }
        return result
    }

    private static func cards(in json: [String: Any]) -> [ParsedCard] {
        for key in ["cards", "identifications", "results", "matches", "items"] {
            if let raw = json[key] as? [Any] {
                let parsed = raw.compactMap(parseCard)
                if !parsed.isEmpty { return parsed }
            }
            if let nested = json[key] as? [String: Any] {
                if let raw = nested["cards"] as? [Any] {
                    let parsed = raw.compactMap(parseCard)
                    if !parsed.isEmpty { return parsed }
                }
                if let card = parseCard(nested) { return [card] }
            }
        }
        if let card = parseCard(json) { return [card] }
        return []
    }

    private static func parseCard(_ item: Any) -> ParsedCard? {
        let fields: [String: Any]
        if let nested = item as? [String: Any] {
            fields = (nested["card"] as? [String: Any]) ?? nested
        } else {
            return nil
        }
        var card = ParsedCard()
        card.imageIndex = int(fields["image_index"]) ?? int(fields["imageIndex"]) ?? int(fields["photo_index"]) ?? 0
        card.position = text(fields["position"])
        card.name = firstText(fields, ["name", "card_name", "cardName", "english_name"])
        card.nameOriginal = firstText(fields, ["name_original", "nameOriginal"])
        card.setName = firstText(fields, ["set", "set_name", "setName"])
        card.setCode = firstText(fields, ["set_code", "setCode"])
        card.number = firstText(fields, ["number", "collector_number", "card_number"])
        card.rarity = text(fields["rarity"])
        card.language = text(fields["language"])
        card.variant = firstText(fields, ["variant", "finish", "printing"])
        card.hp = int(fields["hp"])
        card.confidence = text(fields["confidence"])
        card.notes = text(fields["notes"])
        if card.name.isEmpty && card.nameOriginal.isEmpty && card.number.isEmpty { return nil }
        return card
    }

    static func photos(in data: Data) -> [PacketPhoto] {
        var found: [PacketPhoto] = []
        var seen = Set<String>()
        for json in objects(from: data) {
            for photo in photos(in: json) {
                let key = photo.url.isEmpty ? "data:\(photo.data?.count ?? 0):\(photo.name)" : photo.url
                if seen.insert(key).inserted { found.append(photo) }
            }
        }
        return found
    }

    private static func photos(in json: [String: Any]) -> [PacketPhoto] {
        var found: [PacketPhoto] = []
        for key in ["photos", "images", "files", "pictures", "packet"] {
            if let rows = json[key] as? [Any] {
                found.append(contentsOf: rows.compactMap(parsePhoto))
            }
        }
        if let photo = parsePhoto(json) { found.append(photo) }
        for key in ["image_url", "imageUrl", "url"] {
            let value = text(json[key])
            if looksLikeImageURL(value) {
                found.append(PacketPhoto(name: "", url: value))
            }
        }
        if let urls = json["image_urls"] as? [Any] ?? json["urls"] as? [Any] {
            for item in urls {
                let value = text(item)
                if looksLikeImageURL(value) {
                    found.append(PacketPhoto(name: "", url: value))
                }
            }
        }
        return found
    }

    private static func parsePhoto(_ item: Any) -> PacketPhoto? {
        if let text = item as? String {
            if looksLikeImageURL(text) { return PacketPhoto(url: text) }
            if let data = imageData(from: text) { return PacketPhoto(data: data) }
            return nil
        }
        guard let fields = item as? [String: Any] else { return nil }
        let name = firstText(fields, ["name", "filename", "file"])
        let url = firstText(fields, ["url", "image_url", "imageUrl", "href", "src"])
        let encoded = firstText(fields, ["base64", "data", "image_base64", "content"])
        if let data = imageData(from: encoded) {
            return PacketPhoto(name: name, data: data, url: url)
        }
        if looksLikeImageURL(url) {
            return PacketPhoto(name: name, url: url)
        }
        return nil
    }

    private static func imageData(from raw: String) -> Data? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("data:"), let comma = text.firstIndex(of: ",") {
            text = String(text[text.index(after: comma)])
        }
        guard text.count > 80 else { return nil }
        return Data(base64Encoded: text, options: [.ignoreUnknownCharacters])
    }

    private static func looksLikeImageURL(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let host = url.host, !host.isEmpty,
              text.hasPrefix("http://") || text.hasPrefix("https://") else { return false }
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp", "gif", "heic"].contains(ext) { return true }
        let hostName = host.lowercased()
        return hostName.contains("imgdb") || hostName.contains("imgur") || hostName.contains("cloudinary") || hostName.contains("i.ibb")
    }

    private static func object(from data: Data) -> [String: Any]? {
        objects(from: data).first
    }

    private static func objects(from data: Data) -> [[String: Any]] {
        if let json = try? JSONSerialization.jsonObject(with: data) {
            return objects(in: json)
        }
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        if let json = decodeJSON(text) {
            return objects(in: json)
        }
        return []
    }

    private static func objects(in value: Any) -> [[String: Any]] {
        var bag: [[String: Any]] = []
        collectJSON(value, into: &bag)
        return bag
    }

    private static func collectJSON(_ value: Any, into bag: inout [[String: Any]]) {
        if let object = value as? [String: Any] {
            bag.append(object)
            for nested in object.values { collectJSON(nested, into: &bag) }
        } else if let array = value as? [Any] {
            if array.contains(where: { ($0 as? [String: Any])?["name"] != nil || ($0 as? [String: Any])?["number"] != nil }) {
                bag.append(["cards": array])
            }
            if array.contains(where: { $0 is String || ($0 as? [String: Any])?["url"] != nil || ($0 as? [String: Any])?["base64"] != nil }) {
                bag.append(["photos": array])
            }
            for nested in array { collectJSON(nested, into: &bag) }
        } else if let text = value as? String, let json = decodeJSON(text) {
            collectJSON(json, into: &bag)
        }
    }

    private static func unwrap(_ json: [String: Any]) -> [String: Any] {
        for key in ["body", "data", "result", "output", "payload", "json", "message", "content", "text"] {
            if let nested = json[key] as? [String: Any] {
                let inner = unwrap(nested)
                if inner["cards"] != nil || inner["job_id"] != nil || inner["jobId"] != nil || inner["photos"] != nil || inner["images"] != nil {
                    return inner
                }
            }
            if let text = json[key] as? String, let inner = object(in: text) {
                if inner["cards"] != nil || inner["job_id"] != nil || inner["jobId"] != nil || inner["photos"] != nil || inner["images"] != nil {
                    return inner
                }
            }
        }
        return json
    }

    private static func object(in text: String) -> [String: Any]? {
        if let json = decodeJSON(text) as? [String: Any] { return unwrap(json) }
        if let json = decodeJSON(text) as? [Any] { return objects(in: json).first }
        return nil
    }

    private static func decodeJSON(_ raw: String) -> Any? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let unescaped = trimmed.removingPercentEncoding, unescaped != trimmed {
            trimmed = unescaped.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let fence = trimmed.range(of: "```json") {
            trimmed = String(trimmed[fence.upperBound...])
            if let end = trimmed.range(of: "```") {
                trimmed = String(trimmed[..<end.lowerBound])
            }
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            return json
        }
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            if let start = trimmed.firstIndex(of: "["), let end = trimmed.lastIndex(of: "]") {
                let slice = String(trimmed[start...end])
                if let data = slice.data(using: .utf8) {
                    return try? JSONSerialization.jsonObject(with: data)
                }
            }
            return nil
        }
        let slice = String(trimmed[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func firstText(_ json: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            let value = text(json[key])
            if !value.isEmpty { return value }
        }
        return ""
    }

    private static func headerValue(_ headers: [String: Any], _ name: String) -> String {
        let want = name.lowercased()
        for (key, value) in headers {
            if key.lowercased() == want {
                let text = text(value)
                if !text.isEmpty { return text }
            }
        }
        return ""
    }

    static func hostedURL(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let url = text(json["url"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.hasPrefix("https://"), URL(string: url) != nil else { return nil }
        return url
    }

    func submit(itemID: UUID, generation: Int, image: CGImage, language: String, expectsList: Bool = false) async -> Bool {
        guard let config = Self.config(), let jpeg = Self.jpeg(image) else {
            lastFailure = Self.config() == nil ? "webhook file" : "photo"
            return false
        }
        report(itemID, .sending)
        async let hosted = Self.upload(jpeg)
        async let ready = prepare()
        guard await ready, let base = publicBase else { return false }
        let imageURL = await hosted
        let jobID = UUID().uuidString.lowercased()
        let callbackToken = Self.makeToken()
        store(Job(id: jobID, token: callbackToken, itemID: itemID, generation: generation, created: Date(), phase: .pending, expectsList: expectsList))
        var hints: [String: String] = ["game": "Pokemon TCG"]
        let spoken = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if !spoken.isEmpty { hints["language"] = spoken }
        var payload: [String: Any] = [
            "job_id": jobID,
            "callback_url": Self.callbackAddress(base),
            "callback_token": callbackToken,
            "hints": hints
        ]
        if let imageURL {
            payload["image_url"] = imageURL
        } else {
            payload["image_base64"] = jpeg.base64EncodedString()
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            lastFailure = "payload"
            forget(jobID)
            return false
        }
        var request = URLRequest(url: config.url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.key)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        request.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                lastFailure = "webhook \((response as? HTTPURLResponse)?.statusCode ?? 0)"
                forget(jobID)
                return false
            }
            if let parsed = Self.parse(data), !parsed.cards.isEmpty || parsed.status == "failed" || parsed.jobID == jobID {
                let (status, work) = take(callbackToken, body: data)
                if status == 200, let work { finish(work) }
                else { report(itemID, .waiting) }
            } else {
                report(itemID, .waiting)
            }
        } catch {
            lastFailure = "webhook unreachable"
            forget(jobID)
            return false
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
            self?.expire(jobID)
        }
        return true
    }

    func maintain() async {
        if maintaining { return }
        maintaining = true
        wantsInbox = true
        while wantsInbox {
            if publicBase == nil {
                _ = await prepare()
            }
            try? await Task.sleep(nanoseconds: 20_000_000_000)
        }
    }

    private struct Job {
        var id: String
        var token: String
        var itemID: UUID
        var generation: Int
        var created: Date
        var phase: Phase
        var expectsList = false
    }

    private enum Phase { case pending, running, done }

    private struct Config {
        var url: URL
        var key: String
    }

    private struct Work {
        var itemID: UUID
        var generation: Int
        var result: ParsedResult
        var jobID: String
        var expectsList: Bool
        var unmatched = false
    }

    private let lock = NSLock()
    private var jobs: [String: Job] = [:]
    private var publicBase: String?
    private var prepareTask: Task<Bool, Never>?

    private func readBase() -> String? {
        lock.lock()
        let value = publicBase
        lock.unlock()
        return value
    }

    private func writeBase(_ value: String?) {
        lock.lock()
        publicBase = value
        if value != nil { prepareTask = nil }
        lock.unlock()
    }
    private var lastFailure = ""
    private var wantsInbox = false
    private var maintaining = false
    private var listenTask: Task<Void, Never>?

    private init() {}

    private func prepare() async -> Bool {
        let task: Task<Bool, Never>? = {
            lock.lock()
            defer { lock.unlock() }
            if publicBase != nil { return nil }
            if let prepareTask { return prepareTask }
            let task = Task { await self.boot() }
            prepareTask = task
            return task
        }()
        if let task { return await task.value }
        return publicBase != nil
    }

    private func boot() async -> Bool {
        let saved = Self.loadCallback()
        let channel: String?
        if let saved {
            channel = saved
        } else {
            channel = await Self.openInbox()
        }
        guard let channel else {
            lastFailure = lastFailure.isEmpty ? "callback" : lastFailure
            failPrepare()
            return false
        }
        let inbox = Self.callbackAddress(channel)
        publicBase = inbox
        Self.saveCallback(inbox)
        await MainActor.run {
            PhotoIDStore.shared.callbackURL = inbox
            PhotoIDStore.shared.listening = false
        }
        listenTask?.cancel()
        let opened = OpenWait()
        listenTask = Task { await self.listen(inbox, onOpen: { opened.succeed() }) }
        let ready = await opened.wait(seconds: 12)
        if !ready {
            await MainActor.run { PhotoIDStore.shared.listening = false }
            if saved != nil {
                Self.saveCallback("")
                publicBase = nil
                failPrepare()
                return await bootFresh()
            }
            lastFailure = "callback"
            listenTask?.cancel()
            publicBase = nil
            failPrepare()
            return false
        }
        await MainActor.run {
            PhotoIDStore.shared.callbackURL = inbox
            PhotoIDStore.shared.listening = true
        }
        return true
    }

    private func bootFresh() async -> Bool {
        guard let channel = await Self.openInbox() else {
            lastFailure = lastFailure.isEmpty ? "callback" : lastFailure
            failPrepare()
            return false
        }
        let inbox = Self.callbackAddress(channel)
        publicBase = inbox
        Self.saveCallback(inbox)
        await MainActor.run {
            PhotoIDStore.shared.callbackURL = inbox
            PhotoIDStore.shared.listening = false
        }
        listenTask?.cancel()
        let opened = OpenWait()
        listenTask = Task { await self.listen(inbox, onOpen: { opened.succeed() }) }
        let ready = await opened.wait(seconds: 12)
        if !ready {
            lastFailure = "callback"
            listenTask?.cancel()
            publicBase = nil
            failPrepare()
            await MainActor.run { PhotoIDStore.shared.listening = false }
            return false
        }
        await MainActor.run {
            PhotoIDStore.shared.callbackURL = inbox
            PhotoIDStore.shared.listening = true
        }
        return true
    }

    private func failPrepare() {
        lock.lock()
        prepareTask = nil
        lock.unlock()
    }

    private func store(_ job: Job) {
        lock.lock()
        jobs[job.id] = job
        lock.unlock()
    }

    private func forget(_ id: String) {
        lock.lock()
        jobs[id] = nil
        lock.unlock()
    }

    private func expire(_ id: String) {
        lock.lock()
        guard var job = jobs[id], job.phase == .pending else { lock.unlock(); return }
        job.phase = .done
        jobs[id] = job
        let itemID = job.itemID
        let generation = job.generation
        let expectsList = job.expectsList
        lock.unlock()
        Task { @MainActor in
            await PhotoIDStore.shared.identifierMissed(itemID, generation: generation, reason: "Identification timed out.", scanLocally: !expectsList)
        }
    }

    private func take(_ header: String, body: Data) -> (Int, Work?) {
        guard var result = Self.parse(body) else { return (400, nil) }
        let token = Self.token(in: body, header: header)
        lock.lock()
        let pending = jobs.values.filter { $0.phase == .pending }
        var job = jobs[result.jobID]
        if job == nil, !token.isEmpty {
            job = pending.first { $0.token == token }
        }
        if job == nil, pending.count == 1 {
            job = pending.first
        }
        guard var job else {
            lock.unlock()
            let work = Work(itemID: UUID(), generation: 0, result: result, jobID: result.jobID, expectsList: true, unmatched: true)
            return (200, work)
        }
        if result.jobID.isEmpty { result.jobID = job.id }
        let pendingJob = job.phase == .pending
        let decision: Decision
        if token.isEmpty, pendingJob, !result.cards.isEmpty || result.status == "failed" {
            decision = .accept
        } else {
            decision = Self.decide(storedToken: job.token, providedToken: token.isEmpty ? nil : token, pending: pendingJob)
        }
        switch decision {
        case .unknown:
            lock.unlock()
            if !result.cards.isEmpty {
                return (200, Work(itemID: UUID(), generation: 0, result: result, jobID: result.jobID, expectsList: true, unmatched: true))
            }
            return (404, nil)
        case .reject:
            lock.unlock()
            let work = Work(itemID: UUID(), generation: 0, result: result, jobID: result.jobID, expectsList: true, unmatched: true)
            return (200, work)
        case .duplicate:
            lock.unlock()
            return (200, nil)
        case .accept:
            job.phase = .running
            jobs[job.id] = job
            let work = Work(itemID: job.itemID, generation: job.generation, result: result, jobID: job.id, expectsList: job.expectsList, unmatched: false)
            lock.unlock()
            return (200, work)
        }
    }

    private func finish(_ work: Work) {
        lock.lock()
        if var job = jobs[work.jobID] {
            job.phase = .done
            jobs[work.jobID] = job
        }
        lock.unlock()
        let result = work.result
        let itemID = work.itemID
        let generation = work.generation
        Task { @MainActor in
            if !work.unmatched {
                PhotoIDStore.shared.setIdentifyStage(itemID, .received)
            }
            if work.unmatched {
                await PhotoIDStore.shared.finishUnmatched(cards: result.cards, partial: result.status == "partial", error: result.error)
            } else if work.expectsList {
                if result.cards.isEmpty {
                    let reason = result.error.isEmpty ? "The identifier could not read this photo." : result.error
                    await PhotoIDStore.shared.identifierMissed(itemID, generation: generation, reason: reason, scanLocally: false)
                } else {
                    await PhotoIDStore.shared.finishIdentifierList(itemID, generation: generation, cards: result.cards, partial: result.status == "partial", error: result.error)
                }
            } else if result.status == "failed" || result.primary == nil {
                let reason = result.error.isEmpty ? "The identifier could not read this photo." : result.error
                await PhotoIDStore.shared.identifierMissed(itemID, generation: generation, reason: reason)
            } else if let card = result.primary {
                await PhotoIDStore.shared.finishIdentifier(itemID, generation: generation, card: card, partial: result.status == "partial")
            }
        }
    }

    private func listen(_ channel: String, onOpen: (@Sendable () -> Void)? = nil) async {
        guard let url = URL(string: channel) else { return }
        var announced = false
        while !Task.isCancelled {
            if let current = readBase(), current != channel { return }
            let stream = SSEClient()
            do {
                for try await event in stream.connect(url) {
                    if Task.isCancelled { return }
                    if event.opened {
                        if !announced {
                            announced = true
                            onOpen?()
                        }
                        await MainActor.run { PhotoIDStore.shared.listening = true }
                        continue
                    }
                    await ingestCallback(event.data)
                }
            } catch {
                if Task.isCancelled { return }
            }
            await MainActor.run { PhotoIDStore.shared.listening = false }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func ingestCallback(_ data: String) async {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}", trimmed != "[]" else { return }
        guard let raw = trimmed.data(using: .utf8) else { return }
        Self.saveLastSmee(raw)
        let photos = Self.photos(in: raw)
        let parsed = Self.parse(raw)
        if let parsed { Self.saveLastJob(parsed) }
        if !photos.isEmpty {
            let files = await Self.writePhotos(photos)
            await MainActor.run {
                PhotoIDStore.shared.packetNote = files.isEmpty ? "Got a smee packet, but the photos in it could not be opened." : "Got a packet from smee."
            }
            if !files.isEmpty {
                await PhotoIDStore.shared.ingestBotPacket(files: files, cards: parsed?.cards ?? [], partial: parsed?.status == "partial", error: parsed?.error ?? "")
                return
            }
        }
        if let parsed {
            let token = Self.token(in: raw)
            let (_, work) = take(token, body: raw)
            if let work {
                await MainActor.run { PhotoIDStore.shared.packetNote = "Got a card result from smee." }
                finish(work)
                return
            }
        }
        await MainActor.run {
            PhotoIDStore.shared.packetNote = "smee got a post, but it wasn’t cards or photos the app could use."
        }
    }

    private static func writePhotos(_ photos: [PacketPhoto]) async -> [URL] {
        var urls: [URL] = []
        for (index, photo) in photos.enumerated() {
            if let url = await writePhoto(photo, index: index) {
                urls.append(url)
            }
        }
        return urls
    }

    private static func writePhoto(_ photo: PacketPhoto, index: Int) async -> URL? {
        let name = photo.name.isEmpty ? "BOT SENT \(index + 1).jpg" : photo.name
        if let data = photo.data, data.count > 20 {
            return writeTemp(data, name: name)
        }
        let link = photo.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let remote = URL(string: link) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: remote)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code), data.count > 20 else { return nil }
            return writeTemp(data, name: name)
        } catch {
            return nil
        }
    }

    private static func writeTemp(_ data: Data, name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("bot-sent-\(UUID().uuidString)-\(safe)")
        try? data.write(to: dest)
        return dest
    }

    private static func saveLastSmee(_ data: Data) {
        let file = TrackerStore.localDirectory().appendingPathComponent("card-last-smee.json")
        try? data.write(to: file, options: .atomic)
    }

    private static func openInbox() async -> String? {
        guard let url = URL(string: "https://smee.io/new") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 20
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let final = response.url, let inbox = smeeChannel(final) {
                return inbox
            }
        } catch {}
        request.httpMethod = "GET"
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let final = response.url, let inbox = smeeChannel(final) {
                return inbox
            }
        } catch {
            return nil
        }
        return nil
    }

    /// smee.io only accepts posts at the channel itself, not /api/card-result.
    private static func callbackAddress(_ base: String) -> String {
        smeeChannel(URL(string: base)) ?? base.replacingOccurrences(of: "/api/card-result", with: "")
    }

    private static func smeeChannel(_ url: URL?) -> String? {
        guard let url, url.host == "smee.io" else { return nil }
        let channel = url.pathComponents.first { $0 != "/" && $0 != "api" && $0 != "card-result" } ?? ""
        guard !channel.isEmpty else { return nil }
        return "https://smee.io/\(channel)"
    }

    private static func config() -> Config? {
        for file in webhookFiles() {
            if let config = readConfig(file) { return config }
        }
        return nil
    }

    private static func callbackFile() -> URL {
        TrackerStore.localDirectory().appendingPathComponent("card-callback-phone.txt")
    }

    private static func loadCallback() -> String? {
        guard let text = try? String(contentsOf: callbackFile(), encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("https://") else { return nil }
        return callbackAddress(trimmed)
    }

    private static func saveCallback(_ url: String) {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            try? FileManager.default.removeItem(at: callbackFile())
            return
        }
        try? text.write(to: callbackFile(), atomically: true, encoding: .utf8)
        let shared = TrackerStore.dataDirectory().appendingPathComponent("card-callback-phone.txt")
        if shared != callbackFile() {
            try? text.write(to: shared, atomically: true, encoding: .utf8)
        }
    }

    private static func webhookFiles() -> [URL] {
        [
            TrackerStore.dataDirectory().appendingPathComponent("card-webhook.json"),
            TrackerStore.localDirectory().appendingPathComponent("card-webhook.json")
        ]
    }

    private static func readConfig(_ file: URL) -> Config? {
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let urlText = json["url"], let url = URL(string: urlText),
              let key = json["key"], !key.isEmpty else { return nil }
        return Config(url: url, key: key)
    }

    private static func upload(_ jpeg: Data) async -> String? {
        guard let endpoint = URL(string: "https://imgdb.io/api/v1/upload?ttl=7200") else { return nil }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.httpBody = jpeg
        request.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let url = hostedURL(from: data), let listed = URL(string: url) else { return nil }
            var fetch = URLRequest(url: listed)
            fetch.timeoutInterval = 20
            let (body, seen) = try await URLSession.shared.data(for: fetch)
            guard let fetched = seen as? HTTPURLResponse, fetched.statusCode == 200, body.count > 20 else { return nil }
            return url
        } catch {
            return nil
        }
    }

    private func report(_ itemID: UUID, _ stage: IdentifyStage) {
        Task { @MainActor in
            PhotoIDStore.shared.setIdentifyStage(itemID, stage)
        }
    }

    private static func makeToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    private static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private static func int(_ value: Any?) -> Int? {
        if value is NSNull || value == nil { return nil }
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.filter(\.isNumber)) }
        return nil
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let limit = 400_000
        var current = image
        var quality: CGFloat = 0.72
        for _ in 0..<6 {
            if let data = encode(current, quality: quality), data.count <= limit { return data }
            if quality > 0.45 {
                quality = 0.45
                continue
            }
            let longest = max(current.width, current.height)
            let next = longest > 1400 ? 1400 : max(800, longest * 3 / 4)
            guard next < longest, let smaller = scale(current, longest: next) else { break }
            current = smaller
            quality = 0.6
        }
        return encode(current, quality: 0.4)
    }

    private static func encode(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func scale(_ image: CGImage, longest: Int) -> CGImage? {
        let width = image.width
        let height = image.height
        let longestNow = max(width, height)
        guard longestNow > longest, longest > 0 else { return image }
        let ratio = Double(longest) / Double(longestNow)
        let w = max(1, Int((Double(width) * ratio).rounded()))
        let h = max(1, Int((Double(height) * ratio).rounded()))
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}

private struct SSEMessage {
    var opened = false
    var data = ""
}

private final class OpenWait: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var done = false

    func succeed() {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        continuation?.resume(returning: true)
        continuation = nil
    }

    func wait(seconds: TimeInterval) async -> Bool {
        await withCheckedContinuation { cont in
            lock.lock()
            if done {
                lock.unlock()
                cont.resume(returning: true)
                return
            }
            continuation = cont
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard let waiting = self.continuation else { self.lock.unlock(); return }
                self.continuation = nil
                self.done = true
                self.lock.unlock()
                waiting.resume(returning: false)
            }
        }
    }
}

private final class SSEClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var buffer = Data()
    private var eventName = ""
    private var dataLines: [String] = []
    private var continuation: AsyncThrowingStream<SSEMessage, Error>.Continuation?
    private var session: URLSession?
    private var opened = false

    func connect(_ url: URL) -> AsyncThrowingStream<SSEMessage, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = TimeInterval(60 * 60 * 24)
            config.timeoutIntervalForResource = TimeInterval(60 * 60 * 24)
            config.waitsForConnectivity = true
            // smee.io only opens the live stream when Accept is exactly this value.
            config.httpAdditionalHeaders = [
                "Accept": "text/event-stream",
                "Cache-Control": "no-cache",
                "Accept-Encoding": "identity"
            ]
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = session
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.timeoutInterval = TimeInterval(60 * 60 * 24)
            let task = session.dataTask(with: request)
            continuation.onTermination = { _ in
                task.cancel()
                session.invalidateAndCancel()
            }
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let type = (http?.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType ?? "").lowercased()
        let code = http?.statusCode ?? 0
        if (200...299).contains(code), type.contains("event-stream") || type.contains("octet-stream") || type.contains("text/plain") || type.isEmpty {
            if !opened {
                opened = true
                continuation?.yield(SSEMessage(opened: true, data: ""))
            }
            completionHandler(.allow)
            return
        }
        completionHandler(.cancel)
        continuation?.finish(throwing: URLError(.cannotParseResponse))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        let newline = Data("\n".utf8)
        while let range = buffer.range(of: newline) {
            var lineData = buffer.subdata(in: 0..<range.lowerBound)
            buffer.removeSubrange(0..<range.upperBound)
            if lineData.last == 13 { lineData.removeLast() }
            handleLine(String(data: lineData, encoding: .utf8) ?? "")
        }
        tryYieldJSON()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        flush()
        if let error, (error as NSError).code != NSURLErrorCancelled {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        continuation = nil
    }

    private func handleLine(_ line: String) {
        if line.isEmpty {
            flush()
            return
        }
        if line.hasPrefix(":") { return }
        if line.hasPrefix("event:") {
            eventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            return
        }
        if line.hasPrefix("data:") {
            dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            tryYieldJSON()
            return
        }
    }

    private func tryYieldJSON() {
        let joined = dataLines.joined(separator: "\n")
        guard joined.contains("{") || joined.contains("[") else { return }
        guard let raw = joined.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: raw)) != nil else { return }
        yieldData(joined)
    }

    private func flush() {
        let joined = dataLines.joined(separator: "\n")
        eventName = ""
        dataLines = []
        if !joined.isEmpty { yieldData(joined) }
    }

    private func yieldData(_ text: String) {
        dataLines = []
        eventName = ""
        continuation?.yield(SSEMessage(opened: false, data: text))
    }
}
