import CoreGraphics
import CoreImage
import Foundation
import Vision

// Bulk photos: finds every card in a photo of several cards, so each one can go through Photo ID.
//
// 1. Find card-shaped edges with Vision (on the photo and on a high-contrast copy).
// 2. Work out how big one card is: the median size of the edges shaped like a single card.
// 3. Drop shapes inside a card (the art box) and shapes that hold several cards (a playmat or binder page).
// 4. Split a shape only where a straight edge runs between the cards. Silver borders are faint, so the
//    light grays are stretched apart and checked again. A shape is not cut just because it is the size of several cards.
// 5. Keep card-shaped pieces from those edges. A strong CLIP match is confident. A weaker match is still kept when the
//    shape is a real card, so Japanese art and glare are not thrown out. Very low similarity is skipped.
// 6. If those cards form a grid with empty pockets, fill the pockets from the cards around them.
//    That is geometry, not a retrained detector. Confirming one of those crops remembers its photo.
// If the count is still wrong, `grid(_:rows:columns:)` splits the photo into even pockets instead.

struct FoundCard: Sendable {
    var crop: CGImage
    /// Where the card is in the photo: 0 to 1, origin at the top left, for drawing.
    var box: CGRect
}

struct CardSearch: Sendable {
    var cards: [FoundCard]
    var summary: String
}

enum CardFinder {
    // A card is 63 × 88 mm.
    static let cardRatio = 88.0 / 63.0
    static let ratioTolerance = 0.2
    // Close enough to a real card that a modest picture match is still the card, not a glare streak.
    static let tightRatio = 0.16
    // At least this close to a library card, the crop is a confident card.
    static let looksLikeCard: Float = 0.74
    // Card-shaped crops from here up to the confident line are kept. Japanese full art and holo glare
    // often sit in this band against the English library. Under this, the shape is not a card.
    static let modestCard: Float = 0.55
    // Between modestCard and this, keep the crop when the count looks short or Several mode is on.
    static let borderlineCard: Float = 0.62

    private struct Quad {
        var topLeft: CGPoint
        var topRight: CGPoint
        var bottomLeft: CGPoint
        var bottomRight: CGPoint
        var width: Double
        var height: Double
        var area: Double { width * height }
        var ratio: Double { max(width, height) / max(1, min(width, height)) }
        var bounds: CGRect {
            let xs = [topLeft.x, topRight.x, bottomLeft.x, bottomRight.x]
            let ys = [topLeft.y, topRight.y, bottomLeft.y, bottomRight.y]
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        var isSingleShape: Bool { abs(ratio - CardFinder.cardRatio) < CardFinder.ratioTolerance }

        init(topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint, bottomRight: CGPoint, imageWidth: Double, imageHeight: Double) {
            self.topLeft = topLeft
            self.topRight = topRight
            self.bottomLeft = bottomLeft
            self.bottomRight = bottomRight
            func length(_ a: CGPoint, _ b: CGPoint) -> Double {
                hypot(Double(a.x - b.x) * imageWidth, Double(a.y - b.y) * imageHeight)
            }
            width = (length(topLeft, topRight) + length(bottomLeft, bottomRight)) / 2
            height = (length(topLeft, bottomLeft) + length(topRight, bottomRight)) / 2
        }

        /// The cell in row `row` (0 is the top) and column `column` of an even rows × columns split.
        func cell(row: Int, column: Int, rows: Int, columns: Int, imageWidth: Double, imageHeight: Double) -> Quad {
            func point(_ u: Double, _ v: Double) -> CGPoint {
                let top = CGPoint(x: topLeft.x + (topRight.x - topLeft.x) * u, y: topLeft.y + (topRight.y - topLeft.y) * u)
                let bottom = CGPoint(x: bottomLeft.x + (bottomRight.x - bottomLeft.x) * u, y: bottomLeft.y + (bottomRight.y - bottomLeft.y) * u)
                return CGPoint(x: top.x + (bottom.x - top.x) * v, y: top.y + (bottom.y - top.y) * v)
            }
            let u0 = Double(column) / Double(columns), u1 = Double(column + 1) / Double(columns)
            let v0 = Double(row) / Double(rows), v1 = Double(row + 1) / Double(rows)
            return Quad(topLeft: point(u0, v0), topRight: point(u1, v0), bottomLeft: point(u0, v1), bottomRight: point(u1, v1),
                        imageWidth: imageWidth, imageHeight: imageHeight)
        }

        func inset(_ fraction: Double, imageWidth: Double, imageHeight: Double) -> Quad {
            let center = CGPoint(x: (topLeft.x + topRight.x + bottomLeft.x + bottomRight.x) / 4,
                                 y: (topLeft.y + topRight.y + bottomLeft.y + bottomRight.y) / 4)
            func pull(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x + (center.x - p.x) * fraction * 2, y: p.y + (center.y - p.y) * fraction * 2)
            }
            return Quad(topLeft: pull(topLeft), topRight: pull(topRight), bottomLeft: pull(bottomLeft), bottomRight: pull(bottomRight),
                        imageWidth: imageWidth, imageHeight: imageHeight)
        }

