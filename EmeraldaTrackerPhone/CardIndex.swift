import Accelerate
import CoreML
import Foundation
import Vision

// The picture side of Photo ID, based on cardexx (github.com/LMilazzo/cardexx).
// Every official English card image has a CLIP embedding in Resources/PhotoID. A photo's crop is embedded
// with the same model on this Mac, and the closest embeddings are the likely cards.
// Rebuild the data with scripts/make-photo-id-data.sh when new sets come out.

struct IndexedCard: Decodable, Hashable, Sendable {
    var id: String
    var name: String
    var number: String
    var setID: String
    var set: String
    var series: String
    var code: String
    var total: Int
    var year: Int
    var rarity: String
    var supertype: String
    var subtypes: [String]
    var hp: String
    var artist: String
    var image: String
    var large: String

    // Classic Collection reprints keep their original numbers (Charizard is 4/102), so the set total doesn't apply.
    var numberLabel: String { total > 0 && !set.contains("Classic Collection") ? "\(number)/\(total)" : number }
}

final class CardIndex: @unchecked Sendable {
    static let dimension = 512
    static let shared: CardIndex? = {
        let bundle = Bundle.main
        let candidates: [URL?] = [
            bundle.url(forResource: "PhotoID", withExtension: nil),
            bundle.url(forResource: "PhotoID", withExtension: nil, subdirectory: "Resources"),
            bundle.resourceURL?.appendingPathComponent("Resources/PhotoID"),
            bundle.resourceURL?.appendingPathComponent("PhotoID")
        ]
        for url in candidates.compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("CardIndex.json").path),
               let index = CardIndex(folder: url) {
                return index
            }
        }
        return nil
    }()

    let cards: [IndexedCard]
    private let vectors: [Float]
    private let model: MLModel
    private let lock = NSLock()

    init?(folder: URL) {
        guard let indexData = try? Data(contentsOf: folder.appendingPathComponent("CardIndex.json")),
              let cards = try? JSONDecoder().decode([IndexedCard].self, from: indexData),
              let raw = try? Data(contentsOf: folder.appendingPathComponent("CardEmbeddings.f16")),
              raw.count == cards.count * Self.dimension * 2 else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        guard let model = try? MLModel(contentsOf: folder.appendingPathComponent("CardCLIP.mlmodelc"), configuration: configuration) else { return nil }

        let count = cards.count * Self.dimension
        var vectors = [Float](repeating: 0, count: count)
        raw.withUnsafeBytes { source in
            vectors.withUnsafeMutableBytes { target in
                var input = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: 1, width: vImagePixelCount(count), rowBytes: raw.count)
                var output = vImage_Buffer(data: target.baseAddress!, height: 1, width: vImagePixelCount(count), rowBytes: target.count)
                vImageConvert_Planar16FtoPlanarF(&input, &output, 0)
            }
        }
        self.cards = cards
        self.vectors = vectors
        self.model = model
    }

    /// CLIP embedding of a card crop. The model scales the short side to 224 and crops the centre, like cardexx.
    func embed(_ image: CGImage) -> [Float]? {
        guard let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
              let value = try? MLFeatureValue(cgImage: image, constraint: constraint, options: [
                  .cropAndScale: VNImageCropAndScaleOption.centerCrop.rawValue
              ]),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": value]) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let output = try? model.prediction(from: input),
              let array = output.featureValue(for: "embedding")?.multiArrayValue,
              array.count == Self.dimension else { return nil }
        return (0..<Self.dimension).map { array[$0].floatValue }
    }

    /// Cosine similarity of the photo against every card (all vectors are unit length).
    func similarities(to vector: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: cards.count)
        vectors.withUnsafeBufferPointer { matrix in
            vector.withUnsafeBufferPointer { query in
                result.withUnsafeMutableBufferPointer { out in
                    cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(cards.count), Int32(Self.dimension), 1,
                                matrix.baseAddress, Int32(Self.dimension), query.baseAddress, 1, 0, out.baseAddress, 1)
                }
            }
        }
        return result
    }

    /// Indexes of cards whose printed number matches, such as "4/102" or "SWSH050".
    func cards(numbered read: String) -> [Int] {
        guard let mine = CardMatcher.NumberKey(read) else { return [] }
        return cards.indices.filter { index in
            guard let theirs = CardMatcher.NumberKey(cards[index].numberLabel) else { return false }
            return theirs.collector == mine.collector && (mine.total == nil || theirs.total == mine.total)
        }
    }
}
