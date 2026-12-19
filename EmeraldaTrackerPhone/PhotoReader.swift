import UIKit
import CoreImage
import Foundation
import ImageIO
import Vision

// Step 1 of Photo ID: find the card in the photo, check the photo quality, and read what is printed.
// This step stays on the Mac. A later step can send the crop to the card identifier.

struct CardReading: Hashable, Sendable {
    var name = ""
    var cardType = ""
    var subtypes: [String] = []
    var hp = ""
    var setName = ""
    var setSymbol = ""
    var setCode = ""
    var number = ""
    var rarity = ""
    var regulationMark = ""
    var illustrator = ""
    var copyrightYear = ""
    var mentionsWizards = false
    var language = ""
    var stamps: [String] = []
    var finish = ""
    var attacks: [String] = []
    var abilities: [String] = []
    var rawText: [String] = []
    // For non-English cards: the English name of the Pokémon, and how it was worked out.
    var englishName = ""
    var englishNameSource = ""
    var dexNumber = ""

    var isJapanese: Bool { language == "Japanese" }
    var isForeign: Bool { !language.isEmpty && language != "English" }
    var hasFirstEdition: Bool { stamps.contains { $0.hasPrefix("1st Edition") } }

    var unclear: [String] {
        var items: [String] = []
        if name.isEmpty { items.append("Card name") }
        if cardType.isEmpty { items.append("Card type") }
        if hp.isEmpty && cardType != "Trainer" && cardType != "Energy" { items.append("HP") }
        if number.isEmpty { items.append("Collector number") }
        if setCode.isEmpty { items.append("Set code (cards before 2011 don’t print one)") }
        if rarity.isEmpty { items.append("Rarity symbol") }
        if regulationMark.isEmpty { items.append("Corner letter (only printed from 2019 on)") }
        if illustrator.isEmpty { items.append("Illustrator") }
        if copyrightYear.isEmpty { items.append("Copyright year") }
        if language.isEmpty { items.append("Language") }
        items.append("Set symbol (symbols can’t be read as text, so the set comes from the code, number, and copyright line)")
        items.append("Finish: holo, reverse holo, full art, textured, rainbow, or gold can’t be told from a flat photo. Pick the version below.")
        return items
    }
}

struct PhotoIssue: Hashable, Sendable, Identifiable {
    enum Kind: String, Sendable { case blur, glare, dark, cutOff, noEdges, small, noCard }
    var kind: Kind
    var message: String
    var id: String { kind.rawValue }
}

struct ConditionEstimate: Hashable, Sendable {
    var centering: String
    var edges: String
    var corners: String
    var surface: String
}

final class ArtPrint: @unchecked Sendable {
    let observation: VNFeaturePrintObservation
    init(_ observation: VNFeaturePrintObservation) { self.observation = observation }

    func distance(to other: ArtPrint) -> Float? {
        var value: Float = 0
        do {
            try observation.computeDistance(&value, to: other.observation)
            return value
        } catch {
            return nil
        }
    }
}

struct PhotoAnalysis: @unchecked Sendable {
    var crop: CGImage?
    var reading: CardReading
    var issues: [PhotoIssue]
    var condition: ConditionEstimate?
    var art: ArtPrint?
    var foundCard: Bool
    var metrics: [String: Double] = [:]
}

struct TextLine: Hashable, Sendable {
    var text: String
    var confidence: Float
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var midY: Double { y + height / 2 }
    var maxX: Double { x + width }
}

enum PhotoReader {
    static let cardWidth = 1000
    static let cardHeight = 1400

    // Tune photo checks here.
    static let blurLimit = 55.0
    static let glareLimit = 0.035
    static let darkLimit = 0.18
    static let stampMatch: Float = 0.55

