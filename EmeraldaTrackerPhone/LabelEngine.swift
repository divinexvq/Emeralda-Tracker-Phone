import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO

// Label maker for the Anko / AumiLabel AL-xxxx label printer (Kmart 43559312), ported from the Card Identifier's
// labels.py. Same design JSON (label-maker.html), same layout rules and the same printer commands as the
// Windows app, so designs move freely between all three apps.

enum LabelSpec {
    static let headDots = 96
    static let dotsPerMM = 176.0 / 25.4
    static let tailRows = 17
    static let placeholders = "{price} {final} {aud} {usd} {name} {set} {number} {rarity} {printing} {lang} {id} {url}"
    static func lengthDots(_ design: LabelDesign) -> Int { max(16, Int((design.lenMm * dotsPerMM).rounded())) }
}

struct LabelItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case text, qr, barcode, image, box }
    var id: String
    var type: Kind
    var x: Double
    var y: Double
    var text: String?
    var size: Double?
    var bold: Bool?
    var font: String?
    var align: String?
    var fit: Bool?
    var data: String?
    var format: String?
    var height: Double?
    var module: Double?
    var showText: Bool?
    var src: String?
    var w: Double?
    var h: Double?
    var thick: Double?
    var fill: Bool?

    static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(7)).lowercased() }

    static func make(_ kind: Kind, in design: LabelDesign) -> LabelItem {
        let cx = Double(LabelSpec.lengthDots(design) / 2)
        var it = LabelItem(id: newID(), type: kind, x: cx, y: 48)
        switch kind {
        case .text: it.text = "Text"; it.size = 32; it.bold = true; it.font = "sans-serif"; it.align = "center"; it.fit = false
        case .qr: it.data = "https://example.com"; it.size = 88; it.x = cx - 44; it.y = 4
        case .barcode: it.data = "123456789"; it.format = "CODE128"; it.height = 60; it.module = 1; it.showText = true; it.x = 10; it.y = 8
        case .image: it.src = ""; it.w = 88; it.x = cx - 44; it.y = 4
        case .box: it.x = 4; it.y = 4; it.w = 120; it.h = 40; it.thick = 2; it.fill = false
        }
        return it
    }

    var summary: String {
        switch type {
        case .text: "“\(text ?? "")”"
        case .qr: "QR · \(data ?? "")"
        case .barcode: "\(format ?? "CODE128") · \(data ?? "")"
        case .image: "Picture"
        case .box: "Box"
        }
    }

    init(id: String, type: Kind, x: Double, y: Double) {
        self.id = id
        self.type = type
        self.x = x
        self.y = y
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? Self.newID()
        type = try c.decode(Kind.self, forKey: .type)
        x = (try? c.decode(Double.self, forKey: .x)) ?? 0
        y = (try? c.decode(Double.self, forKey: .y)) ?? 0
        text = try? c.decode(String.self, forKey: .text)
        size = try? c.decode(Double.self, forKey: .size)
        bold = try? c.decode(Bool.self, forKey: .bold)
        font = try? c.decode(String.self, forKey: .font)
        align = try? c.decode(String.self, forKey: .align)
        fit = try? c.decode(Bool.self, forKey: .fit)
        data = try? c.decode(String.self, forKey: .data)
        format = try? c.decode(String.self, forKey: .format)
        height = try? c.decode(Double.self, forKey: .height)
        module = try? c.decode(Double.self, forKey: .module)
        showText = try? c.decode(Bool.self, forKey: .showText)
        src = try? c.decode(String.self, forKey: .src)
        w = try? c.decode(Double.self, forKey: .w)
        h = try? c.decode(Double.self, forKey: .h)
        thick = try? c.decode(Double.self, forKey: .thick)
        fill = try? c.decode(Bool.self, forKey: .fill)
    }
}

struct LabelDesign: Codable, Hashable {
    var lenMm: Double = 40
    var paper: String = "00"
    var density: Int = 15
    var border = false
    var invert = false
    var dither = true
    var flip = false
    var items: [LabelItem] = []

    static var standard: LabelDesign {
        var d = LabelDesign()
        var it = LabelItem(id: LabelItem.newID(), type: .text, x: 138, y: 48)
        it.text = "Hello!"; it.size = 40; it.bold = true; it.font = "sans-serif"; it.align = "center"
        d.items = [it]
        return d
    }