        /// The piece from `u0`…`u1` across and `v0`…`v1` down. Values outside 0…1 grow past the detected edge.
        func slice(u0: Double, u1: Double, v0: Double, v1: Double, imageWidth: Double, imageHeight: Double) -> Quad {
            func point(_ u: Double, _ v: Double) -> CGPoint {
                let top = CGPoint(x: topLeft.x + (topRight.x - topLeft.x) * u, y: topLeft.y + (topRight.y - topLeft.y) * u)
                let bottom = CGPoint(x: bottomLeft.x + (bottomRight.x - bottomLeft.x) * u, y: bottomLeft.y + (bottomRight.y - bottomLeft.y) * u)
                let raw = CGPoint(x: top.x + (bottom.x - top.x) * v, y: top.y + (bottom.y - top.y) * v)
                return CGPoint(x: min(1, max(0, raw.x)), y: min(1, max(0, raw.y)))
            }
            return Quad(topLeft: point(u0, v0), topRight: point(u1, v0), bottomLeft: point(u0, v1), bottomRight: point(u1, v1),
                        imageWidth: imageWidth, imageHeight: imageHeight)
        }
    }

    // MARK: Automatic

    static func findCards(in image: CGImage, keepBorderline: Bool = false) -> CardSearch {
        let imageWidth = Double(image.width), imageHeight = Double(image.height)
        var quads = detect(image)
        if let boosted = highContrast(image) {
            quads += detect(boosted)
        }
        if let silver = silverEdges(image) {
            quads += detect(silver, confidence: 0.32, quadrature: 35)
        }
        if let plain = withoutGlare(image) {
            quads += detect(plain, confidence: 0.28, quadrature: 32)
        }
        quads = dedupe(quads.sorted { $0.area > $1.area })
        let debug = ProcessInfo.processInfo.environment["CARD_FIND_DEBUG"] == "1"
        if debug { print("detected quads \(quads.count)") }
        guard !quads.isEmpty else { return CardSearch(cards: [], summary: "No card edges were found.") }

        let singles = quads.filter(\.isSingleShape).map(\.area).sorted()
        let cardArea: Double? = singles.isEmpty ? nil : singles[singles.count / 2]

        // Containers (a mat or binder page holding several cards) and anything inside a card are dropped.
        var keep = [Bool](repeating: true, count: quads.count)
        for (outer, quad) in quads.enumerated() {
            let inside = quads.indices.filter { $0 != outer && nested(quads[$0], in: quad) }
            let cardsInside = inside.filter { index in
                guard let cardArea else { return false }
                return quads[index].area > cardArea * 0.5 && quads[index].area < cardArea * 1.5
            }
            // A 2×2 block has the same shape as one card. If real cards were found inside it, keep those.
            let shapedInside = inside.filter { quads[$0].isSingleShape }
            if shapedInside.count >= 2 || cardsInside.count >= 2 {
                keep[outer] = false
            } else {
                for index in inside { keep[index] = false }
            }
        }
        quads = quads.indices.filter { keep[$0] }.map { quads[$0] }
        if debug { print("after nested \(quads.count)") }

        var cells: [Quad] = []
        var merged = 0
        for quad in quads {
            let pieces = splitOnSeams(quad, image: image)
            let shaped = pieces.filter(\.isSingleShape)
            // A holo streak runs the full height of a card. Cutting on it leaves pieces that are not cards,
            // and those pieces used to be thrown away, so the card disappeared.
            if shaped.count >= 2 {
                merged += 1
                cells += shaped
            } else if quad.isSingleShape {
                cells.append(quad)
            } else {
                cells += shaped
            }
        }
        cells = includeSilverBorder(cells, imageWidth: imageWidth, imageHeight: imageHeight).filter(\.isSingleShape)
        let areas = cells.map(\.area).sorted()
        if let median = areas.isEmpty ? nil : areas[areas.count / 2] {
            cells = cells.filter { $0.area > median * 0.45 }
        }
        cells = dedupe(cells)
        if debug { print("card-shaped cells \(cells.count)") }

        let checked = accept(cells, in: image, keepBorderline: keepBorderline, trustShape: true)
        let filled = fillPockets(into: checked.cards, image: image)
        let extended = extendGrid(into: filled.cards, image: image, keepBorderline: keepBorderline)
        let pocketAdds = filled.added + extended.added
        var summary = "Found \(checked.cards.count) card\(checked.cards.count == 1 ? "" : "s") by their edges."
        if merged > 0 { summary += " \(merged) group\(merged == 1 ? " of touching cards was" : "s of touching cards were") split along the edge between them." }
        if checked.faint > 0 {
            if checked.faint == 1 {
                summary += " 1 shape was faint, kept because it is card-shaped."
            } else {
                summary += " \(checked.faint) shapes were faint, kept because they are card-shaped."
            }
        }
        if pocketAdds > 0 {
            if pocketAdds == 1 {
                summary += " 1 sleeve pocket had no edges and was filled in from the cards around it."
            } else {
                summary += " \(pocketAdds) sleeve pockets had no edges and were filled in from the cards around them."
            }
        }
        if checked.rejected > 0 { summary += " \(checked.rejected) shape\(checked.rejected == 1 ? " didn’t" : "s didn’t") look like a card and \(checked.rejected == 1 ? "was" : "were") skipped." }
        if checked.faint > 0 || pocketAdds > 0 {
            summary += " Confirming a card remembers its photo, so the next sleeve photo can match that artwork."
        }
        return CardSearch(cards: extended.cards, summary: summary)
    }