    static func analyze(url: URL) -> PhotoAnalysis? {
        guard let image = loadImage(url) else { return nil }
        return analyze(image: image)
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2600
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func analyze(image: CGImage) -> PhotoAnalysis {
        analyze(image: image, alreadyCropped: false)
    }

    /// `alreadyCropped` is for crops cut out of a bulk photo, which are the card edge to edge.
    static func analyze(image: CGImage, alreadyCropped: Bool) -> PhotoAnalysis {
        var issues: [PhotoIssue] = []
        let located = alreadyCropped ? (crop: portrait(image), frame: CardFrame.wholeImage) : locateCard(in: image)
        switch located.frame {
        case .detected(let touchesEdge, let area):
            if touchesEdge {
                issues.append(PhotoIssue(kind: .cutOff, message: "Part of the card may be cut off at the edge of the photo. Leave a little space around it."))
            }
            if area < 0.12 {
                issues.append(PhotoIssue(kind: .small, message: "The card is small in the photo. Move closer so it fills most of the frame."))
            }
        case .wholeImage:
            break
        case .notFound:
            issues.append(PhotoIssue(kind: .noEdges, message: "The card’s edges couldn’t be found, so the whole photo was read. Put the card on a plain background with all four corners showing."))
        }

        guard var card = located.crop else {
            return PhotoAnalysis(crop: nil, reading: CardReading(), issues: issues + [noCard], condition: nil, art: nil, foundCard: false)
        }

        var lines = readText(card)
        var reading = preferSharpened(card, lines: &lines, reading: CardTextParser.parse(lines))
        if usefulFields(reading) < 2, let flipped = rotate180(card) {
            var flippedLines = readText(flipped)
            var flippedReading = preferSharpened(flipped, lines: &flippedLines, reading: CardTextParser.parse(flippedLines))
            if usefulFields(flippedReading) > usefulFields(reading) {
                card = flipped
                lines = flippedLines
                reading = flippedReading
            }
        }

        var metrics: [String: Double] = [:]
        if let pixels = Pixels(card, width: 500, height: 700) {
            let blur = pixels.sharpness()
            let glare = pixels.glareFraction()
            let brightness = pixels.meanLuminance()
            metrics = ["sharpness": blur, "glare": glare, "brightness": brightness]
            if blur < blurLimit {
                issues.append(PhotoIssue(kind: .blur, message: "The photo looks blurry. Hold the camera steady and tap to focus on the card. Small print like the number may be misread."))
            }
            if glare > glareLimit {
                issues.append(PhotoIssue(kind: .glare, message: "There’s glare or a sleeve reflection on the card. Tilt the card or move away from the light, or take it out of the sleeve."))
            }
            if brightness < darkLimit {
                issues.append(PhotoIssue(kind: .dark, message: "The photo is very dark. Try again in better light."))
            }
            let year = Int(reading.copyrightYear) ?? 0
            let oldEra = reading.mentionsWizards || year == 0 || year <= 2003
            if oldEra, !reading.hasFirstEdition, reading.cardType != "Trainer", let score = pixels.stampScore() {
                metrics["stamp"] = Double(score)
                if score >= stampMatch {
                    reading.stamps.insert("1st Edition (stamp found)", at: 0)
                }
            }
        }

        let found = usefulFields(reading) >= 1 && lines.count >= 3
        if !found {
            if case .notFound = located.frame {
                issues.removeAll { $0.kind == .blur || $0.kind == .noEdges }
            }
            issues.append(noCard)
        }
        let condition = found ? estimateCondition(card, glare: issues.contains { $0.kind == .glare }) : nil
        return PhotoAnalysis(
            crop: card,
            reading: reading,
            issues: issues,
            condition: condition,
            art: found ? artPrint(card) : nil,
            foundCard: found,
            metrics: metrics
        )
    }

    private static var noCard: PhotoIssue {
        PhotoIssue(kind: .noCard, message: "No card was found in this photo. Use one card per photo, face up, filling most of the frame.")
    }

    private static func usefulFields(_ reading: CardReading) -> Int {
        [reading.name.isEmpty, reading.number.isEmpty, reading.hp.isEmpty].filter { !$0 }.count
    }

    // MARK: Finding the card

    enum CardFrame {
        case detected(touchesEdge: Bool, area: Double)
        case wholeImage
        case notFound
    }

    static func locateCard(in image: CGImage) -> (crop: CGImage?, frame: CardFrame) {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.55
        request.maximumAspectRatio = 0.85
        request.minimumSize = 0.2
        request.quadratureTolerance = 20
        request.minimumConfidence = 0.4
        request.maximumObservations = 6
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let width = Double(image.width)
        let height = Double(image.height)
        let aspect = min(width, height) / max(width, height)

        if let best = (request.results ?? []).max(by: { area($0) < area($1) }) {
            let rectArea = area(best)
            let corners = [best.topLeft, best.topRight, best.bottomLeft, best.bottomRight]
            let touches = corners.contains { $0.x < 0.012 || $0.x > 0.988 || $0.y < 0.012 || $0.y > 0.988 }
            let wholeLike = rectArea > 0.9 && abs(aspect - 0.716) < 0.03
            if let corrected = perspectiveCrop(image, best), let card = portrait(corrected) {
                return (card, wholeLike ? .wholeImage : .detected(touchesEdge: touches, area: rectArea))
            }
        }
        if abs(aspect - 0.716) < 0.03, let card = portrait(image) {
            return (card, .wholeImage)
        }
        return (portrait(image), .notFound)
    }

    private static func area(_ rect: VNRectangleObservation) -> Double {
        let points = [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft]
        var sum = 0.0
        for index in points.indices {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            sum += Double(a.x * b.y - b.x * a.y)
        }
        return abs(sum) / 2
    }

    private static func perspectiveCrop(_ image: CGImage, _ rect: VNRectangleObservation) -> CGImage? {
        perspectiveCrop(image, topLeft: rect.topLeft, topRight: rect.topRight, bottomLeft: rect.bottomLeft, bottomRight: rect.bottomRight)
    }

    /// Corners are Vision-style: 0 to 1, origin at the bottom left.
    static func perspectiveCrop(_ image: CGImage, topLeft: CGPoint, topRight: CGPoint, bottomLeft: CGPoint, bottomRight: CGPoint) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        func vector(_ point: CGPoint) -> CIVector { CIVector(x: point.x * width, y: point.y * height) }
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(vector(topLeft), forKey: "inputTopLeft")
        filter.setValue(vector(topRight), forKey: "inputTopRight")
        filter.setValue(vector(bottomLeft), forKey: "inputBottomLeft")
        filter.setValue(vector(bottomRight), forKey: "inputBottomRight")
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }

    /// The picture above the attacks. Japanese Art Rares share this picture with the English Illustration Rare,
    /// while the attack text below it is in a different language and throws off a full-card comparison.
    static func artWindow(_ image: CGImage) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let rect = CGRect(x: width * 0.06, y: height * 0.07, width: width * 0.88, height: height * 0.52).integral
        guard rect.width > 20, rect.height > 20 else { return nil }
        return image.cropping(to: rect)
    }

    static func portrait(_ image: CGImage, width: Int = cardWidth, height: Int = cardHeight) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        if image.width > image.height {
            context.translateBy(x: CGFloat(width), y: 0)
            context.rotate(by: .pi / 2)
            context.draw(image, in: CGRect(x: 0, y: 0, width: height, height: width))
        } else {
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return context.makeImage()
    }

    private static func rotate180(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: CGFloat(image.width), y: CGFloat(image.height))
        context.rotate(by: .pi)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    // MARK: Reading text

    /// Reads the sharpened crop as well and keeps whichever version has more of name, number and HP.
    /// Empty fields are filled from the other pass so a sharper number can sit next to a name that only the original caught.
    private static func preferSharpened(_ card: CGImage, lines: inout [TextLine], reading: CardReading) -> CardReading {
        guard let sharp = optionalSharpen(card) else { return reading }
        let sharpLines = readText(sharp)
        let sharpReading = CardTextParser.parse(sharpLines)
        // Small print is taken from the sharpened pass when it read something; larger type stays on the original.
        var chosen = reading
        if !sharpReading.number.isEmpty { chosen.number = sharpReading.number }
        if !sharpReading.hp.isEmpty { chosen.hp = sharpReading.hp }
        if !sharpReading.setCode.isEmpty { chosen.setCode = sharpReading.setCode }
        if !sharpReading.rarity.isEmpty { chosen.rarity = sharpReading.rarity }
        if !sharpReading.regulationMark.isEmpty { chosen.regulationMark = sharpReading.regulationMark }
        if !sharpReading.illustrator.isEmpty { chosen.illustrator = sharpReading.illustrator }
        if !sharpReading.copyrightYear.isEmpty { chosen.copyrightYear = sharpReading.copyrightYear }
        if !sharpReading.dexNumber.isEmpty { chosen.dexNumber = sharpReading.dexNumber }
        if chosen.name.isEmpty { chosen.name = sharpReading.name }
        if chosen.cardType.isEmpty { chosen.cardType = sharpReading.cardType }
        if chosen.subtypes.isEmpty { chosen.subtypes = sharpReading.subtypes }
        if chosen.attacks.isEmpty { chosen.attacks = sharpReading.attacks }
        if chosen.abilities.isEmpty { chosen.abilities = sharpReading.abilities }
        if chosen.language.isEmpty { chosen.language = sharpReading.language }
        if sharpReading.mentionsWizards { chosen.mentionsWizards = true }
        for stamp in sharpReading.stamps where !chosen.stamps.contains(stamp) { chosen.stamps.append(stamp) }
        if usefulFields(sharpReading) > usefulFields(reading) || (reading.number.isEmpty && !sharpReading.number.isEmpty) {
            lines = sharpLines
        }
        // A card cut from a page of several is small, so the collector number and rarity often never
        // appear in the full-card read. Read the bottom of the card on its own, enlarged.
        readFooter(into: &chosen, card: sharp)
        if chosen.number.isEmpty || chosen.rarity.isEmpty {
            readFooter(into: &chosen, card: card)
        }
        PokemonNames.fillEnglishName(&chosen)
        return chosen
    }

    /// Enlarges the bottom of the card and reads the collector number and the rarity printed beside it.
    private static func readFooter(into reading: inout CardReading, card: CGImage) {
        guard reading.number.isEmpty || reading.rarity.isEmpty else { return }
        for start in [0.74, 0.56] {
            guard let strip = cropBottom(card, from: start), let large = scale(strip, factor: 2.6) else { continue }
            let source = optionalSharpen(large) ?? large
            let lines = CardTextParser.mergeRows(readText(source, minimumTextHeight: 0.01))
            guard !lines.isEmpty else { continue }
            var found = CardReading()
            CardTextParser.readFooterFields(lines, into: &found)
            if reading.number.isEmpty, !found.number.isEmpty { reading.number = found.number }
            if reading.rarity.isEmpty, !found.rarity.isEmpty { reading.rarity = found.rarity }
            if !reading.number.isEmpty, !reading.rarity.isEmpty { return }
        }
    }

    /// `start` is how far down the card the strip begins, from the top. Cropping uses a top-left origin.
    private static func cropBottom(_ image: CGImage, from start: CGFloat) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let rect = CGRect(x: 0, y: height * start, width: width, height: height * (1 - start)).integral
        guard rect.width > 40, rect.height > 24 else { return nil }
        return image.cropping(to: rect)
    }

    private static func scale(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let width = Int((CGFloat(image.width) * factor).rounded())
        let height = Int((CGFloat(image.height) * factor).rounded())
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Sharpens a copy for OCR so small print (collector numbers, HP, set codes) stays readable on a soft photo.
    /// The original crop is left alone for blur checks and artwork matching.
    static func sharpen(_ image: CGImage) -> CGImage {
        optionalSharpen(image) ?? image
    }

    private static func optionalSharpen(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let sharpened = input.applyingFilter("CIUnsharpMask", parameters: [
            kCIInputRadiusKey: 2.4,
            kCIInputIntensityKey: 0.9
        ]).applyingFilter("CISharpenLuminance", parameters: [
            kCIInputSharpnessKey: 0.45
        ])
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(sharpened, from: sharpened.extent) ?? image
    }

    static func readText(_ card: CGImage, minimumTextHeight: Float = 0.008) -> [TextLine] {
        let english = recognize(card, languages: ["en-US"], minimumTextHeight: minimumTextHeight)
        let japanese = recognize(card, languages: ["ja-JP", "en-US"], minimumTextHeight: minimumTextHeight)
        let kana = japanese.reduce(0) { $0 + CardTextParser.kanaCount($1.text) }
        return kana >= 4 ? japanese : english
    }

    private static func recognize(_ image: CGImage, languages: [String], minimumTextHeight: Float) -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages
        request.minimumTextHeight = minimumTextHeight
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return TextLine(
                text: top.string,
                confidence: top.confidence,
                x: Double(box.minX),
                y: Double(1 - box.maxY),
                width: Double(box.width),
                height: Double(box.height)
            )
        }
    }

    // MARK: Artwork

    static func artPrint(_ card: CGImage) -> ArtPrint? {
        guard let normalized = card.width == cardWidth && card.height == cardHeight ? card : portrait(card) else { return nil }
        let region = CGRect(x: 0.08 * Double(cardWidth), y: 0.11 * Double(cardHeight), width: 0.84 * Double(cardWidth), height: 0.41 * Double(cardHeight))
        guard let art = normalized.cropping(to: region.integral) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: art, options: [:]).perform([request])
        guard let observation = request.results?.first else { return nil }
        return ArtPrint(observation)
    }

    // MARK: Condition (photo estimate only)

    static func estimateCondition(_ card: CGImage, glare: Bool) -> ConditionEstimate? {
        guard let pixels = Pixels(card, width: 500, height: 700) else { return nil }
        let border = pixels.borderColor()
        let lightBorder = border.luminance > 0.7 && border.saturation < 0.15
        let centering: String
        if let widths = pixels.borderWidths() {
            let lr = Int((widths.left / (widths.left + widths.right) * 100).rounded())
            let tb = Int((widths.top / (widths.top + widths.bottom) * 100).rounded())
            centering = "Left/right about \(lr)/\(100 - lr), top/bottom about \(tb)/\(100 - tb). A tilted photo can skew this."
        } else {
            centering = "Couldn’t measure. The border may be too thin (full art) or the photo is at an angle."
        }
        let edges: String
        let corners: String
        if lightBorder {
            edges = "Silver or white border, so whitening can’t be judged from a photo."
            corners = "Silver or white border, so corner wear can’t be judged from a photo."
        } else {
            edges = describeWhite(pixels.edgeWhiteFraction(), place: "edges")
            corners = describeWhite(pixels.cornerWhiteFraction(), place: "corners")
        }
        var surface = "Scratches can’t be judged from one photo. Tilt the card under a light to check."
        if glare {
            surface += " Glare in this photo can look like whitening or hide marks."
        }
        return ConditionEstimate(centering: centering, edges: edges, corners: corners, surface: surface)
    }

    private static func describeWhite(_ fraction: Double, place: String) -> String {
        if fraction < 0.006 { return "No obvious whitening on the \(place)." }
        if fraction < 0.03 { return "A few light spots on the \(place). Could be light whitening or a reflection." }
        return "Noticeable light spots on the \(place). Could be whitening or wear, or glare in the photo."
    }
}