    static var priceTemplate: LabelDesign {
        var d = LabelDesign(lenMm: 30, dither: false)
        func text(_ t: String, _ size: Double, _ bold: Bool, _ y: Double) -> LabelItem {
            var it = LabelItem(id: LabelItem.newID(), type: .text, x: 104, y: y)
            it.text = t; it.size = size; it.bold = bold; it.font = "sans-serif"; it.align = "center"; it.fit = true
            return it
        }
        d.items = [text("{price}", 52, true, 36), text("{name}", 16, true, 74), text("{set} {number}", 12, false, 89)]
        return d
    }

    init(lenMm: Double = 40, dither: Bool = true) {
        self.lenMm = lenMm
        self.dither = dither
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lenMm = (try? c.decode(Double.self, forKey: .lenMm)) ?? 40
        paper = (try? c.decode(String.self, forKey: .paper)) ?? "00"
        density = min(15, max(1, Int((try? c.decode(Double.self, forKey: .density)) ?? 15)))
        border = (try? c.decode(Bool.self, forKey: .border)) ?? false
        invert = (try? c.decode(Bool.self, forKey: .invert)) ?? false
        dither = (try? c.decode(Bool.self, forKey: .dither)) ?? true
        flip = (try? c.decode(Bool.self, forKey: .flip)) ?? false
        items = (try? c.decode([LossyItem].self, forKey: .items))?.compactMap(\.item) ?? []
    }

    private struct LossyItem: Decodable {
        var item: LabelItem?
        init(from decoder: Decoder) throws { item = try? LabelItem(from: decoder) }
    }
}

typealias LabelFields = [String: String]

enum LabelSample {
    static let fields: LabelFields = ["price": "$12", "final": "12", "aud": "10.03", "usd": "6.59", "name": "Charizard ex", "set": "Obsidian Flames",
                                      "number": "125/197", "rarity": "Double Rare", "printing": "Normal", "lang": "English", "id": "509981",
                                      "url": "https://www.tcgplayer.com/product/509981"]
}

func fillPlaceholders(_ text: String, _ fields: LabelFields?) -> String {
    guard let fields, text.contains("{") else { return text }
    var out = ""
    var i = text.startIndex
    while i < text.endIndex {
        if text[i] == "{", let close = text[i...].firstIndex(of: "}") {
            let key = String(text[text.index(after: i)..<close])
            if !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), let value = fields[key] {
                out += value
                i = text.index(after: close)
                continue
            }
        }
        out.append(text[i])
        i = text.index(after: i)
    }
    return out
}

/// Reads the label designs from the Card Identifier's data/settings.json, or one exported design.
struct LabelImport {
    var priceTemplate: LabelDesign?
    var current: LabelDesign?
    var designs: [String: LabelDesign] = [:]
    var feedAdjMm: Double?
    var realign: Bool?

    init(_ data: Data) throws {
        let decoder = JSONDecoder()
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        func design(_ any: Any?) -> LabelDesign? {
            guard let any, let d = try? JSONSerialization.data(withJSONObject: any), let obj = any as? [String: Any], obj["items"] is [Any] else { return nil }
            return try? decoder.decode(LabelDesign.self, from: d)
        }
        if json["items"] is [Any], let single = design(json) {
            designs["Imported"] = single
            return
        }
        priceTemplate = design(json["price_template"])
        current = design(json["label_current"])
        for (name, value) in json["label_designs"] as? [String: Any] ?? [:] { if let d = design(value) { designs[name] = d } }
        feedAdjMm = json["label_feed_adj"] as? Double
        realign = json["label_realign"] as? Bool
    }
}

// MARK: - Barcodes (same modules as python-barcode)

enum Barcodes {
    typealias Code = (modules: String, text: String)

