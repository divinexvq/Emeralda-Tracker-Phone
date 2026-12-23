import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

// eBay File Exchange CSV for eBay AU Trading Card Singles, ported from the Card Identifier's ebay.py
// (same as the Windows app): the same 4 header lines and 81 columns, so Seller Hub accepts it as-is.

enum EbayCSV {
    static let headerLines = [
        "#INFO,Created={created},,,,, Indicates missing required fields,,,,, Indicates missing field that will be required soon," + String(repeating: ",", count: 68),
        "#INFO,Version=1.0,,Template=fx_category_template_EBAY_AU,,, Indicates missing recommended field,,,,, Indicates field does not apply to this item/category" + String(repeating: ",", count: 69),
        "#INFO" + String(repeating: ",", count: 80)
    ]

    static let columns = [
        "*Action(SiteID=Australia|Country=AU|Currency=AUD|Version=1193)", "Custom label (SKU)", "Category ID", "Category name",
        "Title", "Relationship", "Relationship details", "Schedule Time", "P:UPC", "P:EPID", "Start price", "Quantity",
        "Item photo URL", "VideoID", "Condition ID", "CD:Professional Grader - (ID: 27501)", "CD:Grade - (ID: 27502)",
        "CDA:Certification Number - (ID: 27503)", "CD:Card Condition - (ID: 40001)", "Description", "Format", "Duration",
        "Buy It Now price", "Best Offer Enabled", "Best Offer Auto Accept Price", "Minimum Best Offer Price",
        "Immediate pay required", "Location", "Shipping service 1 option", "Shipping service 1 cost",
        "Shipping service 1 priority", "Shipping service 2 option", "Shipping service 2 cost", "Shipping service 2 priority",
        "Max dispatch time", "Returns accepted option", "Returns within option", "Refund option",
        "Return shipping cost paid by", "Shipping profile name", "Return profile name", "Payment profile name",
        "C:Franchise", "C:Set", "C:Manufacturer", "C:Autographed", "C:Autograph Authentication", "C:Year Manufactured",
        "C:Character", "C:Features", "C:Parallel/Variety", "C:Featured Person/Artist", "C:Type", "C:Card Number",
        "C:Card Name", "Product Safety Pictograms", "Product Safety Statements", "Product Safety Component",
        "Regulatory Document Ids", "Manufacturer Name", "Manufacturer AddressLine1", "Manufacturer AddressLine2",
        "Manufacturer City", "Manufacturer Country", "Manufacturer PostalCode", "Manufacturer StateOrProvince",
        "Manufacturer Phone", "Manufacturer Email", "Manufacturer ContactURL", "Responsible Person 1",
        "Responsible Person 1 Type", "Responsible Person 1 AddressLine1", "Responsible Person 1 AddressLine2",
        "Responsible Person 1 City", "Responsible Person 1 Country", "Responsible Person 1 PostalCode",
        "Responsible Person 1 StateOrProvince", "Responsible Person 1 Phone", "Responsible Person 1 Email",
        "Responsible Person 1 ContactURL", "StoreCategory"
    ]

    static let conditions: [(name: String, ebay: String)] = [
        ("Near Mint", "Near mint or better - (ID: 400010)"),
        ("Lightly Played", "Excellent - (ID: 400011)"),
        ("Moderately Played", "Very good - (ID: 400012)"),
        ("Heavily Played", "Poor - (ID: 400013)"),
        ("Damaged", "Poor - (ID: 400013)")
    ]

    private static let rarityText: [String: String] = [
        "Rare Holo": "Holo Rare", "Rare Ultra": "Ultra Rare Full Art", "Rare Secret": "Secret Rare",
        "Rare Rainbow": "Rainbow Rare", "Rare Holo GX": "Ultra Rare", "Rare Holo V": "Ultra Rare",
        "Rare Holo VMAX": "Ultra Rare", "Rare Holo VSTAR": "Ultra Rare", "Holo Rare V": "Ultra Rare",
        "Holo Rare VMAX": "Ultra Rare", "Holo Rare VSTAR": "Ultra Rare", "Rare Holo ex": "Rare Holo EX",
        "Rare Shiny": "Shiny Rare", "Rare Shiny GX": "Shiny Ultra Rare", "Rare Prism Star": "Prism Star Rare",
        "Rare Holo Star": "Gold Star", "Rare Prime": "Prime Rare", "Rare Shining": "Shining Rare",
        "Rare ACE": "ACE SPEC Rare", "MEGA_ATTACK_RARE": "Mega Attack Rare", "LEGEND": "Legend Rare"
    ]
    private static let promoPrefix = ["SM": "Sun & Moon", "SWSH": "Sword & Shield", "DP": "Diamond & Pearl", "BW": "Black & White", "HGSS": "HeartGold SoulSilver", "Wizards": "Wizards", "Nintendo": "Nintendo", "XY": "XY"]