// MARK: Pixel helpers

struct Pixels {
    let width: Int
    let height: Int
    private var data: [UInt8]

    init?(_ image: CGImage, width: Int, height: Int) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.data = data
    }

    struct RGB {
        var r: Double
        var g: Double
        var b: Double
        var luminance: Double { 0.299 * r + 0.587 * g + 0.114 * b }
        var saturation: Double {
            let high = max(r, g, b)
            let low = min(r, g, b)
            return high <= 0.001 ? 0 : (high - low) / high
        }
        func distance(_ other: RGB) -> Double {
            let dr = r - other.r, dg = g - other.g, db = b - other.b
            return (dr * dr + dg * dg + db * db).squareRoot()
        }
    }

    func rgb(_ x: Int, _ y: Int) -> RGB {
        let index = (y * width + x) * 4
        return RGB(r: Double(data[index]) / 255, g: Double(data[index + 1]) / 255, b: Double(data[index + 2]) / 255)
    }

    func luminance(_ x: Int, _ y: Int) -> Double { rgb(x, y).luminance }

    func meanLuminance() -> Double {
        var sum = 0.0
        var count = 0
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                sum += luminance(x, y)
                count += 1
            }
        }
        return count == 0 ? 0 : sum / Double(count)
    }

    func sharpness() -> Double {
        var values: [Double] = []
        values.reserveCapacity(width * height / 4)
        for y in stride(from: 2, to: height - 2, by: 2) {
            for x in stride(from: 2, to: width - 2, by: 2) {
                let center = luminance(x, y) * 255
                let around = (luminance(x - 1, y) + luminance(x + 1, y) + luminance(x, y - 1) + luminance(x, y + 1)) * 255
                values.append(around - 4 * center)
            }
        }
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
    }

    func glareFraction() -> Double {
        let cell = 20
        var blown = 0
        var total = 0
        for top in stride(from: 0, to: height - cell + 1, by: cell) {
            for left in stride(from: 0, to: width - cell + 1, by: cell) {
                var bright = 0
                var count = 0
                for y in stride(from: top, to: top + cell, by: 2) {
                    for x in stride(from: left, to: left + cell, by: 2) {
                        let pixel = rgb(x, y)
                        if min(pixel.r, pixel.g, pixel.b) > 0.93 { bright += 1 }
                        count += 1
                    }
                }
                total += 1
                if Double(bright) / Double(count) > 0.6 { blown += 1 }
            }
        }
        return total == 0 ? 0 : Double(blown) / Double(total)
    }

    func borderColor() -> RGB {
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        let inset = Int(Double(width) * 0.02)
        for y in stride(from: height / 5, to: height * 4 / 5, by: 6) {
            for x in [inset, width - 1 - inset] {
                let pixel = rgb(x, y)
                r += pixel.r; g += pixel.g; b += pixel.b; n += 1
            }
        }
        return RGB(r: r / n, g: g / n, b: b / n)
    }

    func borderWidths() -> (left: Double, right: Double, top: Double, bottom: Double)? {
        let border = borderColor()
        func scan(_ steps: Int, _ point: (Int) -> (Int, Int)) -> Double? {
            var misses = 0
            let start = Int(Double(steps) * 0.015)
            let limit = Int(Double(steps) * 0.18)
            for step in start..<limit {
                let (x, y) = point(step)
                if rgb(x, y).distance(border) > 0.28 {
                    misses += 1
                    if misses >= 2 { return Double(step - 1) / Double(steps) }
                } else {
                    misses = 0
                }
            }
            return nil
        }
        func median(_ values: [Double]) -> Double? {
            guard values.count >= 4 else { return nil }
            let sorted = values.sorted()
            return sorted[sorted.count / 2]
        }
        let rows = stride(from: height / 5, to: height * 4 / 5, by: height / 12).map { $0 }
        let columns = stride(from: width / 5, to: width * 4 / 5, by: width / 12).map { $0 }
        guard let left = median(rows.compactMap { y in scan(width) { ($0, y) } }),
              let right = median(rows.compactMap { y in scan(width) { (width - 1 - $0, y) } }),
              let top = median(columns.compactMap { x in scan(height) { (x, $0) } }),
              let bottom = median(columns.compactMap { x in scan(height) { (x, height - 1 - $0) } }) else { return nil }
        let values = [left, right, top, bottom]
        guard values.allSatisfy({ $0 > 0.012 && $0 < 0.16 }) else { return nil }
        return (left, right, top, bottom)
    }

    private func whiteFraction(_ points: [(Int, Int)]) -> Double {
        guard !points.isEmpty else { return 0 }
        let white = points.filter { point in
            let pixel = rgb(point.0, point.1)
            return pixel.luminance > 0.86 && pixel.saturation < 0.12
        }.count
        return Double(white) / Double(points.count)
    }

    func edgeWhiteFraction() -> Double {
        var points: [(Int, Int)] = []
        let near = Int(Double(width) * 0.008)
        let far = Int(Double(width) * 0.025)
        let skipX = Int(Double(width) * 0.07)
        let skipY = Int(Double(height) * 0.07)
        for depth in near...far {
            for x in stride(from: skipX, to: width - skipX, by: 2) {
                points.append((x, depth))
                points.append((x, height - 1 - depth))
            }
            for y in stride(from: skipY, to: height - skipY, by: 2) {
                points.append((depth, y))
                points.append((width - 1 - depth, y))
            }
        }
        return whiteFraction(points)
    }

    func cornerWhiteFraction() -> Double {
        var points: [(Int, Int)] = []
        let near = Int(Double(width) * 0.03)
        let far = Int(Double(width) * 0.07)
        for dy in near...far {
            for dx in near...far {
                points.append((dx, dy))
                points.append((width - 1 - dx, dy))
                points.append((dx, height - 1 - dy))
                points.append((width - 1 - dx, height - 1 - dy))
            }
        }
        return whiteFraction(points)
    }

    func stampScore() -> Float? {
        guard let template = StampTemplate.shared else { return nil }
        let dark = (0..<(width * height)).map { index -> Float in
            luminance(index % width, index / width) < 0.35 ? 1 : 0
        }
        let x0 = 0
        let x1 = Int(Double(width) * 0.30)
        let y0 = Int(Double(height) * 0.42)
        let y1 = Int(Double(height) * 0.70)
        var best: Float = -1
        for scaled in template.scales {
            let th = scaled.height
            let tw = scaled.width
            guard y1 - th > y0, x1 - tw > x0 else { continue }
            for y in stride(from: y0, to: y1 - th, by: 1) {
                for x in stride(from: x0, to: x1 - tw, by: 1) {
                    var sum: Float = 0
                    var sumSquares: Float = 0
                    var cross: Float = 0
                    for ty in 0..<th {
                        let row = (y + ty) * width + x
                        let templateRow = ty * tw
                        for tx in 0..<tw {
                            let value = dark[row + tx]
                            sum += value
                            sumSquares += value * value
                            cross += value * scaled.centered[templateRow + tx]
                        }
                    }
                    let count = Float(th * tw)
                    let variance = sumSquares - sum * sum / count
                    guard variance > 1e-3 else { continue }
                    let score = cross / (variance.squareRoot() * scaled.norm)
                    if score > best { best = score }
                }
            }
        }
        return best < 0 ? nil : best
    }
}