    // MARK: Manual grid (binder pages, or when the count is wrong)

    static func grid(_ image: CGImage, rows: Int, columns: Int) -> CardSearch {
        let imageWidth = Double(image.width), imageHeight = Double(image.height)
        let whole = Quad(topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 1, y: 1), bottomLeft: CGPoint(x: 0, y: 0), bottomRight: CGPoint(x: 1, y: 0),
                         imageWidth: imageWidth, imageHeight: imageHeight)
        var cells: [Quad] = []
        for row in 0..<rows {
            for column in 0..<columns {
                cells.append(whole.cell(row: row, column: column, rows: rows, columns: columns, imageWidth: imageWidth, imageHeight: imageHeight)
                    .inset(0.03, imageWidth: imageWidth, imageHeight: imageHeight))
            }
        }
        let checked = accept(cells, in: image, keepBorderline: true, trustShape: false)
        var summary = "Split into a \(rows) × \(columns) grid: \(checked.cards.count) card\(checked.cards.count == 1 ? "" : "s")."
        if checked.faint > 0 {
            if checked.faint == 1 {
                summary += " 1 shape was faint, kept because it is card-shaped."
            } else {
                summary += " \(checked.faint) shapes were faint, kept because they are card-shaped."
            }
        }
        if checked.rejected > 0 { summary += " \(checked.rejected) empty pocket\(checked.rejected == 1 ? " was" : "s were") skipped." }
        return CardSearch(cards: checked.cards, summary: summary)
    }

    // MARK: Steps

    private static func detect(_ image: CGImage, confidence: VNConfidence = 0.5, quadrature: Float = 25) -> [Quad] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.15
        request.maximumAspectRatio = 1
        request.minimumSize = 0.06
        request.quadratureTolerance = quadrature
        request.minimumConfidence = confidence
        request.maximumObservations = 0
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let width = Double(image.width), height = Double(image.height)
        return (request.results ?? []).map {
            Quad(topLeft: $0.topLeft, topRight: $0.topRight, bottomLeft: $0.bottomLeft, bottomRight: $0.bottomRight, imageWidth: width, imageHeight: height)
        }
        .filter { $0.area > width * height * 0.004 }
    }

    private static func highContrast(_ image: CGImage) -> CGImage? {
        guard let filter = CIFilter(name: "CIColorControls") else { return nil }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(0, forKey: kCIInputSaturationKey)
        filter.setValue(1.8, forKey: kCIInputContrastKey)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }

    /// Stretches the light grays so a silver border, and the line where two silver borders meet, can be seen.
    private static func silverEdges(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let mono = CIFilter(name: "CIPhotoEffectMono", parameters: [kCIInputImageKey: input])?.outputImage,
              let tone = CIFilter(name: "CIToneCurve", parameters: [
                  kCIInputImageKey: mono,
                  "inputPoint0": CIVector(x: 0, y: 0),
                  "inputPoint1": CIVector(x: 0.45, y: 0.2),
                  "inputPoint2": CIVector(x: 0.62, y: 0.4),
                  "inputPoint3": CIVector(x: 0.8, y: 0.9),
                  "inputPoint4": CIVector(x: 1, y: 1)
              ])?.outputImage,
              let sharp = CIFilter(name: "CIUnsharpMask", parameters: [
                  kCIInputImageKey: tone,
                  kCIInputRadiusKey: 2.4,
                  kCIInputIntensityKey: 1.3
              ])?.outputImage else { return nil }
        return CIContext().createCGImage(sharp, from: sharp.extent)
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let shared = a.intersection(b)
        guard !shared.isNull else { return 0 }
        let common = shared.width * shared.height
        return common / (a.width * a.height + b.width * b.height - common)
    }

    private static func dedupe(_ quads: [Quad]) -> [Quad] {
        var kept: [Quad] = []
        for quad in quads where !kept.contains(where: { overlap($0.bounds, quad.bounds) > 0.6 }) {
            kept.append(quad)
        }
        return kept
    }

    private static func nested(_ inner: Quad, in outer: Quad) -> Bool {
        let shared = inner.bounds.intersection(outer.bounds)
        guard !shared.isNull, inner.area < outer.area * 0.8 else { return false }
        return (shared.width * shared.height) / (inner.bounds.width * inner.bounds.height) > 0.85
    }

    /// Cuts a detected shape where a straight edge runs from one side to the other.
    /// Silver borders meet as a faint line, so the same check is repeated with the light grays stretched.
    private static func splitOnSeams(_ quad: Quad, image: CGImage, depth: Int = 0) -> [Quad] {
        guard depth < 3,
              let crop = PhotoReader.perspectiveCrop(image, topLeft: quad.topLeft, topRight: quad.topRight,
                                                     bottomLeft: quad.bottomLeft, bottomRight: quad.bottomRight) else { return [quad] }
        var cuts = seamFractions(in: crop)
        if let boosted = silverEdges(crop) {
            cuts.vertical += seamFractions(in: boosted).vertical
            cuts.horizontal += seamFractions(in: boosted).horizontal
        }
        let verticals = clusterFractions(cuts.vertical)
        let horizontals = clusterFractions(cuts.horizontal)
        guard !verticals.isEmpty || !horizontals.isEmpty else { return [quad] }
        let imageWidth = Double(image.width), imageHeight = Double(image.height)
        let us = [0] + verticals + [1]
        let vs = [0] + horizontals + [1]
        var parts: [Quad] = []
        for row in 0..<(vs.count - 1) {
            for column in 0..<(us.count - 1) {
                let piece = quad.slice(u0: us[column], u1: us[column + 1], v0: vs[row], v1: vs[row + 1], imageWidth: imageWidth, imageHeight: imageHeight)
                let thin = piece.width < quad.width * 0.28 || piece.height < quad.height * 0.28
                if !thin { parts.append(piece) }
            }
        }
        guard parts.count >= 2 else { return [quad] }
        return parts.flatMap { splitOnSeams($0, image: image, depth: depth + 1) }
    }

    /// Grows each card a little so a detector that locked onto the inner frame still includes the silver border.
    /// Growth stops halfway to the next card.
    private static func includeSilverBorder(_ quads: [Quad], imageWidth: Double, imageHeight: Double) -> [Quad] {
        let allowance = 0.08
        return quads.indices.map { index in
            let quad = quads[index]
            let bounds = quad.bounds
            var left = allowance, right = allowance, top = allowance, bottom = allowance
            for otherIndex in quads.indices where otherIndex != index {
                let other = quads[otherIndex].bounds
                let gapX = Double(other.midX - bounds.midX)
                let gapY = Double(other.midY - bounds.midY)
                if gapX > 0, abs(gapY) < Double(bounds.height) * 0.7 {
                    let room = Double(other.minX - bounds.maxX) / max(Double(bounds.width), 0.001) / 2
                    right = min(right, max(0, room))
                }
                if gapX < 0, abs(gapY) < Double(bounds.height) * 0.7 {
                    let room = Double(bounds.minX - other.maxX) / max(Double(bounds.width), 0.001) / 2
                    left = min(left, max(0, room))
                }
                if gapY > 0, abs(gapX) < Double(bounds.width) * 0.7 {
                    let room = Double(other.minY - bounds.maxY) / max(Double(bounds.height), 0.001) / 2
                    top = min(top, max(0, room))
                }
                if gapY < 0, abs(gapX) < Double(bounds.width) * 0.7 {
                    let room = Double(bounds.minY - other.maxY) / max(Double(bounds.height), 0.001) / 2
                    bottom = min(bottom, max(0, room))
                }
            }
            return quad.slice(u0: -left, u1: 1 + right, v0: -top, v1: 1 + bottom, imageWidth: imageWidth, imageHeight: imageHeight)
        }
    }

    private struct GrayMap {
        var pixels: [UInt8]
        var width: Int
        var height: Int
    }

    /// Fills in the bright holo streaks so the card border can be seen. A streak is much brighter than
    /// the card beside it. The white table is bright all the way across, so it is left alone.
    private static func withoutGlare(_ image: CGImage) -> CGImage? {
        guard let map = grayMap(image, maxSide: 900) else { return nil }
        let radius = max(4, map.width / 48)
        let step = max(1, radius / 4)
        var pixels = map.pixels
        for y in 0..<map.height {
            for x in 0..<map.width {
                let center = Int(map.pixels[y * map.width + x])
                guard center > 200 else { continue }
                var samples: [Int] = []
                var dx = -radius
                while dx <= radius {
                    let xx = min(map.width - 1, max(0, x + dx))
                    samples.append(Int(map.pixels[y * map.width + xx]))
                    dx += step
                }
                samples.sort()
                let median = samples[samples.count / 2]
                guard center > median + 40 else { continue }
                pixels[y * map.width + x] = UInt8(min(255, max(0, Int((Double(median) - 128) * 1.35 + 128))))
            }
        }
        guard let context = CGContext(
            data: &pixels, width: map.width, height: map.height, bitsPerComponent: 8, bytesPerRow: map.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        return context.makeImage()
    }

    private static func grayMap(_ image: CGImage, maxSide: Double = 420) -> GrayMap? {
        let scale = min(1, maxSide / Double(max(image.width, image.height)))
        let width = max(16, Int((Double(image.width) * scale).rounded()))
        let height = max(16, Int((Double(image.height) * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return GrayMap(pixels: pixels, width: width, height: height)
    }

    /// Fractions across the crop where an edge reaches both ends. Interior art stops before the border, so it is ignored.
    private static func seamFractions(in image: CGImage) -> (vertical: [Double], horizontal: [Double]) {
        guard let map = grayMap(image) else { return ([], []) }
        return (seams(map, vertical: true), seams(map, vertical: false))
    }

    private static func seams(_ map: GrayMap, vertical: Bool) -> [Double] {
        let span = vertical ? map.width : map.height
        let length = vertical ? map.height : map.width
        let margin = Int(Double(span) * 0.18)
        let band = max(2, Int(Double(length) * 0.12))
        guard span > margin * 2 + 4 else { return [] }
        var coverage = [Double](repeating: 0, count: span)
        var reaches = [Bool](repeating: false, count: span)
        for position in 0..<span {
            var count = 0
            var start = 0
            var end = 0
            for step in 0..<length {
                let x = vertical ? position : step
                let y = vertical ? step : position
                guard isEdge(map, x: x, y: y, vertical: vertical) else { continue }
                count += 1
                if step < band { start += 1 }
                if step >= length - band { end += 1 }
            }
            coverage[position] = Double(count) / Double(max(length, 1))
            reaches[position] = Double(start) / Double(band) >= 0.45 && Double(end) / Double(band) >= 0.45
        }
        let wing = max(3, Int(Double(span) * 0.045))
        var hits: [Double] = []
        for position in margin..<(span - margin) {
            let peak = coverage[position]
            guard peak >= 0.62, reaches[position] else { continue }
            let left = coverage[max(0, position - wing)]
            let right = coverage[min(span - 1, position + wing)]
            // A holo streak is a wide bright band. The gap between two cards is a thin line.
            guard left < peak * 0.6, right < peak * 0.6 else { continue }
            let before = coverage[max(0, position - 1)]
            let after = coverage[min(span - 1, position + 1)]
            if peak >= before && peak >= after {
                hits.append(Double(position) / Double(span))
            }
        }
        return hits
    }

    private static func isEdge(_ map: GrayMap, x: Int, y: Int, vertical: Bool) -> Bool {
        let along = vertical ? x : y
        let limit = vertical ? map.width : map.height
        guard along >= 2, along < limit - 2 else { return false }
        func luma(_ x: Int, _ y: Int) -> Int { Int(map.pixels[y * map.width + x]) }
        let center = luma(x, y)
        let before = vertical ? luma(x - 2, y) : luma(x, y - 2)
        let after = vertical ? luma(x + 2, y) : luma(x, y + 2)
        if abs(after - before) >= 12 { return true }
        return center + 8 < before && center + 8 < after
    }

    /// A thick edge becomes one cut. Two silver borders facing each other become the line between them.
    private static func clusterFractions(_ values: [Double]) -> [Double] {
        let sorted = values.sorted()
        var groups: [[Double]] = []
        for value in sorted {
            if let last = groups.last?.last, value - last < 0.03 {
                groups[groups.count - 1].append(value)
            } else {
                groups.append([value])
            }
        }
        let centers = groups.compactMap { group -> Double? in
            guard let low = group.first, let high = group.last, high - low < 0.08 else { return nil }
            return (low + high) / 2
        }
        var merged: [Double] = []
        var index = 0
        while index < centers.count {
            var end = index
            while end + 1 < centers.count, centers[end + 1] - centers[end] < 0.14 { end += 1 }
            merged.append((centers[index] + centers[end]) / 2)
            index = end + 1
        }
        return merged
    }

    /// Draws touching silver-border cards, and a yellow pair, and checks that edges — not a size guess — separate them.
    static func separationCheck() -> String? {
        if let reason = expect(count: 1, name: "one silver-border card", photo: silverSheet(columns: 1, rows: 1)) { return reason }
        if let reason = expect(count: 2, name: "two silver-border cards", photo: silverSheet(columns: 2, rows: 1)) { return reason }
        if let reason = expect(count: 4, name: "four silver-border cards", photo: silverSheet(columns: 2, rows: 2)) { return reason }
        if let reason = expect(count: 2, name: "two yellow-border cards", photo: yellowPair()) { return reason }
        if let reason = expect(count: 4, name: "four cards with a holo streak", photo: glaringSheet()) { return reason }
        return nil
    }

    private static func expect(count: Int, name: String, photo: CGImage?) -> String? {
        guard let photo else { return "Could not draw \(name)." }
        let search = findCards(in: photo)
        guard search.cards.count == count else {
            return "Expected \(count) from \(name), found \(search.cards.count). \(search.summary)"
        }
        return nil
    }

    private static func silverSheet(columns: Int, rows: Int) -> CGImage? {
        let cardW = 220
        let cardH = 308
        let width = columns * cardW + 80
        let height = rows * cardH + 80
        guard let context = bitmap(width, height) else { return nil }
        context.setFillColor(gray: 0.16, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let originX = 40.0
        let originY = 40.0
        context.setFillColor(gray: 0.78, alpha: 1)
        context.fill(CGRect(x: originX, y: originY, width: Double(columns * cardW), height: Double(rows * cardH)))
        for row in 0..<rows {
            for column in 0..<columns {
                let rect = CGRect(x: originX + Double(column * cardW), y: originY + Double(row * cardH), width: Double(cardW), height: Double(cardH))
                let interior = rect.insetBy(dx: Double(cardW) * 0.09, dy: Double(cardH) * 0.09)
                context.setFillColor(gray: 0.70, alpha: 1)
                context.fill(interior)
                context.setFillColor(gray: 0.2, alpha: 1)
                context.fill(CGRect(x: interior.minX + interior.width * 0.12, y: interior.midY, width: interior.width * 0.76, height: 4))
            }
        }
        context.setFillColor(gray: 0.28, alpha: 1)
        for column in 1..<columns {
            context.fill(CGRect(x: originX + Double(column * cardW) - 2, y: originY, width: 4, height: Double(rows * cardH)))
        }
        for row in 1..<rows {
            context.fill(CGRect(x: originX, y: originY + Double(row * cardH) - 2, width: Double(columns * cardW), height: 4))
        }
        return context.makeImage()
    }

    /// Four silver-border cards on a white table. Each has a bright streak down the art, like holo glare.
    private static func glaringSheet() -> CGImage? {
        let cardW = 200
        let cardH = 280
        let gap = 18
        let width = 2 * cardW + gap + 70
        let height = 2 * cardH + gap + 70
        guard let context = bitmap(width, height) else { return nil }
        context.setFillColor(gray: 0.96, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for row in 0..<2 {
            for column in 0..<2 {
                let rect = CGRect(
                    x: 28 + column * (cardW + gap),
                    y: 28 + row * (cardH + gap),
                    width: cardW,
                    height: cardH
                )
                context.setFillColor(gray: 0.72, alpha: 1)
                context.fill(rect)
                let interior = rect.insetBy(dx: 16, dy: 18)
                context.setFillColor(red: 0.25, green: 0.18, blue: 0.35, alpha: 1)
                context.fill(interior)
                context.setFillColor(gray: 0.98, alpha: 1)
                context.fill(CGRect(x: rect.minX + rect.width * 0.38, y: rect.minY, width: 10, height: rect.height))
            }
        }
        return context.makeImage()
    }

    private static func yellowPair() -> CGImage? {
        let cardW = 220.0
        let cardH = 308.0
        guard let context = bitmap(Int(cardW * 2 + 120), Int(cardH + 80)) else { return nil }
        context.setFillColor(gray: 0.12, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: cardW * 2 + 120, height: cardH + 80))
        for column in 0..<2 {
            let rect = CGRect(x: 30 + Double(column) * (cardW + 24), y: 40, width: cardW, height: cardH)
            context.setFillColor(red: 0.93, green: 0.78, blue: 0.16, alpha: 1)
            context.fill(rect)
            context.setFillColor(red: 0.15, green: 0.35, blue: 0.7, alpha: 1)
            context.fill(rect.insetBy(dx: 18, dy: 22))
        }
        return context.makeImage()
    }

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private struct ScoredCrop {
        var card: CGImage
        var box: CGRect
        var similarity: Float?
        var tight: Bool
        var cardShaped: Bool
    }

    /// `similarity` is nil when the picture library could not judge the crop, which keeps the old behaviour of trusting the shape.
    /// Card-shaped edges are kept without a picture comparison when `trustShape` is set.
    private static func score(_ cells: [Quad], in image: CGImage, trustShape: Bool) -> [ScoredCrop] {
        var scored: [ScoredCrop] = []
        for cell in cells {
            guard let corrected = PhotoReader.perspectiveCrop(image, topLeft: cell.topLeft, topRight: cell.topRight,
                                                              bottomLeft: cell.bottomLeft, bottomRight: cell.bottomRight),
                  let card = PhotoReader.portrait(corrected) else { continue }
            let bounds = cell.bounds
            let box = CGRect(x: bounds.minX, y: 1 - bounds.maxY, width: bounds.width, height: bounds.height)
            let gap = abs(cell.ratio - cardRatio)
            let cardShaped = gap < ratioTolerance
            var similarity: Float?
            if !(trustShape && cardShaped), let index = CardIndex.shared, let vector = index.embed(card) {
                similarity = index.similarities(to: vector).max() ?? 0
            }
            scored.append(ScoredCrop(card: card, box: box, similarity: similarity, tight: gap < tightRatio, cardShaped: cardShaped))
        }
        return scored
    }

    private static func accept(_ cells: [Quad], in image: CGImage, keepBorderline: Bool, trustShape: Bool) -> (cards: [FoundCard], faint: Int, rejected: Int) {
        let scored = score(cells, in: image, trustShape: trustShape)
        func keptAlways(_ crop: ScoredCrop) -> Bool {
            if trustShape && crop.cardShaped { return true }
            guard let similarity = crop.similarity else { return true }
            if similarity >= looksLikeCard { return true }
            if similarity < modestCard { return false }
            if similarity >= borderlineCard && crop.cardShaped { return true }
            return crop.tight
        }
        let always = scored.filter(keptAlways)
        let short = keepBorderline || !missingPockets(in: always.map(\.box)).isEmpty
        var cards: [FoundCard] = []
        var faint = 0
        var rejected = 0
        for crop in scored {
            let similarity = crop.similarity
            let confident = similarity == nil || similarity! >= looksLikeCard
            let modestShape = similarity != nil && similarity! >= borderlineCard && similarity! < looksLikeCard && crop.cardShaped
            let tightModest = similarity != nil && similarity! >= modestCard && similarity! < looksLikeCard && crop.tight
            let borderline = similarity != nil && similarity! >= modestCard && similarity! < borderlineCard && crop.cardShaped && !crop.tight
            if confident {
                cards.append(FoundCard(crop: crop.card, box: crop.box))
            } else if modestShape || tightModest {
                cards.append(FoundCard(crop: crop.card, box: crop.box))
                faint += 1
            } else if borderline && short {
                cards.append(FoundCard(crop: crop.card, box: crop.box))
                faint += 1
            } else {
                rejected += 1
            }
        }
        return (ordered(cards), faint, rejected)
    }

    /// Empty grid pockets whose row and column are already set by cards that were found.
    /// A pocket needs two neighbouring cards, so a ragged layout does not grow a new row by itself.
    private static func missingPockets(in boxes: [CGRect]) -> [CGRect] {
        guard boxes.count >= 3 else { return [] }
        let widths = boxes.map { Double($0.width) }.sorted()
        let heights = boxes.map { Double($0.height) }.sorted()
        let medianW = widths[widths.count / 2]
        let medianH = heights[heights.count / 2]
        guard medianW > 0.03, medianH > 0.03 else { return [] }
        let colTol = medianW * 0.45
        let rowTol = medianH * 0.45
        let columns = insertPitchGaps(cluster(boxes.map { Double($0.midX) }, tolerance: colTol), minimumPitch: medianW * 0.75)
        let rows = insertPitchGaps(cluster(boxes.map { Double($0.midY) }, tolerance: rowTol), minimumPitch: medianH * 0.75)
        guard columns.count >= 2, rows.count * columns.count <= 30 else { return [] }

        func slot(_ value: CGFloat, in centers: [Double], tolerance: Double) -> Int? {
            let value = Double(value)
            guard let index = centers.indices.min(by: { abs(centers[$0] - value) < abs(centers[$1] - value) }) else { return nil }
            return abs(centers[index] - value) <= tolerance ? index : nil
        }
        func key(_ row: Int, _ column: Int) -> Int { row * 100 + column }
        var occupied = Set<Int>()
        for box in boxes {
            guard let row = slot(box.midY, in: rows, tolerance: rowTol),
                  let column = slot(box.midX, in: columns, tolerance: colTol) else { continue }
            occupied.insert(key(row, column))
        }
        var missing: [CGRect] = []
        let page = CGRect(x: 0, y: 0, width: 1, height: 1)
        for row in rows.indices {
            for column in columns.indices {
                if occupied.contains(key(row, column)) { continue }
                let neighbours = [(row - 1, column), (row + 1, column), (row, column - 1), (row, column + 1)]
                    .filter { r, c in rows.indices.contains(r) && columns.indices.contains(c) && occupied.contains(key(r, c)) }
                    .count
                guard neighbours >= 2 else { continue }
                let box = CGRect(x: columns[column] - medianW / 2, y: rows[row] - medianH / 2, width: medianW, height: medianH)
                    .intersection(page)
                guard box.width > 0.02, box.height > 0.02 else { continue }
                if boxes.contains(where: { overlap($0, box) > 0.35 }) { continue }
                missing.append(box)
            }
        }
        return missing
    }

    private static func fillPockets(into cards: [FoundCard], image: CGImage) -> (cards: [FoundCard], added: Int) {
        let missing = missingPockets(in: cards.map(\.box))
        guard !missing.isEmpty else { return (cards, 0) }
        var added: [FoundCard] = []
        for box in missing {
            guard let crop = cropNormalized(box, from: image), let portrait = PhotoReader.portrait(crop) else { continue }
            if let index = CardIndex.shared, let vector = index.embed(portrait) {
                let best = index.similarities(to: vector).max() ?? 0
                if best < modestCard { continue }
            }
            added.append(FoundCard(crop: portrait, box: box))
            if added.count >= cards.count { break }
        }
        return (ordered(cards + added), added.count)
    }

    /// Grows a partial grid by one card at a time. Used when sleeve edges were missed, so a page that
    /// only yielded a couple of outlines can still pick up the cards beside and below them.
    /// A step is kept only when the crop still looks like a card, and growth stops at the photo edge.
    private static func extendGrid(into cards: [FoundCard], image: CGImage, keepBorderline: Bool) -> (cards: [FoundCard], added: Int) {
        guard cards.count >= 2 else { return (cards, 0) }
        let widths = cards.map { Double($0.box.width) }.sorted()
        let heights = cards.map { Double($0.box.height) }.sorted()
        let medianW = widths[widths.count / 2]
        let medianH = heights[heights.count / 2]
        guard medianW > 0.03, medianH > 0.03 else { return (cards, 0) }

        let rowTol = medianH * 0.45
        let columns = cluster(cards.map { Double($0.box.midX) }, tolerance: medianW * 0.45)
        let rows = cluster(cards.map { Double($0.box.midY) }, tolerance: rowTol)
        let pitchX = measuredPitch(columns, fallback: medianW * 1.08)
        let pitchY = measuredPitch(rows, fallback: medianH * (pitchX / max(medianW, 0.01)))
        guard pitchX > medianW * 0.75, pitchY > medianH * 0.75, pitchX < medianW * 1.8, pitchY < medianH * 1.8 else { return (cards, 0) }

        // Only grow when the page looks short, or the user asked for several cards.
        let roomForAnother = pitchX * Double(columns.count + 1) < 1.15 || pitchY * Double(rows.count + 1) < 1.15
        guard keepBorderline || roomForAnother || cards.count < rows.count * columns.count else { return (cards, 0) }

        var accepted = cards
        var rejected: [CGRect] = []
        var added: [FoundCard] = []
        let limit = max(8, cards.count * 3)
        var grew = true
        while grew && accepted.count < limit && added.count < 12 {
            grew = false
            guard let step = nextPocket(around: accepted, skipping: rejected, pitchX: pitchX, pitchY: pitchY, width: medianW, height: medianH) else { break }
            for box in step {
                guard let crop = cropNormalized(box, from: image), let portrait = PhotoReader.portrait(crop) else {
                    rejected.append(box)
                    continue
                }
                if let index = CardIndex.shared, let vector = index.embed(portrait) {
                    let best = index.similarities(to: vector).max() ?? 0
                    if best < modestCard {
                        rejected.append(box)
                        continue
                    }
                }
                let found = FoundCard(crop: portrait, box: box)
                accepted.append(found)
                added.append(found)
                grew = true
            }
        }
        return (ordered(accepted), added.count)
    }

    /// Card-sized spots one step away from a card we already kept, still inside the photo.
    private static func nextPocket(around cards: [FoundCard], skipping rejected: [CGRect], pitchX: Double, pitchY: Double, width: Double, height: Double) -> [CGRect]? {
        let page = CGRect(x: 0, y: 0, width: 1, height: 1)
        var candidates: [CGRect] = []
        let steps = [(pitchX, 0.0), (-pitchX, 0.0), (0.0, pitchY), (0.0, -pitchY)]
        for card in cards {
            let centerX = Double(card.box.midX)
            let centerY = Double(card.box.midY)
            for step in steps {
                let box = CGRect(x: centerX + step.0 - width / 2, y: centerY + step.1 - height / 2, width: width, height: height)
                let clipped = box.intersection(page)
                guard clipped.width > width * 0.82, clipped.height > height * 0.75 else { continue }
                if cards.contains(where: { overlap($0.box, clipped) > 0.35 }) { continue }
                if rejected.contains(where: { overlap($0, clipped) > 0.35 }) { continue }
                if candidates.contains(where: { overlap($0, clipped) > 0.35 }) { continue }
                candidates.append(clipped)
            }
        }
        return candidates.isEmpty ? nil : candidates
    }

    private static func measuredPitch(_ centers: [Double], fallback: Double) -> Double {
        let sorted = centers.sorted()
        let gaps = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.filter { $0 > 0.02 }
        guard let gap = gaps.min() else { return fallback }
        return gap
    }

    private static func cropNormalized(_ box: CGRect, from image: CGImage) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        var rect = CGRect(x: box.minX * width, y: box.minY * height, width: box.width * width, height: box.height * height).integral
        rect = rect.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard rect.width >= 20, rect.height >= 20 else { return nil }
        return image.cropping(to: rect)
    }

    private static func cluster(_ values: [Double], tolerance: Double) -> [Double] {
        var groups: [[Double]] = []
        for value in values.sorted() {
            if let last = groups.indices.last {
                let mean = groups[last].reduce(0, +) / Double(groups[last].count)
                if abs(value - mean) <= tolerance {
                    groups[last].append(value)
                    continue
                }
            }
            groups.append([value])
        }
        return groups.map { group in
            let sorted = group.sorted()
            return sorted[sorted.count / 2]
        }
    }

    /// A gap about twice the usual step is a missing row or column, not a new edge the detector found.
    private static func insertPitchGaps(_ centers: [Double], minimumPitch: Double) -> [Double] {
        let sorted = centers.sorted()
        guard sorted.count >= 2 else { return sorted }
        let gaps = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.filter { $0 >= minimumPitch * 0.8 }
        guard let typical = gaps.min() else { return sorted }
        var result: [Double] = []
        for (index, center) in sorted.enumerated() {
            if index > 0 {
                let gap = center - sorted[index - 1]
                if gap > typical * 1.65 && gap < typical * 2.55 {
                    result.append(sorted[index - 1] + gap / 2)
                }
            }
            result.append(center)
        }
        return result
    }

    private static func ordered(_ cards: [FoundCard]) -> [FoundCard] {
        let rowHeight = (cards.map(\.box.height).sorted().dropFirst(cards.count / 2).first ?? 0.1) * 0.5
        return cards.sorted { a, b in
            if abs(a.box.midY - b.box.midY) > rowHeight { return a.box.midY < b.box.midY }
            return a.box.midX < b.box.midX
        }
    }
}
