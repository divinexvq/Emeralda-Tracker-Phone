import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Observation
import Vision

// Offline card recognizer, the Card Identifier's method on Apple devices:
// Vision finds each card's outline, the card is straightened and fingerprinted (EF1, same as the
// Windows app and the shared index), the closest cards are then checked against their TCGplayer
// pictures with Vision feature prints. Claude is only the backup.

struct IndexCard: Hashable, Sendable {
    var id: String
    var name: String
    var set: String
    var number: String
    var rarity: String
    var year: String
    var japanese: Bool
    var abbreviation: String
}

enum CardIndexError: LocalizedError {
    case damaged, download(Int), notReady(String)
    var errorDescription: String? {
        switch self {
        case .damaged: "The card index file is damaged."
        case .download(let status): "The card index download answered \(status)."
        case .notReady(let message): message
        }
    }
}

@MainActor
@Observable
final class CardIndexStore {
    static let shared = CardIndexStore()

    enum State: Equatable { case idle, loading, ready, failed }

    private(set) var state: State = .idle
    private(set) var message = ""
    private(set) var built = ""
    private(set) var count = 0

    @ObservationIgnored private(set) var data: CardIndexData?
    @ObservationIgnored private var loading: Task<Void, Never>?

    static let releaseBase = "https://github.com/divinexvq/EmeraldaTrackerREAL/releases/download/card-index"

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("Emeralda Tracker/card-index", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private init() {}

    func load(force: Bool = false) async {
        if state == .ready && !force { return }
        if let loading, !force { await loading.value; return }
        state = .loading
        message = "Loading the card index…"
        let task = Task { @MainActor in
            do {
                let (index, catalog, info) = try await Self.files(force: force) { [weak self] text in
                    Task { @MainActor in self?.message = text }
                }
                try parse(index: index, catalog: catalog)
                built = info["built"] as? String ?? ""
                state = .ready
                message = "\(count.formatted()) cards"
            } catch {
                state = .failed
                message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            loading = nil
        }
        loading = task
        await task.value
    }

    /// For the self-check: loads the index from files already on disk.
    func load(indexFile: URL, catalogFile: URL) throws {
        let index = try Self.inflate(Data(contentsOf: indexFile))
        let catalog = try Self.inflate(Data(contentsOf: catalogFile))
        try parse(index: index, catalog: catalog)
        state = .ready
    }

    private nonisolated static func inflate(_ data: Data) throws -> Data {
        // Apple's "zlib" here is raw DEFLATE, which is what the index is stored as.
        try (data as NSData).decompressed(using: .zlib) as Data
    }

    private nonisolated static func download(_ name: String, to url: URL) async throws {
        var request = URLRequest(url: URL(string: "\(releaseBase)/\(name)")!)
        request.timeoutInterval = 300
        request.setValue("EmeraldaTracker", forHTTPHeaderField: "User-Agent")
        let (temp, response) = try await URLSession.shared.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw CardIndexError.download(status) }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temp, to: url)
    }

    private nonisolated static func files(force: Bool, status: @escaping @Sendable (String) -> Void) async throws -> (Data, Data, [String: Any]) {
        let folder = await MainActor.run { Self.folder }
        let index = folder.appendingPathComponent("card-index.bin.deflate")
        let catalog = folder.appendingPathComponent("card-catalog.json.deflate")
        let info = folder.appendingPathComponent("card-index.json")
        let fm = FileManager.default
        var stale = force || !fm.fileExists(atPath: index.path) || !fm.fileExists(atPath: catalog.path)
        if !stale, let date = (try? fm.attributesOfItem(atPath: index.path))?[.modificationDate] as? Date, Date().timeIntervalSince(date) > 7 * 86400 {
            // Weekly: only download again when GitHub has a newer build.
            if let data = try? await URLSession.shared.data(from: URL(string: "\(releaseBase)/card-index.json")!).0,
               let remote = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let local = (try? Data(contentsOf: info)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                stale = (remote["built"] as? String) != (local?["built"] as? String)
                if !stale { try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: index.path) }
            }
        }
        if stale {
            status("Downloading the card index (about 12 MB)…")
            try await download("card-index.json", to: info)
            try await download("card-catalog.json.deflate", to: catalog)
            try await download("card-index.bin.deflate", to: index)
        }
        let meta = (try? Data(contentsOf: info)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return (try inflate(Data(contentsOf: index)), try inflate(Data(contentsOf: catalog)), meta)
    }

