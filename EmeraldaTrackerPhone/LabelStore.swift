import Foundation
import Observation

// Label maker state: designs (kept on this device), the printer connection, and price labels.

struct LabelSettings: Codable, Equatable {
    var priceTemplate = LabelDesign.priceTemplate
    var current = LabelDesign.standard
    var designs: [String: LabelDesign] = [:]
    var feedAdjMm = 0.0
    var realign = false
    var prefeed = false
    var lastPrinter: UUID?
    var lastSerialPort: String?
}

struct PriceLabelItem: Identifiable {
    let id = UUID()
    var title: String
    var fields: LabelFields
    var copies = 1
}

struct PriceLabelRequest: Identifiable {
    let id = UUID()
    var items: [PriceLabelItem]
}

@MainActor
@Observable
final class LabelStore {
    static let shared = LabelStore()

    var settings = LabelSettings() { didSet { save() } }
    private(set) var printer: LabelPrinter?
    private(set) var printerName = ""
    private(set) var connecting = false
    private(set) var printing = false
    private(set) var info = ""
    private(set) var log: [String] = []
    /// Price labels waiting for the print sheet (from Inventory, the inspector or Photo ID).
    var request: PriceLabelRequest?
    /// iPhone: the label maker opens as a sheet.
    var showDesigner = false

    private static let key = "Emeralda.labels"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(LabelSettings.self, from: data) { settings = saved }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.key) }

    var connected: Bool { printer != nil }

    func note(_ text: String) {
        log.append("\(Date().formatted(date: .omitted, time: .standard))  \(text)")
        if log.count > 60 { log.removeFirst(log.count - 60) }
    }

    func importDesigns(_ data: Data) throws -> String {
        let got = try LabelImport(data)
        for (name, design) in got.designs { settings.designs[name] = design }
        if let t = got.priceTemplate { settings.priceTemplate = t }
        if let c = got.current { settings.current = c }
        if let f = got.feedAdjMm { settings.feedAdjMm = f }
        if let r = got.realign { settings.realign = r }
        return "Imported \(got.designs.count) \(got.designs.count == 1 ? "design" : "designs")\(got.priceTemplate != nil ? " and the price label template" : "")."
    }

    private func attach(_ transport: LabelTransport) async throws {
        let p = LabelPrinter(transport: transport)
        p.log = { [weak self] in self?.note($0) }
        p.info = { [weak self] in self?.info = $0 }
        printer = p
        printerName = transport.name
        if let ble = transport as? BLELabelTransport {
            ble.onDisconnect = { [weak self] in Task { @MainActor in
                guard let self, self.printer?.transport === ble else { return }
                self.printer = nil
                self.info = ""
                self.note("The printer disconnected.")
            } }
        }
        try await p.hello()
        note("Connected to \(transport.name).")
    }

    func connect(bluetooth id: UUID) async throws {
        connecting = true
        defer { connecting = false }
        disconnect()
        do {
            let transport = try await BLEPrinterScanner.shared.connect(id)
            settings.lastPrinter = id
            try await attach(transport)
        } catch {
            note((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            throw error
        }
    }

    #if os(macOS)
    func connect(serial path: String) async throws {
        connecting = true
        defer { connecting = false }
        disconnect()
        do {
            let transport = try SerialLabelTransport(path: path)
            settings.lastSerialPort = path
            try await attach(transport)
        } catch {
            note((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            throw error
        }
    }
    #endif

    /// Reconnects to the printer used last time.
    func reconnect() async throws {
        if printer != nil { return }
        if let id = settings.lastPrinter { try await connect(bluetooth: id); return }
        #if os(macOS)
        if let path = settings.lastSerialPort { try await connect(serial: path); return }
        #endif
        throw LabelTransportError.notFound
    }

    func disconnect() {
        printer?.transport.close()
        printer = nil
        info = ""
        printerName = ""
    }

    func print(_ design: LabelDesign, fields: [LabelFields?], copies: Int = 1) async throws {
        try await reconnect()
        guard let printer else { throw LabelTransportError.notFound }
        printing = true
        defer { printing = false }
        var first = true
        for f in fields {
            let rendered = LabelRenderer.render(design, fields: f)
            for _ in 0..<max(1, copies) {
                try await printer.print(rendered, design: design, first: first, prefeed: settings.prefeed, realign: settings.realign, feedAdjMm: settings.feedAdjMm)
                first = false
            }
        }
    }

    func printPriceLabels(_ items: [(fields: LabelFields, copies: Int)]) async throws {
        let list = items.flatMap { item in Array(repeating: item.fields, count: max(0, item.copies)) }
        guard !list.isEmpty else { return }
        try await print(settings.priceTemplate, fields: list)
        note("Printed \(list.count) price \(list.count == 1 ? "label" : "labels").")
    }

    func feed() async throws { try await reconnect(); try await printer?.feed() }
    func calibrate(paper: String) async throws { try await reconnect(); try await printer?.calibrate(paper: paper) }

    // MARK: Price label fields

    private static func money(_ aud: Double?) -> String {
        guard let aud else { return "" }
        return aud.truncatingRemainder(dividingBy: 1) == 0 ? "$\(Int(aud))" : String(format: "$%.2f", aud)
    }

    static func fields(lot: Lot, market: Double?) -> LabelFields {
        let rate = CurrencyStore.shared.rates["AUD"] ?? 1.5
        let price = ListingStore.audPrice(listPriceUSD: lot.listPrice, marketUSD: market)
        let number = (lot.printedTotal ?? 0) > 0 && !lot.number.contains("/") ? "\(lot.number)/\(lot.printedTotal!)" : lot.number
        return ["price": money(price), "final": price.map { $0.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int($0))" : String(format: "%.2f", $0) } ?? "",
                "aud": market.map { String(format: "%.2f", $0 * rate) } ?? "", "usd": market.map { String(format: "%.2f", $0) } ?? "",
                "name": lot.name, "set": lot.setName, "number": number, "rarity": lot.rarity, "printing": VariantName.display(lot.variant),
                "lang": lot.setName.localizedCaseInsensitiveContains("japan") ? "Japanese" : "English", "id": lot.cardID,
                "url": lot.tcgplayerURL ?? "https://www.tcgplayer.com/product/\(lot.cardID)"]
    }

    static func fields(card: RemoteCard, variant: String?) -> LabelFields {
        let rate = CurrencyStore.shared.rates["AUD"] ?? 1.5
        let prices = card.priceMap
        let key = variant.flatMap { prices[$0] != nil ? $0 : nil } ?? VariantName.preferred(in: prices, rarity: card.rarity)
        let market = key.flatMap { prices[$0]?.best }
        let price = ListingStore.audPrice(listPriceUSD: nil, marketUSD: market)
        let total = card.set.printedTotal ?? 0
        let raw = card.number ?? ""
        return ["price": money(price), "final": price.map { $0.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int($0))" : String(format: "%.2f", $0) } ?? "",
                "aud": market.map { String(format: "%.2f", $0 * rate) } ?? "", "usd": market.map { String(format: "%.2f", $0) } ?? "",
                "name": card.name, "set": card.set.name, "number": total > 0 && !raw.contains("/") && !raw.isEmpty ? "\(raw)/\(total)" : raw,
                "rarity": card.rarity ?? "", "printing": key.map { VariantName.display($0) } ?? "",
                "lang": card.set.series == "Japan" ? "Japanese" : "English", "id": card.id,
                "url": card.tcgplayer?.url ?? "https://www.tcgplayer.com/product/\(card.id)"]
    }
}