    struct Item {
        var name: String
        var set: String
        var number: String
        var rarity: String
        var year: String
        var japanese: Bool
        var variant: String?
        var price: Double
        var quantity: Int
        var condition: String?
        var photos: [String]
    }

    static func ascii(_ text: String) -> String {
        let s = text.replacingOccurrences(of: "◇", with: " Prism Star").replacingOccurrences(of: "δ", with: " Delta")
            .replacingOccurrences(of: "★", with: " Star").replacingOccurrences(of: "’", with: "'")
        let folded = s.decomposedStringWithCompatibilityMapping.unicodeScalars.filter(\.isASCII).map(String.init).joined()
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func regexReplace(_ text: String, _ pattern: String, _ template: String) -> String {
        text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }

    static func cardName(_ name: String) -> String { ascii(regexReplace(name, #"-(GX|EX|V|VMAX|VSTAR|ex)\b"#, " $1")) }

    private static func character(_ item: Item) -> String {
        if item.name.hasSuffix("Energy") { return "Energy" }
        var n = cardName(item.name)
        n = regexReplace(n, #"^(M|Mega)\s+"#, "")
        n = regexReplace(n, #"\s+(GX|EX|ex|V|VMAX|VSTAR|BREAK|LV\.X|Prime|Prism Star|Star|Delta|LEGEND)$"#, "")
        return regexReplace(n, #"\s+(GX|EX|ex|V|VMAX|VSTAR)$"#, "")
    }

    static func setName(_ set: String) -> String {
        if set == "Base" { return "Base Set" }
        if let r = set.range(of: #"^(\S+) Black Star Promos$"#, options: .regularExpression) {
            let prefix = String(set[r].split(separator: " ")[0])
            return "\(promoPrefix[prefix] ?? prefix) Black Star Promo"
        }
        return ascii(regexReplace(regexReplace(set, #"^(?i)(SV|SWSH|SM|XY|BW|DP|ME)\d+[a-z]?:\s*"#, ""), #"^SV:\s*"#, ""))
    }

    private static func isAltArt(_ item: Item) -> Bool { item.number.range(of: #"\d[a-zA-Z]$"#, options: .regularExpression) != nil }

    private static func parallel(_ item: Item) -> String {
        var v = item.variant ?? ""
        var out: [String] = []
        if v.contains("|") { let parts = v.split(separator: "|", maxSplits: 1); out.append(String(parts[0])); v = String(parts[1]) }
        let wotc = item.set.range(of: #"^(Base$|Base Set|Base Set 2|Jungle|Fossil|Team Rocket|Gym Heroes|Gym Challenge|Neo |Legendary Collection|Expedition|Aquapolis|Skyridge|Southern Islands)"#, options: .regularExpression) != nil
        if v.hasPrefix("1stEdition") { out.append("1st Edition") } else if wotc && (item.year.isEmpty ? "9999" : item.year) <= "2003" { out.append("Unlimited") }
        if v == "reverseHolofoil" { out.append("Reverse Holo") }
        if isAltArt(item) { out.append("Alternate Art") }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }.joined(separator: " ")
    }

    private static func features(_ item: Item) -> String {
        let r = item.rarity
        let v = (item.variant ?? "").split(separator: "|").last.map(String.init) ?? ""
        var f: String
        if r == "Promo" { f = v.contains("olofoil") || item.name.range(of: #"(GX|EX|V)\b"#, options: .regularExpression) != nil ? "Holo Promo" : "Promo" }
        else if r == "Rare" && ["holofoil", "unlimitedHolofoil", "1stEditionHolofoil"].contains(v) { f = "Holo Rare" }
        else { f = rarityText[r] ?? ascii(r) }
        return f + (isAltArt(item) ? " Alternate Art" : "")
    }

    static func title(_ item: Item) -> String {
        var parts = ["Pokemon", cardName(item.name), item.number, setName(item.set), item.japanese ? "Japanese" : "English",
                     parallel(item).replacingOccurrences(of: "Alternate Art", with: "").trimmingCharacters(in: .whitespaces), features(item)]
        var t = parts.filter { !$0.isEmpty }.joined(separator: " ")
        if t.count > 80 {
            for drop in [5, 6, 4] where t.count > 80 && !parts[drop].isEmpty {
                parts[drop] = ""
                t = parts.filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        return String(t.prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    static func priceText(_ v: Double) -> String {
        var s = String(format: "%.2f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func row(_ item: Item, options o: EbayOptions, sku: String) -> [String] {
        let cond = item.condition ?? o.defaultCondition
        let ebayCondition = conditions.first { $0.name == cond }?.ebay ?? conditions[1].ebay
        var v = [String: String]()
        v[columns[0]] = "Add"; v["Custom label (SKU)"] = sku; v["Category ID"] = "183050"
        v["Category name"] = "/Collectables/Non-Sport Trading Cards/Trading Card Singles"
        v["Title"] = title(item); v["Start price"] = priceText(item.price); v["Quantity"] = String(max(1, item.quantity))
        v["Item photo URL"] = item.photos.joined(separator: "|"); v["Condition ID"] = "4000-Ungraded"
        v["CD:Card Condition - (ID: 40001)"] = ebayCondition
        v["Description"] = "\(o.intro)<br><br>Condition: \(cond) (based off TCGPlayer Condition Guidelines)"
        v["Format"] = "FixedPrice"; v["Duration"] = "GTC"; v["Best Offer Enabled"] = o.bestOffer ? "1" : "0"; v["Location"] = o.location
        v["Shipping service 1 option"] = o.ship1; v["Shipping service 1 cost"] = o.ship1Cost; v["Shipping service 1 priority"] = o.ship1.isEmpty ? "" : "1"
        v["Shipping service 2 option"] = o.ship2; v["Shipping service 2 cost"] = o.ship2.isEmpty ? "" : o.ship2Cost; v["Shipping service 2 priority"] = o.ship2.isEmpty ? "" : "2"
        v["Max dispatch time"] = o.dispatch; v["Returns accepted option"] = "ReturnsAccepted"; v["Returns within option"] = "Days_30"
        v["Refund option"] = "MoneyBack"; v["Return shipping cost paid by"] = "Buyer"
        v["C:Franchise"] = "Pokemon"; v["C:Set"] = setName(item.set); v["C:Manufacturer"] = "The Pokemon Company"; v["C:Autographed"] = "No"
        v["C:Year Manufactured"] = String(item.year.prefix(4)); v["C:Character"] = character(item); v["C:Features"] = features(item)
        v["C:Parallel/Variety"] = parallel(item); v["C:Type"] = "Non-Sport Trading Card"; v["C:Card Number"] = item.number
        v["C:Card Name"] = cardName(item.name); v["StoreCategory"] = o.storeCategory
        return columns.map { ascii(v[$0] ?? "") }
    }

    private static func cell(_ text: String) -> String {
        text.contains(where: { $0 == "\"" || $0 == "," || $0 == "\n" || $0 == "\r" }) ? "\"\(text.replacingOccurrences(of: "\"", with: "\"\""))\"" : text
    }

    /// The whole file: 4 header lines, CRLF line endings, no byte-order mark.
    static func csv(_ items: [Item], options: EbayOptions) -> String {
        let created = String(Int(Date().timeIntervalSince1970 * 1000))
        var lines = headerLines.map { $0.replacingOccurrences(of: "{created}", with: created) }
        lines.append(columns.map(cell).joined(separator: ","))
        for (i, item) in items.enumerated() {
            let sku = options.skuPrefix + String(format: "%04d", options.skuStart + i)
            lines.append(row(item, options: options, sku: sku).map(cell).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}

struct EbayOptions: Codable, Equatable {
    var skuPrefix = "B11-"
    var skuStart = 1
    var location = "Sydney, NSW"
    var ship1 = "AU_AusPostStandardLetter"
    var ship1Cost = "2"
    var ship2 = "AU_AusPostStandardLetterWithTracking"
    var ship2Cost = "3.5"
    var dispatch = "1"
    var bestOffer = true
    var storeCategory = "45033304011"
    var intro = "Thanks for viewing my listing! We're pokemon fans dedicated to providing affordable cards and hope to see you again in the future.<br><br>All cards will be sent with proper care and protection, sleeve and top loader."
    var defaultCondition = "Lightly Played"
    var uploadPhotos = true
}

struct ListingDraft: Codable, Identifiable, Hashable {
    var id = UUID()
    var lotID: UUID?
    var cardID: String
    var name: String
    var set: String
    var number: String
    var rarity: String
    var year: String
    var japanese: Bool
    var variant: String?
    var price: Double?
    var quantity: Int
    var condition: String
    var photoPaths: [String]
    var photoURLs: [String]
    var image: String?
}

/// Card pictures kept for listings (a card cut out of a photo, when there's no scan of it).
enum ListingPhotos {
    static var folder: URL {
        #if os(macOS)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Emeralda Tracker", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        let folder = base.appendingPathComponent("Listing photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func save(_ image: CGImage?, name: String) -> [String] {
        guard let image else { return [] }
        let clean = String(name.replacingOccurrences(of: #"[/:\\]+"#, with: " ", options: .regularExpression).prefix(80))
        let url = folder.appendingPathComponent("\(clean) \(UUID().uuidString.prefix(6)).jpg")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return [] }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? [url.path] : []
    }
}

/// Photo files on this device for inventory lots. Only uploaded URLs travel with the lot to other devices.
enum LotPhotos {
    private static let key = "Emeralda.lotPhotos"
    static func get(_ id: UUID) -> [String] { (UserDefaults.standard.dictionary(forKey: key) as? [String: [String]])?[id.uuidString] ?? [] }
    static func set(_ id: UUID, _ paths: [String]) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        all[id.uuidString] = paths.isEmpty ? nil : paths
        UserDefaults.standard.set(all, forKey: key)
    }
}

@MainActor
@Observable
final class ListingStore {
    static let shared = ListingStore()

    var drafts: [ListingDraft] = [] { didSet { save() } }
    var options = EbayOptions() { didSet { saveOptions() } }
    private(set) var exporting = false
    private(set) var progress = ""
    /// iPhone: the eBay list opens as a sheet.
    var showList = false

    private static let draftsKey = "Emeralda.ebayDrafts"
    private static let optionsKey = "Emeralda.ebayListing"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.draftsKey), let saved = try? JSONDecoder().decode([ListingDraft].self, from: data) { drafts = saved }
        if let data = UserDefaults.standard.data(forKey: Self.optionsKey), let saved = try? JSONDecoder().decode(EbayOptions.self, from: data) { options = saved }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(drafts), forKey: Self.draftsKey) }
    private func saveOptions() { UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: Self.optionsKey) }

    static func audPrice(listPriceUSD: Double?, marketUSD: Double?) -> Double? {
        let aud = CurrencyStore.shared.rates["AUD"] ?? 1.5
        if let listPriceUSD, listPriceUSD >= 0 { return ListPrice.roundList(listPriceUSD * aud) }
        guard let marketUSD else { return nil }
        return ListPrice.suggestion(market: marketUSD * aud, markupPercent: ListSettings.shared.markupPercent)
    }

    @discardableResult
    func add(lot: Lot, market: Double?) -> ListingDraft {
        if let existing = drafts.first(where: { $0.lotID == lot.id }) { return existing }
        let number = (lot.printedTotal ?? 0) > 0 && !lot.number.contains("/") ? "\(lot.number)/\(lot.printedTotal!)" : lot.number
        let draft = ListingDraft(lotID: lot.id, cardID: lot.cardID, name: lot.name, set: lot.setName, number: number, rarity: lot.rarity, year: "",
                                 japanese: lot.setName.localizedCaseInsensitiveContains("japan"), variant: lot.variant,
                                 price: Self.audPrice(listPriceUSD: lot.listPrice, marketUSD: market), quantity: lot.quantity,
                                 condition: lot.condition.map { CardCondition.resolve($0).rawValue } ?? options.defaultCondition,
                                 photoPaths: LotPhotos.get(lot.id), photoURLs: lot.photos ?? [], image: lot.imageSmall)
        drafts.append(draft)
        return draft
    }

    @discardableResult
    func add(card: RemoteCard, variant: String?, condition: String?, photoPaths: [String] = [], quantity: Int = 1) -> ListingDraft {
        let prices = card.priceMap
        let key = variant.flatMap { prices[$0] != nil ? $0 : nil } ?? VariantName.preferred(in: prices, rarity: card.rarity) ?? prices.keys.sorted().first
        let total = card.set.printedTotal ?? 0
        let raw = card.number ?? ""
        let number = total > 0 && !raw.contains("/") && !raw.isEmpty ? "\(raw)/\(total)" : raw
        let draft = ListingDraft(cardID: card.id, name: card.name, set: card.set.name, number: number, rarity: card.rarity ?? "",
                                 year: String((card.set.releaseDate ?? "").prefix(4)), japanese: card.set.series == "Japan", variant: key,
                                 price: Self.audPrice(listPriceUSD: nil, marketUSD: key.flatMap { prices[$0]?.best }), quantity: quantity,
                                 condition: condition ?? options.defaultCondition, photoPaths: photoPaths, photoURLs: [], image: card.images?.small)
        drafts.append(draft)
        return draft
    }

    // MARK: Photos, hosted by the user's own Cloudflare server (sync-server/)

    private static let uploadedKey = "Emeralda.hostedPhotos"

    nonisolated static func upload(path: String, address: String, syncKey: String) async throws -> String {
        let url = URL(fileURLWithPath: path)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let key = "\(path)|\(attributes[.size] ?? 0)|\(Int((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0))"
        // The server deletes photos after 90 days; links are only reused while they have plenty of time left.
        if let done = (UserDefaults.standard.dictionary(forKey: uploadedKey) as? [String: String])?[key], Self.daysOld(done) < 60 { return done }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CardIndexError.notReady("Couldn’t open \(url.lastPathComponent)") }
        let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600,
                                                                    kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        guard let thumb, let jpeg = NSMutableData() as CFMutableData?, let dest = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CardIndexError.notReady("Couldn’t prepare \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(dest)
        guard let endpoint = URL(string: address + "/v1/photos") else { throw CardIndexError.notReady("The sync server address isn’t valid.") }
        var last = "upload failed"
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(2 * attempt) * 1_000_000_000) }
            var request = URLRequest(url: endpoint, timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("Bearer \(syncKey)", forHTTPHeaderField: "Authorization")
            request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            do {
                let (data, response) = try await URLSession.shared.upload(for: request, from: jpeg as Data)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                if status == 200, let link = answer["url"] as? String, link.hasPrefix("https://") {
                    var all = UserDefaults.standard.dictionary(forKey: uploadedKey) as? [String: String] ?? [:]
                    all = all.filter { Self.daysOld($0.value) < 60 }
                    all[key] = link
                    UserDefaults.standard.set(all, forKey: uploadedKey)
                    return link
                }
                last = answer["error"] as? String ?? "HTTP \(status)"
                if [400, 401, 404, 413, 501, 507].contains(status) { break }
            } catch {
                last = error.localizedDescription
            }
        }
        throw CardIndexError.notReady(last)
    }

    /// Days since a photo went on the server (its link carries the day); 0 for links from anywhere else.
    nonisolated static func daysOld(_ link: String) -> Int {
        guard let range = link.range(of: #"/p/\d+-"#, options: .regularExpression), let day = Int(link[range].dropFirst(3).dropLast()) else { return 0 }
        return Int(Date().timeIntervalSince1970 / 86400) - day
    }

    /// Uploads photos that aren't hosted yet and returns the CSV text plus any problems.
    func prepareExport(library: Library) async -> (csv: String?, count: Int, problems: [String]) {
        exporting = true
        defer { exporting = false; progress = "" }
        var problems: [String] = []
        var urls: [String: String] = [:]
        let paths = options.uploadPhotos ? Array(Set(drafts.flatMap(\.photoPaths))).sorted() : []
        guard paths.isEmpty || SyncEngine.shared.photoHost != nil else {
            return (nil, 0, ["Photos are hosted on your Cloudflare server. Turn on sync in Settings, then export again."])
        }
        for (i, path) in paths.enumerated() {
            guard let host = SyncEngine.shared.photoHost else { break }
            progress = "Uploading photos \(i + 1) of \(paths.count)…"
            do { urls[path] = try await Self.upload(path: path, address: host.address, syncKey: host.key) } catch {
                problems.append("\((path as NSString).lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
        }
        var items: [EbayCSV.Item] = []
        for d in drafts {
            if options.uploadPhotos, d.photoPaths.contains(where: { urls[$0] == nil }) {
                problems.append("\(d.name): its photos weren’t uploaded, left out")
                continue
            }
            let photos = d.photoPaths.compactMap { urls[$0] } + d.photoURLs.filter { Self.daysOld($0) < 85 && !urls.values.contains($0) }
            guard let price = d.price else { problems.append("\(d.name): no price, left out"); continue }
            items.append(EbayCSV.Item(name: d.name, set: d.set, number: d.number, rarity: d.rarity, year: d.year, japanese: d.japanese, variant: d.variant,
                                      price: price, quantity: d.quantity, condition: d.condition, photos: photos))
            if let lotID = d.lotID, !photos.isEmpty { library.setPhotos(id: lotID, photos: photos) }
        }
        guard !items.isEmpty else { return (nil, 0, problems) }
        return (EbayCSV.csv(items, options: options), items.count, problems)
    }

    func exported(count: Int) { options.skuStart += count }
}