    private func parse(index: Data, catalog: Data) throws {
        let parsed = try CardIndexData(index: index, catalog: catalog)
        data = parsed
        count = parsed.ids.count
    }
}

/// The parsed index: fingerprints and the card list. Read-only once made, so any thread can use it.
final class CardIndexData: @unchecked Sendable {
    let ids: [UInt32]
    let table: [UInt8]
    let cards: [String: IndexCard]

    init(index: Data, catalog: Data) throws {
        let bytes = [UInt8](index)
        guard bytes.count >= 12, bytes[0] == 0x45, bytes[1] == 0x4D, bytes[2] == 0x43, bytes[3] == 0x49 else { throw CardIndexError.damaged }
        func u32(_ at: Int) -> UInt32 { UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24 }
        let total = Int(u32(8))
        let record = 4 + CardFingerprint.bytes
        guard bytes.count >= 12 + total * record else { throw CardIndexError.damaged }
        var ids = [UInt32](repeating: 0, count: total)
        var table = [UInt8](repeating: 0, count: total * CardFingerprint.bytes)
        for i in 0..<total {
            let at = 12 + i * record
            ids[i] = u32(at)
            table.replaceSubrange((i * CardFingerprint.bytes)..<((i + 1) * CardFingerprint.bytes), with: bytes[(at + 4)..<(at + record)])
        }
        guard let json = try JSONSerialization.jsonObject(with: catalog) as? [String: Any], let rows = json["cards"] as? [[Any]] else { throw CardIndexError.damaged }
        var cards: [String: IndexCard] = [:]
        for row in rows where row.count >= 8 {
            let id = "\(row[0])"
            let jp = (row[6] as? NSNumber)?.boolValue ?? false
            cards[id] = IndexCard(id: id, name: row[1] as? String ?? "", set: row[2] as? String ?? "", number: row[3] as? String ?? "",
                                  rarity: row[4] as? String ?? "", year: row[5] as? String ?? "", japanese: jp, abbreviation: row[7] as? String ?? "")
        }
        self.ids = ids
        self.table = table
        self.cards = cards
    }

    /// Closest cards by fingerprint (both ways up), best first.
    func shortlist(_ fingerprints: [[UInt8]], count n: Int, language: Bool? = nil) -> [(id: String, hash: Double)] {
        let ids = self.ids
        let cards = self.cards
        var best: [Int: Double] = [:]
        table.withUnsafeBufferPointer { table in
            for fp in fingerprints {
                var scores = [(Int, Double)]()
                scores.reserveCapacity(ids.count)
                for i in 0..<ids.count {
                    if let japanese = language, cards[String(ids[i])]?.japanese != japanese { continue }
                    scores.append((i, CardFingerprint.score(fp, table, i * CardFingerprint.bytes)))
                }
                scores.sort { $0.1 < $1.1 }
                for (i, s) in scores.prefix(n) { best[i] = min(best[i] ?? .infinity, s) }
            }
        }
        return best.sorted { $0.value < $1.value }.prefix(n).map { (String(ids[$0.key]), $0.value) }
    }
}

// MARK: - Finding cards

typealias CardQuad = [CGPoint] // top-left, top-right, bottom-right, bottom-left, in image pixels (top-left origin)

enum CardRecognizer {
    static let cardWidth = 250
    static let cardHeight = 349

    struct Match: Hashable, Sendable {
        enum Confidence: String, Sendable { case high, medium, low, alternative }
        var card: IndexCard
        var hash: Double
        var featureDistance: Float?
        var confidence: Confidence
    }