    private static let c128 = ["212222", "222122", "222221", "121223", "121322", "131222", "122213", "122312", "132212", "221213",
        "221312", "231212", "112232", "122132", "122231", "113222", "123122", "123221", "223211", "221132",
        "221231", "213212", "223112", "312131", "311222", "321122", "321221", "312212", "322112", "322211",
        "212123", "212321", "232121", "111323", "131123", "131321", "112313", "132113", "132311", "211313",
        "231113", "231311", "112133", "112331", "132131", "113123", "113321", "133121", "313121", "211331",
        "231131", "213113", "213311", "213131", "311123", "311321", "331121", "312113", "312311", "332111",
        "314111", "221411", "431111", "111224", "111422", "121124", "121421", "141122", "141221", "112214",
        "112412", "122114", "122411", "142112", "142211", "241211", "221114", "413111", "241112", "134111",
        "111242", "121142", "121241", "114212", "124112", "124211", "411212", "421112", "421211", "212141",
        "214121", "412121", "111143", "111341", "131141", "114113", "114311", "411113", "411311", "113141",
        "114131", "311141", "411131", "211412", "211214", "211232", "2331112"]

    private static func widths(_ pattern: String) -> String {
        var out = ""
        for (i, ch) in pattern.enumerated() { out += String(repeating: i % 2 == 0 ? "1" : "0", count: Int(String(ch)) ?? 0) }
        return out
    }

    private static func digitRun(_ chars: [Character], _ from: Int) -> Int {
        var n = 0
        while from + n < chars.count, chars[from + n].isASCII, chars[from + n].isNumber { n += 1 }
        return n
    }

    static func code128(_ raw: String) -> Code? {
        let chars: [Character] = raw.map { ch in
            guard let v = ch.asciiValue, v >= 32, v <= 126 else { return "?" }
            return ch
        }
        guard !chars.isEmpty else { return nil }
        var codes: [Int] = []
        var setC = false
        let lead = digitRun(chars, 0)
        if lead >= 4 || (lead == chars.count && lead % 2 == 0) { setC = true; codes.append(105) } else { codes.append(104) }
        var i = 0
        while i < chars.count {
            if setC {
                if digitRun(chars, i) >= 2 {
                    codes.append(Int(String(chars[i...i + 1]))!)
                    i += 2
                } else { codes.append(100); setC = false }
            } else {
                let run = digitRun(chars, i)
                if run >= 4 && run % 2 == 0 { codes.append(99); setC = true } else { codes.append(Int(chars[i].asciiValue!) - 32); i += 1 }
            }
        }
        var sum = codes[0]
        for k in 1..<codes.count { sum += k * codes[k] }
        codes += [sum % 103, 106]
        return (codes.map { widths(c128[$0]) }.joined(), String(chars))
    }

    private static let c39Ref = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%")
    private static let c39 = ["101000111011101", "111010001010111", "101110001010111", "111011100010101", "101000111010111",
        "111010001110101", "101110001110101", "101000101110111", "111010001011101", "101110001011101",
        "111010100010111", "101110100010111", "111011101000101", "101011100010111", "111010111000101",
        "101110111000101", "101010001110111", "111010100011101", "101110100011101", "101011100011101",
        "111010101000111", "101110101000111", "111011101010001", "101011101000111", "111010111010001",
        "101110111010001", "101010111000111", "111010101110001", "101110101110001", "101011101110001",
        "111000101010111", "100011101010111", "111000111010101", "100010111010111", "111000101110101",
        "100011101110101", "100010101110111", "111000101011101", "100011101011101", "100010001000101",
        "100010001010001", "100010100010001", "101000100010001"]

    static func code39(_ raw: String) -> Code? {
        let text = raw.uppercased()
        guard !text.isEmpty else { return nil }
        var parts = ["100010111011101"]
        for ch in text {
            guard let i = c39Ref.firstIndex(of: ch) else { return nil }
            parts.append(c39[i])
        }
        parts.append("100010111011101")
        return (parts.joined(separator: "0"), text)
    }

    private static let eanL = ["0001101", "0011001", "0010011", "0111101", "0100011", "0110001", "0101111", "0111011", "0110111", "0001011"]
    private static let eanG = ["0100111", "0110011", "0011011", "0100001", "0011101", "0111001", "0000101", "0010001", "0001001", "0010111"]
    private static let eanR = ["1110010", "1100110", "1101100", "1000010", "1011100", "1001110", "1010000", "1000100", "1001000", "1110100"]
    private static let eanParity = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG", "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"]

    private static func check(_ digits: [Int]) -> Int {
        var sum = 0
        for (i, d) in digits.reversed().enumerated() { sum += d * (i % 2 == 0 ? 3 : 1) }
        return (10 - sum % 10) % 10
    }

