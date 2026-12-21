import CoreGraphics
import Foundation

// Card fingerprint "EF1": the same steps as card-index/fingerprint.py (and the Windows app), so a card
// seen here can be compared with the shared index. Input is RGB bytes, 3 per pixel, rows top to bottom.

struct RGBImage: Sendable {
    var width: Int
    var height: Int
    var data: [UInt8]

    /// Draws a CGImage into RGB bytes (on white, so transparent edges don't turn black).
    init?(_ image: CGImage, width: Int? = nil, height: Int? = nil) {
        let w = width ?? image.width
        let h = height ?? image.height
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        self.width = w
        self.height = h
        self.data = rgb
    }

    init(width: Int, height: Int, data: [UInt8]) {
        self.width = width
        self.height = height
        self.data = data
    }

    var rotated180: RGBImage {
        let n = width * height
        var out = [UInt8](repeating: 0, count: data.count)
        for i in 0..<n {
            let j = n - 1 - i
            out[j * 3] = data[i * 3]
            out[j * 3 + 1] = data[i * 3 + 1]
            out[j * 3 + 2] = data[i * 3 + 2]
        }
        return RGBImage(width: width, height: height, data: out)
    }

    func cgImage() -> CGImage? {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = data[i * 3]
            rgba[i * 4 + 1] = data[i * 3 + 1]
            rgba[i * 4 + 2] = data[i * 3 + 2]
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

enum CardFingerprint {
    static let width = 160
    static let height = 224
    static let border = 4
    static let art = (top: 22, bottom: 112, left: 12, right: 147)
    static let bytes = 240

    private struct Weights {
        var start: Int
        var values: [Double]
    }

    private static func weights(_ src: Int, _ dst: Int) -> [Weights] {
        let scale = Double(src) / Double(dst)
        return (0..<dst).map { i in
            let a = Double(i) * scale
            let b = Double(i + 1) * scale
            let j0 = Int(a.rounded(.down))
            let j1 = min(Int(b.rounded(.up)), src)
            var values: [Double] = []
            for j in j0..<max(j0, j1) {
                let overlap = min(b, Double(j + 1)) - max(a, Double(j))
                values.append(overlap > 0 ? overlap / scale : 0)
            }
            return Weights(start: j0, values: values)
        }
    }

    /// Exact fractional box filter: rows first, then columns (same order as wy @ img @ wx.T).
    static func areaResize(_ src: [Double], width w: Int, height h: Int, channels c: Int, to outW: Int, _ outH: Int) -> [Double] {
        let wy = weights(h, outH)
        let wx = weights(w, outW)
        var rows = [Double](repeating: 0, count: outH * w * c)
        for i in 0..<outH {
            let entry = wy[i]
            for (k, weight) in entry.values.enumerated() where weight != 0 {
                let srcRow = (entry.start + k) * w * c
                let dstRow = i * w * c
                for x in 0..<(w * c) { rows[dstRow + x] += weight * src[srcRow + x] }
            }
        }
        var out = [Double](repeating: 0, count: outH * outW * c)
        for i in 0..<outH {
            for j in 0..<outW {
                let entry = wx[j]
                for ch in 0..<c {
                    var sum = 0.0
                    for (k, weight) in entry.values.enumerated() { sum += weight * rows[(i * w + entry.start + k) * c + ch] }
                    out[(i * outW + j) * c + ch] = sum
                }
            }
        }
        return out
    }

    private static func round255(_ v: Double) -> UInt8 {
        let r = (v + 0.5).rounded(.down)
        return UInt8(max(0, min(255, r)))
    }

    static func canonical(_ image: RGBImage) -> [UInt8] {
        let resized = areaResize(image.data.map(Double.init), width: image.width, height: image.height, channels: 3, to: width, height)
        return resized.map(round255)
    }

    private static func crop(_ rgb: [UInt8], width: Int, top: Int, bottom: Int, left: Int, right: Int) -> (data: [UInt8], w: Int, h: Int) {
        let w = right - left
        let h = bottom - top
        var out = [UInt8]()
        out.reserveCapacity(w * h * 3)
        for y in 0..<h {
            let start = ((top + y) * width + left) * 3
            out.append(contentsOf: rgb[start..<(start + w * 3)])
        }
        return (out, w, h)
    }

    private static func grey(_ rgb: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: rgb.count / 3)
        for i in 0..<out.count {
            let r: Int = 77 * Int(rgb[i * 3])
            let g: Int = 150 * Int(rgb[i * 3 + 1])
            let b: Int = 29 * Int(rgb[i * 3 + 2])
            out[i] = UInt8((r + g + b + 128) >> 8)
        }
        return out
    }

    private static func equalise(_ g: [UInt8]) -> [UInt8] {
        var hist = [Int](repeating: 0, count: 256)
        for v in g { hist[Int(v)] += 1 }
        var cdf = [Int](repeating: 0, count: 256)
        var running = 0
        for i in 0..<256 { running += hist[i]; cdf[i] = running }
        let total = cdf[255]
        guard let first = hist.firstIndex(where: { $0 > 0 }) else { return g }
        let cmin = cdf[first]
        if total == cmin { return g }
        let span = Double(total - cmin)
        let lut = cdf.map { c -> UInt8 in
            let scaled: Double = Double(c - cmin) * 255 / span
            return round255((scaled + 0.5).rounded(.down))
        }
        return g.map { lut[Int($0)] }
    }

    private static let c32: [[Double]] = (0..<32).map { u in (0..<32).map { x in cos(Double.pi * Double(2 * x + 1) * Double(u) / 64) } }

    private static func pack(_ bits: [Bool]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: bits.count / 8)
        for (i, bit) in bits.enumerated() where bit { out[i >> 3] |= UInt8(0x80 >> (i & 7)) }
        return out
    }