    struct FoundCard: Sendable {
        var corners: CardQuad?
        var view: RGBImage
        var matches: [Match]
        var isBack: Bool
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// Corners in reading order, turned so the card stands portrait.
    static func order(_ pts: [CGPoint]) -> CardQuad {
        let sum = pts.map { $0.x + $0.y }
        let diff = pts.map { $0.y - $0.x }
        var out = [pts[sum.firstIndex(of: sum.min()!)!], pts[diff.firstIndex(of: diff.min()!)!], pts[sum.firstIndex(of: sum.max()!)!], pts[diff.firstIndex(of: diff.max()!)!]]
        if distance(out[1], out[0]) > distance(out[3], out[0]) { out = [out[3], out[0], out[1], out[2]] }
        return out
    }

    static func area(_ q: CardQuad) -> CGFloat {
        var a: CGFloat = 0
        for i in 0..<q.count { let p = q[i], n = q[(i + 1) % q.count]; a += p.x * n.y - n.x * p.y }
        return abs(a) / 2
    }

    static func centre(_ q: CardQuad) -> CGPoint {
        CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4)
    }

    static func inside(_ q: CardQuad, _ p: CGPoint) -> Bool {
        var sign: CGFloat = 0
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4]
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if cross == 0 { continue }
            if sign == 0 { sign = cross > 0 ? 1 : -1 } else if (cross > 0 ? 1 : -1) != sign { return false }
        }
        return true
    }

    /// Outlines of the same card go together (the art window sits inside the card); outlines around
    /// several cards (a mat, the table edge) are dropped. Groups come back in reading order.
    static func group(_ quads: [CardQuad]) -> [[CardQuad]] {
        let keep = quads.filter { q in
            let within = quads.filter { $0 != q && inside(q, centre($0)) }
            let separate = within.filter { a in !within.contains { b in b != a && (inside(b, centre(a)) || inside(a, centre(b))) } }
            return separate.count < 2
        }.sorted { area($0) > area($1) }
        var groups: [[CardQuad]] = []
        for q in keep {
            if let i = groups.firstIndex(where: { inside($0[0], centre(q)) }) { groups[i].append(q) } else { groups.append([q]) }
        }
        let tall = groups.isEmpty ? 1 : groups.map { distance($0[0][0], $0[0][3]) }.reduce(0, +) / CGFloat(groups.count)
        return groups.sorted { a, b in
            let ca = centre(a[0]), cb = centre(b[0])
            return abs(ca.y - cb.y) > tall * 0.5 ? ca.y < cb.y : ca.x < cb.x
        }
    }

    /// Card-shaped outlines Vision finds in the picture.
    static func findCards(in image: CGImage, maximum: Int = 12, minimumSize: Float = 0.12) -> [CardQuad] {
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = maximum
        request.minimumAspectRatio = 0.5
        request.maximumAspectRatio = 1.0
        request.minimumSize = minimumSize
        request.quadratureTolerance = 25
        request.minimumConfidence = 0.5
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let total = w * h
        var out: [CardQuad] = []
        for r in request.results ?? [] {
            let pts = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map { CGPoint(x: $0.x * w, y: (1 - $0.y) * h) }
            let q = order(pts)
            let width = (distance(q[1], q[0]) + distance(q[2], q[3])) / 2
            let height = (distance(q[3], q[0]) + distance(q[2], q[1])) / 2
            guard height > 0 else { continue }
            let ratio = width / height
            guard ratio > 0.55, ratio < 0.9, area(q) < total * 0.985 else { continue }
            if out.contains(where: { o in zip(o, q).allSatisfy { abs($0.x - $1.x) < 0.03 * max(w, h) && abs($0.y - $1.y) < 0.03 * max(w, h) } }) { continue }
            out.append(q)
        }
        return out
    }

    /// The card straightened to 250 × 349 (homography, bilinear).
    static func warp(_ image: RGBImage, _ q: CardQuad, width W: Int = cardWidth, height H: Int = cardHeight) -> RGBImage {
        // Homography mapping the unit rectangle to the quad.
        let (x0, y0) = (Double(q[0].x), Double(q[0].y)), (x1, y1) = (Double(q[1].x), Double(q[1].y))
        let (x2, y2) = (Double(q[2].x), Double(q[2].y)), (x3, y3) = (Double(q[3].x), Double(q[3].y))
        let dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3
        let dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3
        let den = dx1 * dy2 - dx2 * dy1
        let g = den == 0 ? 0 : (dx3 * dy2 - dx2 * dy3) / den
        let hh = den == 0 ? 0 : (dx1 * dy3 - dx3 * dy1) / den
        let a = x1 - x0 + g * x1, b = x3 - x0 + hh * x3, c = x0
        let d = y1 - y0 + g * y1, e = y3 - y0 + hh * y3, f = y0
        var out = [UInt8](repeating: 0, count: W * H * 3)
        let src = image.data, sw = image.width, sh = image.height
        for oy in 0..<H {
            let v = (Double(oy) + 0.5) / Double(H)
            for ox in 0..<W {
                let u = (Double(ox) + 0.5) / Double(W)
                let z = g * u + hh * v + 1
                let sx = (a * u + b * v + c) / z - 0.5
                let sy = (d * u + e * v + f) / z - 0.5
                let ix = Int(sx.rounded(.down)), iy = Int(sy.rounded(.down))
                let fx = sx - Double(ix), fy = sy - Double(iy)
                for ch in 0..<3 {
                    func px(_ x: Int, _ y: Int) -> Double {
                        let cx = min(max(x, 0), sw - 1), cy = min(max(y, 0), sh - 1)
                        return Double(src[(cy * sw + cx) * 3 + ch])
                    }
                    let top = px(ix, iy) * (1 - fx) + px(ix + 1, iy) * fx
                    let bottom = px(ix, iy + 1) * (1 - fx) + px(ix + 1, iy + 1) * fx
                    out[(oy * W + ox) * 3 + ch] = UInt8(max(0, min(255, (top * (1 - fy) + bottom * fy).rounded())))
                }
            }
        }
        return RGBImage(width: W, height: H, data: out)
    }

    /// The whole picture (a tight crop or a scan) at the comparison size, turned upright if it lies sideways.
    static func plainView(_ image: CGImage) -> RGBImage? {
        var source = image
        if image.width > Int(Double(image.height) * 1.15), let turned = rotate90(image) { source = turned }
        return RGBImage(source, width: cardWidth, height: cardHeight)
    }

    static func rotate90(_ image: CGImage) -> CGImage? {
        let w = image.height, h = image.width
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: CGFloat(w), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// True for the standard Pokémon card back (mostly saturated blue).
    static func isCardBack(_ card: RGBImage) -> Bool {
        var blue = 0
        let n = card.width * card.height
        for i in 0..<n {
            let r = Double(card.data[i * 3]) / 255, g = Double(card.data[i * 3 + 1]) / 255, b = Double(card.data[i * 3 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            guard mx > mn, mx * 255 >= 60, (mx - mn) / mx * 255 >= 90 else { continue }
            var hue = mx == r ? (g - b) / (mx - mn) : mx == g ? 2 + (b - r) / (mx - mn) : 4 + (r - g) / (mx - mn)
            hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360) / 2
            if hue >= 95 && hue <= 125 { blue += 1 }
        }
        return Double(blue) / Double(n) > 0.45
    }

    // MARK: Reading the card number

    /// "054/091" → "54/91", "SVP 053" → "SVP53": the form card numbers are compared in.
    static func normalisedNumber(_ text: String) -> String {
        let cleaned = text.uppercased().filter { !$0.isWhitespace }
        var out = ""
        var digits = ""
        func flush() { if !digits.isEmpty { out += String(Int(digits) ?? 0); digits = "" } }
        for ch in cleaned {
            if ch.isASCII && ch.isNumber { digits.append(ch) } else { flush(); if ch.isLetter || ch == "/" { out.append(ch) } }
        }
        flush()
        return out
    }

    /// Reads the collector number printed at the bottom of the card ("125/197", "SWSH020"), either way up.
    static func readNumbers(_ image: RGBImage, _ q: CardQuad?) -> Set<String> {
        guard let q else { return [] }
        let big = warp(image, q, width: 600, height: 838)
        guard let cg = big.cgImage() else { return [] }
        var found = Set<String>()
        let strips = [CGRect(x: 0, y: 760, width: 600, height: 78), CGRect(x: 0, y: 0, width: 600, height: 78)]
        for (i, rect) in strips.enumerated() {
            guard var strip = cg.cropping(to: rect) else { continue }
            if i == 1, let turned = rotate90(strip).flatMap(rotate90) { strip = turned }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: strip, options: [:]).perform([request])
            for line in request.results ?? [] {
                guard let text = line.topCandidates(1).first?.string else { continue }
                for pattern in [#"\d{1,3}\s*/\s*\d{1,3}"#, #"(SWSH|SVP|SV|SM|XY|BW|TG|GG|SWSHP)\s*\d{1,3}"#] {
                    var search = text.startIndex..<text.endIndex
                    while let r = text.range(of: pattern, options: [.regularExpression, .caseInsensitive], range: search) {
                        found.insert(normalisedNumber(String(text[r])))
                        search = r.upperBound..<text.endIndex
                    }
                }
            }
        }
        return found
    }

    // MARK: Checking against TCGplayer's pictures

    static func imageURL(_ id: String, large: Bool = true) -> URL {
        URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_\(large ? "in_1000x1000" : "200w").jpg")!
    }

    private actor PrintCache {
        var prints: [String: VNFeaturePrintObservation] = [:]
        var order: [String] = []
        func get(_ id: String) -> VNFeaturePrintObservation? { prints[id] }
        func put(_ id: String, _ print: VNFeaturePrintObservation) {
            prints[id] = print
            order.append(id)
            if order.count > 150 { prints[order.removeFirst()] = nil }
        }
    }
    private static let cache = PrintCache()

    /// Set by the --card-check command to print what the picture check does.
    nonisolated(unsafe) static var debugLog = false

    static func featurePrint(_ image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results?.first
    }

    final class PrintBox: @unchecked Sendable {
        let print: VNFeaturePrintObservation
        init(_ print: VNFeaturePrintObservation) { self.print = print }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// Vision work runs on its own queue, not on Swift's few concurrency threads.
    static func featurePrintOffPool(_ image: CGImage) async -> PrintBox? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: featurePrint(image).map(PrintBox.init))
            }
        }
    }

    /// Gives up after `seconds` so one slow picture can't hold up the answer.
    static func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withCheckedContinuation { continuation in
            let once = Once()
            Task { let value = await work(); if once.claim() { continuation.resume(returning: value) } }
            Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); if once.claim() { continuation.resume(returning: nil) } }
        }
    }

    private static func referencePrint(_ id: String) async -> PrintBox? {
        if let hit = await cache.get(id) { return PrintBox(hit) }
        let started = Date()
        for large in [true, false] {
            var request = URLRequest(url: imageURL(id, large: large))
            request.timeoutInterval = 10
            request.setValue("https://www.tcgplayer.com/", forHTTPHeaderField: "Referer")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let rgb = RGBImage(image, width: cardWidth, height: cardHeight),
                  let scaled = rgb.cgImage() else {
                if debugLog { print("  picture \(id) \(large ? "large" : "small") failed after \(String(format: "%.1f", Date().timeIntervalSince(started)))s") }
                continue
            }
            guard let box = await featurePrintOffPool(scaled) else { continue }
            await cache.put(id, box.print)
            if debugLog { print("  picture \(id) ok in \(String(format: "%.1f", Date().timeIntervalSince(started)))s") }
            return box
        }
        return nil
    }

    /// Identifies one card from views of it (straightened, plain). Best first; the first carries the confidence.
    static func identify(views: [RGBImage], index: CardIndexData, japanese: Bool? = nil, check: Bool = true, numbers: Set<String> = []) async -> [Match] {
        var fps: [[UInt8]] = []
        for v in views { fps.append(CardFingerprint.fingerprint(v)); fps.append(CardFingerprint.fingerprint(v.rotated180)) }
        let short = index.shortlist(fps, count: 12, language: japanese)
        guard let best = short.first else { return [] }
        let cards = index.cards
        // Close calls (reprints, the same Pokémon with similar art) are settled by comparing pictures.
        let close = short.filter { $0.hash <= best.hash + 60 }
        var distances: [String: Float] = [:]
        if check, close.count > 1, let query = views.first?.cgImage(), let flipped = views.first?.rotated180.cgImage(),
           let q = await featurePrintOffPool(query), let qr = await featurePrintOffPool(flipped) {
            let candidates = Array(close.prefix(8))
            // A few at a time, each with a time limit.
            for batch in stride(from: 0, to: candidates.count, by: 4) {
                let slice = candidates[batch..<min(batch + 4, candidates.count)]
                await withTaskGroup(of: (String, Float?).self) { group in
                    for c in slice {
                        group.addTask {
                            guard let r = await within(15, { await referencePrint(c.id) }) else { return (c.id, nil) }
                            var a: Float = 0, b: Float = 0
                            try? q.print.computeDistance(&a, to: r.print)
                            try? qr.print.computeDistance(&b, to: r.print)
                            return (c.id, min(a, b))
                        }
                    }
                    for await (id, d) in group { if let d { distances[id] = d } }
                }
            }
        }
        // Fingerprint distance plus picture distance (150 points per 1.0), so a picture only overrules a clear fingerprint lead.
        let worst = distances.values.max() ?? 0
        // The number read off the card settles reprints with the same artwork (e.g. 125/197 vs 054/091).
        func numberMatches(_ id: String) -> Bool {
            guard !numbers.isEmpty, let number = cards[id]?.number, !number.isEmpty else { return false }
            let n = normalisedNumber(number)
            let parts = n.split(separator: "/").map(String.init)
            return numbers.contains { read in
                let got = read.split(separator: "/").map(String.init)
                guard got.first == parts.first, let head = got.first, !head.isEmpty else { return false }
                // A total cut short by the photo ("66/19" for 066/197) still counts.
                if got.count < 2 || parts.count < 2 { return got.count == parts.count }
                return parts[1].hasPrefix(got[1]) || got[1].hasPrefix(parts[1])
            }
        }
        func combined(_ r: (id: String, hash: Double)) -> Double { r.hash + 150 * Double(distances[r.id] ?? worst) - (numberMatches(r.id) ? 80 : 0) }
        let ranked = short.sorted { combined($0) < combined($1) }
        let top = ranked[0]
        let gap = ranked.count > 1 ? combined(ranked[1]) - combined(top) : .infinity
        let confidence: Match.Confidence = top.hash <= 200 && (numberMatches(top.id) || gap >= (distances.isEmpty ? 40 : 25)) ? .high : top.hash <= 300 ? .medium : .low
        return ranked.prefix(8).enumerated().compactMap { i, r in
            guard let card = cards[r.id] else { return nil }
            return Match(card: card, hash: r.hash, featureDistance: distances[r.id], confidence: i == 0 ? confidence : .alternative)
        }
    }

    /// Finds and identifies every card in a photo or scan.
    static func identify(photo: CGImage, index: CardIndexData, maxCards: Int = 9, check: Bool = true) async -> [FoundCard] {
        guard let full = RGBImage(photo) else { return [] }
        let groups = Array(group(findCards(in: photo)).prefix(maxCards))
        var work: [(CardQuad?, [RGBImage])] = groups.map { g in (g[0], g.map { warp(full, $0) }) }
        if work.count <= 1, let whole = plainView(photo) {
            if work.isEmpty { work = [(nil, [whole])] } else { work[0].1.append(whole) }
        }
        var out: [FoundCard] = []
        for (corners, views) in work {
            let view = views[0]
            if isCardBack(view) { out.append(FoundCard(corners: corners, view: view, matches: [], isBack: true)); continue }
            var numbers = Set<String>()
            if let corners {
                numbers = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: readNumbers(full, corners)) }
                }
            }
            if debugLog { print("  number read: \(numbers.sorted().joined(separator: ", "))") }
            let matches = await identify(views: views, index: index, check: check, numbers: numbers)
            out.append(FoundCard(corners: corners, view: view, matches: matches, isBack: false))
        }
        return out
    }
}