    static func ean13(_ raw: String) -> Code? {
        let d = raw.compactMap { $0.wholeNumberValue }
        guard d.count == 12 || d.count == 13 else { return nil }
        let body = Array(d.prefix(12))
        let full = body + [check(body)]
        let parity = Array(eanParity[full[0]])
        var m = "101"
        for i in 1...6 { m += (parity[i - 1] == "L" ? eanL : eanG)[full[i]] }
        m += "01010"
        for i in 7...12 { m += eanR[full[i]] }
        return (m + "101", full.map(String.init).joined())
    }

    static func upcA(_ raw: String) -> Code? {
        let d = raw.compactMap { $0.wholeNumberValue }
        guard d.count == 11 || d.count == 12 else { return nil }
        let body = Array(d.prefix(11))
        let full = body + [check(body)]
        var m = "101"
        for i in 0..<6 { m += eanL[full[i]] }
        m += "01010"
        for i in 6..<12 { m += eanR[full[i]] }
        return (m + "101", full.map(String.init).joined())
    }

    private static let itfCodes = ["NNWWN", "WNNNW", "NWNNW", "WWNNN", "NNWNW", "WNWNN", "NWWNN", "NNNWW", "WNNWN", "NWNWN"].map(Array.init)

    static func itf(_ raw: String) -> Code? {
        var d = raw.compactMap { $0.wholeNumberValue }
        guard !d.isEmpty else { return nil }
        if d.count % 2 == 1 { d.insert(0, at: 0) }
        var data = "NnNn"
        for i in stride(from: 0, to: d.count, by: 2) {
            for j in 0..<5 { data += String(itfCodes[d[i]][j]) + String(itfCodes[d[i + 1]][j]).lowercased() }
        }
        data += "WnN"
        let map: [Character: String] = ["W": "11111", "w": "00000", "N": "11", "n": "00"]
        return (data.map { map[$0]! }.joined(), d.map(String.init).joined())
    }

    static func encode(_ format: String, _ data: String) -> Code? {
        switch format {
        case "CODE39": code39(data)
        case "EAN13": ean13(data)
        case "UPC": upcA(data)
        case "ITF": itf(data)
        default: code128(data)
        }
    }
}

// MARK: - Rendering

struct RenderedLabel {
    var width: Int
    var height: Int
    var bits: [UInt8] // height × width, 1 = black dot
    var boxes: [String: CGRect]