private final class StampTemplate: @unchecked Sendable {
    struct Scaled {
        var width: Int
        var height: Int
        var centered: [Float]
        var norm: Float
    }

    let scales: [Scaled]

    static let shared: StampTemplate? = {
        guard let url = Bundle.main.url(forResource: "FirstEditionStamp", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let scales = [0.9, 1.0, 1.12].compactMap { factor -> Scaled? in
            let width = max(8, Int((Double(image.width) * factor).rounded()))
            let height = max(8, Int((Double(image.height) * factor).rounded()))
            guard let pixels = Pixels(image, width: width, height: height) else { return nil }
            var values: [Float] = []
            for y in 0..<height {
                for x in 0..<width {
                    values.append(pixels.luminance(x, y) < 0.5 ? 1 : 0)
                }
            }
            let mean = values.reduce(0, +) / Float(values.count)
            let centered = values.map { $0 - mean }
            let norm = centered.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm > 0 else { return nil }
            return Scaled(width: width, height: height, centered: centered, norm: norm)
        }
        return scales.isEmpty ? nil : StampTemplate(scales: scales)
    }()

    private init(scales: [Scaled]) {
        self.scales = scales
    }
}

// MARK: Turning text into card fields

enum CardTextParser {
    static func parse(_ lines: [TextLine]) -> CardReading {
        var reading = CardReading()
        let ordered = lines.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        reading.rawText = ordered.map(\.text)
        let all = ordered.map(\.text).joined(separator: "\n")

        reading.language = language(all, lines: ordered)
        let topLines = ordered.filter { $0.y < 0.2 }
        let bottomLines = ordered.filter { $0.y > 0.82 }

        readTypeLine(topLines, into: &reading)
        reading.hp = hp(in: topLines.filter { $0.y < 0.14 }) ?? ""
        reading.name = name(in: topLines, trainer: reading.cardType == "Trainer")
        for suffix in mechanicSuffixes(reading.name) where !reading.subtypes.contains(suffix) {
            reading.subtypes.append(suffix)
        }
        if reading.cardType.isEmpty, !reading.hp.isEmpty {
            reading.cardType = "Pokémon"
        }

        readNumber(bottomLines, into: &reading)
        // On a card cut out of a page, the number often sits above the bottom 18% because the crop
        // includes sleeve or gap. Search the lower half, and join pieces that were read as separate words.
        if reading.number.isEmpty || reading.rarity.isEmpty {
            let wider = mergeRows(ordered.filter { $0.y > 0.55 })
            var extra = CardReading()
            readFooterFields(wider, into: &extra)
            if reading.number.isEmpty { reading.number = extra.number }
            if reading.rarity.isEmpty { reading.rarity = extra.rarity }
        }
        readSetCode(bottomLines, into: &reading)
        reading.regulationMark = bottomLines.first {
            $0.x < 0.16 && $0.text.trimmingCharacters(in: .whitespaces).range(of: "^[A-I]$", options: .regularExpression) != nil
        }?.text.trimmingCharacters(in: .whitespaces) ?? ""
        reading.illustrator = illustrator(in: bottomLines) ?? ""
        let copyright = copyrightYear(in: bottomLines)
        reading.copyrightYear = copyright.map(String.init) ?? ""
        reading.mentionsWizards = all.range(of: "wizards", options: .caseInsensitive) != nil

        let upper = all.uppercased()
        if upper.contains("EDITION") { reading.stamps.append("1st Edition") }
        if upper.contains("PRERELEASE") { reading.stamps.append("Prerelease") }
        if upper.range(of: "\\bSTAFF\\b", options: .regularExpression) != nil { reading.stamps.append("Staff") }
        if upper.range(of: "\\bPROMO\\b", options: .regularExpression) != nil
            || ["SVP", "SWSH", "SMP", "XYP", "BWP"].contains(reading.setCode.uppercased())
            || reading.number.range(of: "^(SWSH|SVP|SM|XY|BW|DP|HGSS)\\d", options: [.regularExpression, .caseInsensitive]) != nil {
            reading.stamps.append("Promo")
        }

        readMoves(ordered.filter { $0.y > 0.42 && $0.y < 0.86 }, japanese: reading.language == "Japanese", into: &reading)
        reading.dexNumber = PokemonNames.dexNumber(in: all) ?? ""
        PokemonNames.fillEnglishName(&reading)
        return reading
    }