    private static func phash(_ g: [UInt8], _ w: Int, _ h: Int) -> [UInt8] {
        let small = areaResize(g.map(Double.init), width: w, height: h, channels: 1, to: 32, 32)
        var tmp = [Double](repeating: 0, count: 32 * 32) // tmp[y][u] = sum_x small[y][x] C[u][x]
        for y in 0..<32 {
            for u in 0..<16 {
                var s = 0.0
                for x in 0..<32 { s += small[y * 32 + x] * c32[u][x] }
                tmp[y * 32 + u] = s
            }
        }
        var block: [Double] = []
        block.reserveCapacity(256)
        for v in 0..<16 {
            for u in 0..<16 {
                var s = 0.0
                for y in 0..<32 { s += c32[v][y] * tmp[y * 32 + u] }
                block.append(s)
            }
        }
        let median = Array(block.dropFirst()).sorted()[127]
        return pack(block.map { $0 > median })
    }

    private static func dhash(_ g: [UInt8], _ w: Int, _ h: Int) -> [UInt8] {
        let small = areaResize(g.map(Double.init), width: w, height: h, channels: 1, to: 17, 16)
        var bits: [Bool] = []
        for y in 0..<16 { for x in 0..<16 { bits.append(small[y * 17 + x + 1] > small[y * 17 + x]) } }
        return pack(bits)
    }

    static func fingerprint(_ image: RGBImage) -> [UInt8] {
        let c = canonical(image)
        let inner = crop(c, width: width, top: border, bottom: height - border, left: border, right: width - border)
        let gi = equalise(grey(inner.data))
        let artCrop = crop(c, width: width, top: art.top, bottom: art.bottom, left: art.left, right: art.right)
        let ga = equalise(grey(artCrop.data))
        let colour = areaResize(inner.data.map(Double.init), width: inner.w, height: inner.h, channels: 3, to: 6, 8)
        var out = phash(gi, inner.w, inner.h)
        out += dhash(gi, inner.w, inner.h)
        out += phash(ga, artCrop.w, artCrop.h)
        out += colour.map(round255)
        return out
    }

    private static let popcount: [Int] = (0..<256).map { i in var n = 0; var v = i; while v > 0 { n += v & 1; v >>= 1 }; return n }

    /// Lower is better: same weights as the Card Identifier's matcher.
    static func score(_ fp: [UInt8], _ table: UnsafeBufferPointer<UInt8>, _ offset: Int) -> Double {
        var ph = 0, dh = 0, ah = 0
        for i in 0..<32 { ph += popcount[Int(fp[i] ^ table[offset + i])] }
        for i in 32..<64 { dh += popcount[Int(fp[i] ^ table[offset + i])] }
        for i in 64..<96 { ah += popcount[Int(fp[i] ^ table[offset + i])] }
        var col = 0.0
        for i in 96..<240 {
            let d = (Double(fp[i]) - Double(table[offset + i])) / 255
            col += d * d
        }
        let hashes: Double = Double(ph) + Double(dh) * 0.7 + Double(ah) * 1.3
        return hashes + col.squareRoot() * 60
    }

    /// Checks this Swift port against card-index/vectors.json (made by the Python reference).
    static func selfCheck(vectorsJSON: Data) -> String? {
        struct Vector: Decodable { var w: Int; var h: Int; var rgb: String; var fingerprint: String }
        guard let vectors = try? JSONDecoder().decode([Vector].self, from: vectorsJSON), !vectors.isEmpty else { return "Fingerprint vectors didn't load" }
        for (i, v) in vectors.enumerated() {
            guard let raw = Data(base64Encoded: v.rgb) else { return "Fingerprint vector \(i) is damaged" }
            let fp = fingerprint(RGBImage(width: v.w, height: v.h, data: [UInt8](raw)))
            let hex = fp.map { String(format: "%02x", $0) }.joined()
            if hex != v.fingerprint { return "Fingerprint vector \(i) differs from the Python reference" }
        }
        return nil
    }
}