    /// Black dots on white, for the screen.
    func image() -> CGImage? {
        let pixels = Data(bits.map { $0 == 1 ? UInt8(25) : UInt8(255) })
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

enum LabelRenderer {
    private static func fontName(_ family: String?, bold: Bool) -> String {
        let n = (family ?? "").lowercased()
        if n.contains("black") || n.contains("heavy") { return "Arial-Black" }
        if n.contains("comic") || n.contains("cursive") || n.contains("fun") { return bold ? "ChalkboardSE-Bold" : "ChalkboardSE-Regular" }
        if n.contains("mono") { return bold ? "Menlo-Bold" : "Menlo-Regular" }
        if n.hasPrefix("serif") { return bold ? "Times-Bold" : "Times-Roman" }
        return bold ? "Helvetica-Bold" : "Helvetica"
    }

    private static func line(_ text: String, font: CTFont) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                         NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func decodeImage(_ src: String?) -> CGImage? {
        guard let src, !src.isEmpty else { return nil }
        let base64 = src.hasPrefix("data:") ? String(src.split(separator: ",", maxSplits: 1).last ?? "") : src
        guard let data = Data(base64Encoded: base64), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// QR modules (true = dark) with error correction M, like the Card Identifier.
    static func qrMatrix(_ text: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, let cg = CIContext(options: nil).createCGImage(output, from: output.extent) else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 255, count: w * h)
        let drawn = px.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] < 128 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
        guard maxX >= minX else { return nil }
        return (minY...maxY).map { y in (minX...maxX).map { x in px[y * w + x] < 128 } }
    }

    static func render(_ design: LabelDesign, fields: LabelFields?) -> RenderedLabel {
        let W = LabelSpec.lengthDots(design)
        let H = LabelSpec.headDots
        var pixels = [UInt8](repeating: 255, count: W * H)
        var boxes: [String: CGRect] = [:]
        pixels.withUnsafeMutableBytes { buffer in
            guard let g = CGContext(data: buffer.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            g.setFillColor(gray: 0, alpha: 1)
            g.setShouldAntialias(true)
            // Design coordinates have y going down; flip a rectangle into Core Graphics' y-up space.
            func fill(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { g.fill(CGRect(x: x, y: Double(H) - y - h, width: w, height: h)) }
            for it in design.items {
                switch it.type {
                case .text:
                    let lines = fillPlaceholders(it.text ?? "", fields).components(separatedBy: "\n")
                    var size = it.size ?? 32
                    var font = CTFontCreateWithName(fontName(it.font, bold: it.bold ?? false) as CFString, CGFloat(size), nil)
                    var widest = 0.0
                    var lh = 0.0
                    while true {
                        font = CTFontCreateWithName(fontName(it.font, bold: it.bold ?? false) as CFString, CGFloat(max(4, size.rounded())), nil)
                        lh = size * 1.05
                        widest = lines.map { Double(CTLineGetTypographicBounds(line($0, font: font), nil, nil, nil)) }.max() ?? 0
                        if it.fit != true || size <= 6 { break }
                        if widest <= Double(W - 8) && lh * Double(lines.count) <= Double(H - 2) { break }
                        size -= 1
                    }
                    let total = lh * Double(lines.count)
                    let ascent = Double(CTFontGetAscent(font)), descent = Double(CTFontGetDescent(font))
                    for (i, text) in lines.enumerated() {
                        let l = line(text, font: font)
                        let width = Double(CTLineGetTypographicBounds(l, nil, nil, nil))
                        let left = it.align == "left" ? it.x : it.align == "right" ? it.x - width : it.x - width / 2
                        let middle = it.y - total / 2 + lh * (Double(i) + 0.5)
                        let baseline = middle + (ascent - descent) / 2
                        g.textPosition = CGPoint(x: left, y: Double(H) - baseline)
                        CTLineDraw(l, g)
                    }
                    let left = it.align == "left" ? it.x : it.align == "right" ? it.x - widest : it.x - widest / 2
                    boxes[it.id] = CGRect(x: left, y: it.y - total / 2, width: max(widest, 6), height: total)
                case .qr:
                    guard let matrix = qrMatrix(fillPlaceholders(it.data ?? " ", fields)) else { continue }
                    let n = matrix.count
                    let m = max(1, Int((it.size ?? 88)) / n)
                    for (r, row) in matrix.enumerated() { for (c, dark) in row.enumerated() where dark { fill(it.x + Double(c * m), it.y + Double(r * m), Double(m), Double(m)) } }
                    boxes[it.id] = CGRect(x: it.x, y: it.y, width: Double(n * m), height: Double(n * m))
                case .barcode:
                    guard let code = Barcodes.encode(it.format ?? "CODE128", fillPlaceholders(it.data ?? "0", fields)) else {
                        let l = line("Invalid barcode data", font: CTFontCreateWithName("Helvetica" as CFString, 12, nil))
                        g.textPosition = CGPoint(x: it.x, y: Double(H) - it.y - 20)
                        CTLineDraw(l, g)
                        boxes[it.id] = CGRect(x: it.x, y: it.y, width: 120, height: 20)
                        continue
                    }
                    let mw = max(1, Int(it.module ?? 1))
                    let bh = Double(Int(it.height ?? 60))
                    for (i, bit) in code.modules.enumerated() where bit == "1" { fill(it.x + Double(i * mw), it.y, Double(mw), bh) }
                    let w = Double(code.modules.count * mw)
                    var h = bh
                    if it.showText != false {
                        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 14, nil)
                        let l = line(code.text, font: font)
                        let tw = Double(CTLineGetTypographicBounds(l, nil, nil, nil))
                        g.textPosition = CGPoint(x: it.x + w / 2 - tw / 2, y: Double(H) - (it.y + bh + 1 + Double(CTFontGetAscent(font))))
                        CTLineDraw(l, g)
                        h += 16
                    }
                    boxes[it.id] = CGRect(x: it.x, y: it.y, width: w, height: h)
                case .image:
                    let w = Double(Int(it.w ?? 88))
                    guard let pic = decodeImage(it.src), pic.width > 0 else {
                        g.setStrokeColor(gray: 0, alpha: 1)
                        g.stroke(CGRect(x: it.x + 0.5, y: Double(H) - it.y - w - 0.5, width: w, height: w))
                        boxes[it.id] = CGRect(x: it.x, y: it.y, width: w, height: w)
                        continue
                    }
                    let h = max(1, (w * Double(pic.height) / Double(pic.width)).rounded())
                    g.interpolationQuality = .high
                    g.draw(pic, in: CGRect(x: it.x.rounded(.down), y: Double(H) - it.y.rounded(.down) - h, width: w, height: h))
                    boxes[it.id] = CGRect(x: it.x, y: it.y, width: w, height: h)
                case .box:
                    let w = it.w ?? 40, h = it.h ?? 20, t = max(1, (it.thick ?? 2).rounded(.down))
                    if it.fill == true { fill(it.x, it.y, w, h) } else {
                        fill(it.x, it.y, w, t); fill(it.x, it.y + h - t, w, t); fill(it.x, it.y, t, h); fill(it.x + w - t, it.y, t, h)
                    }
                    boxes[it.id] = CGRect(x: it.x, y: it.y, width: w, height: h)
                }
            }
            if design.border { fill(0, 0, Double(W), 3); fill(0, Double(H - 3), Double(W), 3); fill(0, 0, 3, Double(H)); fill(Double(W - 3), 0, 3, Double(H)) }
        }
        var bits = toBits(pixels.map(Double.init), width: W, height: H, dither: design.dither)
        if design.invert { bits = bits.map { $0 ^ 1 } }
        return RenderedLabel(width: W, height: H, bits: bits, boxes: boxes)
    }

    /// Floyd–Steinberg to 1 bit, like PIL's convert("1").
    static func toBits(_ grey: [Double], width W: Int, height H: Int, dither: Bool) -> [UInt8] {
        var bits = [UInt8](repeating: 0, count: W * H)
        guard dither else {
            for i in 0..<(W * H) { bits[i] = grey[i] >= 128 ? 0 : 1 }
            return bits
        }
        var e = grey
        for y in 0..<H {
            for x in 0..<W {
                let i = y * W + x
                let value = e[i] >= 128 ? 255.0 : 0
                bits[i] = value > 0 ? 0 : 1
                let err = e[i] - value
                if x + 1 < W { e[i + 1] += err * 7 / 16 }
                if y + 1 < H {
                    if x > 0 { e[i + W - 1] += err * 3 / 16 }
                    e[i + W] += err * 5 / 16
                    if x + 1 < W { e[i + W + 1] += err / 16 }
                }
            }
        }
        return bits
    }

    /// GS v 0 raster: rows run along the tape, 96 dots across. Same bytes as labels.py build_raster.
    static func raster(_ r: RenderedLabel, flip: Bool, tailRows: Int = LabelSpec.tailRows) -> Data {
        let W = r.width
        let bpr = LabelSpec.headDots / 8
        let rows = W + max(0, tailRows)
        var out = [UInt8](repeating: 0, count: 8 + rows * bpr)
        out[0] = 0x1D; out[1] = 0x76; out[2] = 0x30; out[3] = 0; out[4] = UInt8(bpr); out[5] = 0
        out[6] = UInt8(rows & 255); out[7] = UInt8(rows >> 8)
        for row in 0..<W {
            for c in 0..<LabelSpec.headDots {
                let x = flip ? W - 1 - row : row
                let y = flip ? c : LabelSpec.headDots - 1 - c
                if r.bits[y * W + x] == 1 { out[8 + row * bpr + (c >> 3)] |= UInt8(0x80 >> (c & 7)) }
            }
        }
        return Data(out)
    }
}

// MARK: - Printer protocol

/// How bytes reach the printer: Bluetooth LE (iPhone, Mac) or a serial port (Mac).
protocol LabelTransport: AnyObject {
    var name: String { get }
    func write(_ data: Data) async throws
    func close()
    var onReceive: ((String) -> Void)? { get set }
}

@MainActor
final class LabelPrinter {
    let transport: LabelTransport
    private var rx = ""
    var log: (String) -> Void = { _ in }
    var info: (String) -> Void = { _ in }

    init(transport: LabelTransport) {
        self.transport = transport
        transport.onReceive = { [weak self] text in Task { @MainActor in self?.received(text) } }
    }

    private func received(_ text: String) {
        rx += text
        if rx.count > 20000 { rx = String(rx.suffix(5000)) }
        let clean = text.filter { ($0.asciiValue ?? 32) >= 32 }
        if !clean.isEmpty { log("Printer: \(clean)") }
        if let range = rx.range(of: #"HV=([^,]+),SV=([^,]+),VOLT=(\d+)mv,DPI=(\d+)"#, options: .regularExpression) {
            let parts = rx[range].split(separator: ",")
            let volts = Double(parts[2].replacingOccurrences(of: "VOLT=", with: "").replacingOccurrences(of: "mv", with: "")) ?? 0
            info(String(format: "Battery %.2f V · firmware %@", volts / 1000, String(parts[1].dropFirst(3))))
        }
        if text.contains("err:\u{02}") { log("⚠ Printer says: out of paper / labels") }
        if text.contains("err:\u{04}") { log("⚠ Printer says: low battery") }
        if text.contains("err:\u{10}") { log("⚠ Printer says: overheated") }
    }

    private func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

    func send(_ data: Data) async throws {
        var at = 0
        while at < data.count {
            let end = min(at + 500, data.count)
            try await transport.write(data.subdata(in: at..<end))
            at = end
            await pause(8)
        }
    }

    private func waitFor(_ pattern: String, seconds: Double) async {
        let start = rx.count
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if String(rx.dropFirst(min(start, rx.count))).range(of: pattern, options: .regularExpression) != nil { return }
            await pause(100)
        }
    }

    func hello() async throws { try await send(Data([0x1E, 0x47, 0x03])) }

    func print(_ r: RenderedLabel, design: LabelDesign, first: Bool, prefeed: Bool, realign: Bool, feedAdjMm: Double) async throws {
        let paper = UInt8(Int(design.paper, radix: 16) ?? 0)
        let density = UInt8(max(1, min(15, design.density)))
        let tail = LabelSpec.tailRows + Int((feedAdjMm * LabelSpec.dotsPerMM).rounded())
        let gapMode = realign && paper == 0
        try await send(Data([0x1B, 0x40])); await pause(150)
        if first && prefeed { try await send(Data([0x0A, 0x0A, 0x0A, 0x0A])); await pause(150) }
        try await send(Data([0x1D, 0x49, 0xF0, density])); await pause(150)
        try await send(Data([0xE7, 0xBA, 0xB8, 0xE5, 0x9E, paper])); await pause(150)
        let estimate = 2 + design.lenMm * 0.05 + (first ? 0.8 : 0)
        let raster = LabelRenderer.raster(r, flip: design.flip, tailRows: tail)
        if gapMode {
            try await send(raster)
            await waitFor("LABELOK|OK", seconds: estimate)
            try await send(Data([0xE7, 0xBA, 0xB8, 0xE5, 0x9E, paper])); await pause(100)
            try await send(Data("LABELV1".utf8))
            await waitFor("LABELOK|OK", seconds: 2.5)
        } else {
            try await send(raster + Data([0x0A, 0x0A, 0x0A, 0x0A]))
            await waitFor("LABELOK|OK", seconds: estimate)
        }
    }

    func feed() async throws { try await send(Data([0x1B, 0x40, 0x0A, 0x0A, 0x0A, 0x0A])) }

    func calibrate(paper: String) async throws {
        try await send(Data([0xE7, 0xBA, 0xB8, 0xE5, 0x9E, UInt8(Int(paper, radix: 16) ?? 0)]))
        await pause(100)
        try await send(Data("LABELV1".utf8))
    }

    /// Checks the Swift label code against the Card Identifier (barcodes and raster bytes).
    nonisolated static func selfCheck() -> String? {
        guard Barcodes.encode("EAN13", "930012345678")?.modules == "10101111010100111010011100110010011011011110101010101110010011101010000100010010010001010000101" else { return "EAN-13 barcode differs" }
        guard let c = Barcodes.encode("CODE128", "12345678"), c.modules.hasPrefix("11010011100") else { return "Code 128 barcode differs" }
        var r = RenderedLabel(width: 20, height: 96, bits: [UInt8](repeating: 0, count: 20 * 96), boxes: [:])
        r.bits[0] = 1 // top-left design dot → printed row 0, dot 95
        let raster = [UInt8](LabelRenderer.raster(r, flip: false, tailRows: 17))
        guard raster.count == 8 + 37 * 12, raster[6] == 37, raster[8 + 11] == 0x01 else { return "Label raster differs from labels.py" }
        return nil
    }
}