    static func kanaCount(_ text: String) -> Int {
        text.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) }.count
    }

    private static func language(_ text: String, lines: [TextLine]) -> String {
        if kanaCount(text) >= 4 { return "Japanese" }
        let hangul = text.unicodeScalars.filter { (0xAC00...0xD7AF).contains($0.value) }.count
        if hangul >= 4 { return "Korean" }
        let han = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        if han >= 6 { return "Chinese" }
        let codes = ["EN": "English", "DE": "German", "FR": "French", "IT": "Italian", "ES": "Spanish", "PT": "Portuguese"]
        if let match = text.range(of: "\\b[A-Z][A-Za-z0-9]{1,4}\\s+(EN|DE|FR|IT|ES|PT)\\b", options: .regularExpression) {
            let code = String(text[match].suffix(2))
            if let name = codes[code] { return name }
        }
        let lower = text.lowercased()
        let words: [(String, String)] = [
            ("schwäche", "German"), ("resistenz", "German"),
            ("faiblesse", "French"), ("retraite", "French"),
            ("debilidad", "Spanish"), ("retirada", "Spanish"),
            ("debolezza", "Italian"), ("ritirata", "Italian"),
            ("fraqueza", "Portuguese"), ("recuo", "Portuguese"),
            ("weakness", "English"), ("resistance", "English"), ("retreat", "English"), ("evolves from", "English")
        ]
        for (word, language) in words where lower.contains(word) {
            return language
        }
        return ""
    }

    private static func readTypeLine(_ lines: [TextLine], into reading: inout CardReading) {
        for line in lines {
            let text = line.text.uppercased()
            if text.contains("PUT ") || text.contains("EVOLVES") { continue }
            let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if text.contains("STAGE 2") || text.contains("STAGE2") || line.text.contains("2進化") {
                add("Stage 2", to: &reading.subtypes)
            } else if text.contains("STAGE 1") || text.contains("STAGE I") || text.contains("STAGE1") || line.text.contains("1進化") {
                add("Stage 1", to: &reading.subtypes)
            } else if words.contains(where: { Fuzzy.distance($0, "BASIC") <= 1 && $0.count >= 4 }) || line.text.hasPrefix("たね") {
                add("Basic", to: &reading.subtypes)
            }
            for (word, label) in [("VMAX", "VMAX"), ("VSTAR", "VSTAR"), ("V-UNION", "V-UNION"), ("BREAK", "BREAK"), ("RESTORED", "Restored"), ("LEGEND", "LEGEND")] where words.contains(word) {
                add(label, to: &reading.subtypes)
            }
            let trainerWords: [(String, String)] = [("SUPPORTER", "Supporter"), ("ITEM", "Item"), ("STADIUM", "Stadium"), ("TOOL", "Pokémon Tool")]
            for (word, label) in trainerWords where words.contains(word) {
                add(label, to: &reading.subtypes)
                reading.cardType = "Trainer"
            }
            let japaneseTrainer: [(String, String)] = [("サポート", "Supporter"), ("グッズ", "Item"), ("スタジアム", "Stadium"), ("どうぐ", "Pokémon Tool")]
            for (word, label) in japaneseTrainer where line.text.contains(word) {
                add(label, to: &reading.subtypes)
                reading.cardType = "Trainer"
            }
            if words.contains("TRAINER") || line.text.contains("トレーナーズ") {
                reading.cardType = "Trainer"
            }
            if (words.contains("ENERGY") || line.text.contains("エネルギー")) && reading.cardType.isEmpty && line.y < 0.1 {
                reading.cardType = "Energy"
            }
        }
        if reading.cardType.isEmpty, reading.subtypes.contains(where: { ["Basic", "Stage 1", "Stage 2", "VMAX", "VSTAR"].contains($0) }) {
            reading.cardType = "Pokémon"
        }
    }

    private static func add(_ value: String, to list: inout [String]) {
        if !list.contains(value) { list.append(value) }
    }

    static func hp(in lines: [TextLine]) -> String? {
        let patterns = ["(?:HP|Hp|hp|mP|MP|ΗΡ)\\s*(\\d{2,3})", "(\\d{2,3})\\s*(?:HP|hp|Hp)"]
        for line in lines {
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: line.text, range: NSRange(line.text.startIndex..., in: line.text)),
                      let range = Range(match.range(at: 1), in: line.text) else { continue }
                let digits = String(line.text[range])
                if let value = Int(digits), plausibleHP(value) { return String(value) }
                if digits.count == 3, let value = Int(digits.prefix(2)), plausibleHP(value) { return String(value) }
            }
        }
        for line in lines where line.x > 0.55 {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard let range = text.range(of: "^[^0-9]{0,3}\\d{2,3}[^0-9]{0,2}$", options: .regularExpression),
                  let value = Int(text[range].filter(\.isNumber)), plausibleHP(value) else { continue }
            return String(value)
        }
        return nil
    }

    private static func plausibleHP(_ value: Int) -> Bool {
        value >= 10 && value <= 400 && value % 10 == 0
    }

    private static func name(in lines: [TextLine], trainer: Bool) -> String {
        let limit = trainer ? 0.2 : 0.15
        let skip = ["EVOLVES", "PUT ", "進化して"]
        let labels = "\\b(STAGE\\s*[12I]|BASIC|BASIG|TRAINER|SUPPORTER|ITEM|STADIUM|POKÉMON TOOL)\\b|たね|[12]進化|トレーナーズ|サポート|グッズ|スタジアム|どうぐ"
        let candidates = lines.compactMap { line -> TextLine? in
            guard line.y < limit else { return nil }
            let upper = line.text.uppercased()
            if skip.contains(where: { upper.contains($0) }) { return nil }
            var trimmed = line
            trimmed.text = line.text.replacingOccurrences(of: labels, with: " ", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "\\b(?:HP|hp|mP)\\s*\\d{2,3}\\b|\\b\\d{2,3}\\s*HP\\b", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let letters = trimmed.text.filter { $0.isLetter }.count
            return letters >= 2 ? trimmed : nil
        }
        guard let best = candidates.max(by: { lhs, rhs in
            if abs(lhs.height - rhs.height) > 0.004 { return lhs.height < rhs.height }
            return lhs.x > rhs.x
        }) else { return "" }
        var text = best.text
        if let range = text.range(of: "\\s*(?:HP|hp|mP)?\\s*\\d{2,3}\\s*(?:HP|hp)?\\s*\\S?$", options: .regularExpression) {
            text.removeSubrange(range)
        }
        return text.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
    }

    private static func mechanicSuffixes(_ name: String) -> [String] {
        let words = name.split(separator: " ").map(String.init)
        guard let last = words.last, words.count >= 2 else { return [] }
        switch last {
        case "ex": return ["ex"]
        case "EX": return ["EX"]
        case "GX": return ["GX"]
        case "V": return ["V"]
        case "VMAX": return ["VMAX"]
        case "VSTAR": return ["VSTAR"]
        case "BREAK": return ["BREAK"]
        default: return []
        }
    }

    /// Collector number, then the rarity on that same line or on a short line next to it.
    static func readFooterFields(_ lines: [TextLine], into reading: inout CardReading) {
        readNumber(lines, into: &reading)
        if reading.rarity.isEmpty {
            reading.rarity = standaloneRarity(in: lines)
        }
    }

    /// Words on the same row, left to right, so "173/165" and "AR" can be read as one line.
    static func mergeRows(_ lines: [TextLine]) -> [TextLine] {
        let sorted = lines.sorted { $0.midY < $1.midY }
        var rows: [[TextLine]] = []
        for line in sorted {
            if let index = rows.indices.last, let anchor = rows[index].first, abs(line.midY - anchor.midY) < max(0.025, anchor.height * 1.4) {
                rows[index].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { row in
            let ordered = row.sorted { $0.x < $1.x }
            let first = ordered[0]
            let last = ordered[ordered.count - 1]
            return TextLine(
                text: ordered.map(\.text).joined(separator: " "),
                confidence: ordered.map(\.confidence).min() ?? 0,
                x: first.x,
                y: first.y,
                width: last.maxX - first.x,
                height: ordered.map(\.height).max() ?? first.height
            )
        }
    }

    private static func readNumber(_ lines: [TextLine], into reading: inout CardReading) {
        let slash = try? NSRegularExpression(pattern: "([A-Z]{0,3})\\s?(\\d{1,3})\\s*/\\s*([A-Z]{0,3})\\s?(\\d{1,3})")
        let promo = try? NSRegularExpression(pattern: "\\b(SWSH|SVP|SM|XY|BW|DP|HGSS)\\s?-?(\\d{1,3})\\b")
        for line in lines.sorted(by: { $0.y > $1.y }) {
            let text = line.text
            let range = NSRange(text.startIndex..., in: text)
            if let match = slash?.firstMatch(in: text, range: range),
               let whole = Range(match.range, in: text),
               let leftLetters = Range(match.range(at: 1), in: text),
               let leftDigits = Range(match.range(at: 2), in: text),
               let rightLetters = Range(match.range(at: 3), in: text),
               let rightDigits = Range(match.range(at: 4), in: text) {
                // A single letter glued on the front is the regulation mark (G, H), not part of the number.
                // Two or three letters are part of it, as in GG44/GG70.
                func part(_ letters: Substring, _ digits: Substring) -> String {
                    (letters.count >= 2 ? String(letters) : "") + digits
                }
                reading.number = part(text[leftLetters], text[leftDigits]) + "/" + part(text[rightLetters], text[rightDigits])
                let after = text[whole.upperBound...].trimmingCharacters(in: .whitespaces)
                reading.rarity = rarity(after: after, japanese: reading.language == "Japanese")
                return
            }
            if let match = promo?.firstMatch(in: text, range: range), let whole = Range(match.range, in: text) {
                reading.number = text[whole].replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
                return
            }
        }
    }

    private static func rarity(after text: String, japanese: Bool) -> String {
        guard let first = text.first else { return "" }
        switch first {
        case "•", "●", "·": return "Circle (Common)"
        case "◆", "♦": return "Diamond (Uncommon)"
        case "★", "*", "☆", "✩": return "Star (Rare)"
        default: break
        }
        let token = text.split(separator: " ").first.map(String.init) ?? ""
        let codes = ["C", "U", "R", "RR", "RRR", "AR", "SR", "SAR", "UR", "HR", "CHR", "CSR", "PR", "K", "A", "S", "SSR"]
        if codes.contains(token) {
            return "\(token) (printed rarity code)"
        }
        return ""
    }

    /// A rarity printed as its own tiny word, such as AR or C, beside the collector number.
    private static func standaloneRarity(in lines: [TextLine]) -> String {
        for line in lines.sorted(by: { $0.y > $1.y }) {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = text.split(separator: " ").last.map(String.init) ?? ""
            guard token.count <= 4, text.count <= 12 else { continue }
            let found = rarity(after: token, japanese: false)
            if !found.isEmpty { return found }
        }
        return ""
    }

    private static func readSetCode(_ lines: [TextLine], into reading: inout CardReading) {
        for line in lines {
            if let match = line.text.range(of: "\\b[A-Z][A-Za-z0-9]{1,4}(?=\\s+(EN|DE|FR|IT|ES|PT)\\b)", options: .regularExpression) {
                reading.setCode = String(line.text[match])
                return
            }
        }
        let tidied = lines.map { line -> TextLine in
            var line = line
            line.text = line.text.replacingOccurrences(of: "^[$§]", with: "S", options: .regularExpression)
            return line
        }
        let codeLike = tidied.filter { line in
            let text = line.text.trimmingCharacters(in: .whitespaces)
            return line.x < 0.3 && line.y > 0.9
                && text.range(of: "^[xX×]\\d$", options: .regularExpression) == nil
                && text.count >= 2 && text.count <= 6
                && text.range(of: "^[A-Za-z]{1,4}[0-9]{0,2}[A-Za-z]?$", options: .regularExpression) != nil
                && text.range(of: "^[A-I]$", options: .regularExpression) == nil
                && !text.lowercased().hasPrefix("illus")
                && text.uppercased() != "EN"
        }
        if let line = codeLike.first {
            reading.setCode = line.text.trimmingCharacters(in: .whitespaces)
        }
    }

    private static func illustrator(in lines: [TextLine]) -> String? {
        for line in lines {
            guard let range = line.text.range(of: "[A-Za-z|]{0,2}lus\\.?\\s*[:.]?\\s+", options: .regularExpression) else { continue }
            var rest = String(line.text[range.upperBound...])
            if let stop = rest.firstIndex(where: { "©◎0123456789".contains($0) }) {
                rest = String(rest[..<stop])
            }
            let words = rest.split(separator: " ").prefix(4).joined(separator: " ")
            let cleaned = words.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
            if cleaned.count >= 2 { return cleaned }
        }
        return nil
    }

    private static func copyrightYear(in lines: [TextLine]) -> Int? {
        var years: [Int] = []
        for line in lines {
            let text = line.text
            guard text.contains("©") || text.contains("◎") || text.range(of: "nintendo|pok[eé]mon|wizards|creatures", options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            let regex = try? NSRegularExpression(pattern: "(19[89]\\d|20[0-4]\\d)")
            for match in regex?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
                if let range = Range(match.range, in: text), let year = Int(text[range]) {
                    years.append(year)
                }
            }
        }
        return years.max()
    }

    private static let sentenceStarts: Set<String> = [
        "As", "Once", "When", "If", "Each", "You", "This", "Your", "Flip", "Attach", "Search", "Draw", "Discard",
        "Put", "Heal", "Choose", "Look", "Move", "Switch", "During", "Prevent", "The", "Then", "Shuffle", "Does", "Before"
    ]

    private static func titleRun(_ text: String) -> String {
        let words = text.split(separator: " ").map(String.init)
        var run: [String] = []
        for word in words {
            guard let first = word.first, first.isUppercase || first == "-" else { break }
            if sentenceStarts.contains(word) && !run.isEmpty { break }
            run.append(word)
        }
        if run.count > 1 && run.count < words.count, let last = run.last, sentenceStarts.contains(last) {
            run.removeLast()
        }
        return run.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
    }

    private static func readMoves(_ lines: [TextLine], japanese: Bool, into reading: inout CardReading) {
        let skip = ["WEAKNESS", "RESISTANCE", "RETREAT", "ILLUS", "LENGTH", "WEIGHT", "NO.", "HT:", "弱点", "抵抗力", "にげる", "全国図鑑"]
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            let upper = text.uppercased()
            if skip.contains(where: { upper.contains($0) }) { continue }
            for marker in ["Pokémon Power:", "Pokemon Power:", "Poké-Power:", "Poké-Body:", "Ability:"] {
                if let range = text.range(of: marker, options: .caseInsensitive) {
                    let name = titleRun(text[range.upperBound...].trimmingCharacters(in: .whitespaces))
                    if !name.isEmpty { add(name, to: &reading.abilities) }
                }
            }
            if upper == "ABILITY" || upper.hasPrefix("ABILITY ") {
                let rest = text.dropFirst("Ability".count).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    add(titleRun(rest), to: &reading.abilities)
                } else if let partner = lines.filter({ $0 != line && abs($0.midY - line.midY) < 0.015 && $0.x > line.maxX }).min(by: { $0.x < $1.x }) {
                    add(titleRun(partner.text), to: &reading.abilities)
                }
                continue
            }
            if text.contains(":") || text.contains("。") || text.contains(".") { continue }
            let hasDamage = lines.contains { other in
                other != line && other.x > 0.7 && abs(other.midY - line.midY) < 0.02
                    && other.text.range(of: "^\\d{1,3}[+×x-]?$", options: .regularExpression) != nil
            }
            if japanese {
                if line.height >= 0.028, text.count <= 12, kanaCount(text) >= 2, hasDamage || line.x > 0.2 {
                    add(text, to: &reading.attacks)
                }
                continue
            }
            let name = titleRun(text)
            let words = name.split(separator: " ").count
            guard words >= 1, words <= 4, name.count >= 3, !reading.abilities.contains(name) else { continue }
            if hasDamage || (line.height >= 0.03 && name == text) {
                add(name, to: &reading.attacks)
            }
        }
    }
}

enum Fuzzy {
    static func distance(_ a: String, _ b: String) -> Int {
        let left = Array(a)
        let right = Array(b)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        for (i, l) in left.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: right.count)
            for (j, r) in right.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (l == r ? 0 : 1))
            }
            previous = current
        }
        return previous[right.count]
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 0 }
        return 1 - Double(distance(a, b)) / Double(longest)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }
}
