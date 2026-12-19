import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

// Photo ID sends each photo to Claude with the Pokémon card identifier skill below.
// Claude answers through a single tool call whose JSON shape is fixed, so the app can
// read the result directly, then finds the matching TCGplayer product.

/// What Claude read from one card in a photo.
struct CardRead: Codable, Hashable, Sendable {
    struct Grading: Codable, Hashable, Sendable {
        var company: String?
        var grade: String?
        var certNumber: String?

        enum CodingKeys: String, CodingKey {
            case company, grade
            case certNumber = "cert_number"
        }
    }

    struct Condition: Codable, Hashable, Sendable {
        var grade: String?
        var notes: String?
    }

    struct Box: Codable, Hashable, Sendable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    var position: String?
    var name: String
    var namePrinted: String?
    var language: String?
    var setName: String?
    var setCode: String?
    var number: String?
    var rarity: String?
    var variant: String?
    var hp: Int?
    var isSealed: Bool?
    var graded: Grading?
    var condition: Condition?
    var confidence: String?
    var searchQuery: String?
    var box: Box?
    var notes: String?

    enum CodingKeys: String, CodingKey {
        case position, name, language, number, rarity, variant, hp, graded, condition, confidence, notes
        case namePrinted = "name_printed"
        case setName = "set_name"
        case setCode = "set_code"
        case isSealed = "is_sealed_product"
        case searchQuery = "search_query"
        case box = "bounding_box"
    }

    var isJapanese: Bool { (language ?? "").localizedCaseInsensitiveContains("japan") }
    var needsReview: Bool { (confidence ?? "").lowercased() == "low" }

    var conditionEstimate: CardCondition {
        switch (condition?.grade ?? "").uppercased() {
        case "LP": .lightlyPlayed
        case "MP": .moderatelyPlayed
        case "HP": .heavilyPlayed
        case "DMG": .damaged
        default: .nearMint
        }
    }

    /// A PSA slab Claude read, if the app has artwork for it.
    var slab: SlabGrade {
        guard let graded, (graded.company ?? "").uppercased().contains("PSA"), let grade = graded.grade else { return .raw }
        let digits = grade.filter { $0.isNumber || $0 == "." }
        return SlabGrade(rawValue: "PSA \(digits)") ?? .raw
    }

    /// TCGplayer variant key for the finish Claude saw.
    var variantKey: String? {
        let text = (variant ?? "").lowercased()
        if text.contains("1st") && text.contains("holo") { return "1stEditionHolofoil" }
        if text.contains("1st") { return "1stEditionNormal" }
        if text.contains("reverse") { return "reverseHolofoil" }
        if text.contains("holo") { return "holofoil" }
        if text.contains("normal") || text.contains("non") { return "normal" }
        return nil
    }
}

struct PhotoReadResult: Sendable {
    var cards: [CardRead]
    var photoNotes: String?
    var model: String
    var inputTokens: Int
    var outputTokens: Int
}

enum ClaudeModel: String, CaseIterable, Identifiable {
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sonnet: "Sonnet 5.5 — best balance"
        case .opus: "Opus 5.5 — most careful"
        case .haiku: "Haiku 5.5 — fastest, cheapest"
        }
    }
}

enum ClaudeCardIDError: LocalizedError {
    case noKey
    case unreadablePhoto
    case http(Int, String)
    case noAnswer

    var errorDescription: String? {
        switch self {
        case .noKey: "Add your Claude API key in Settings → Photo ID."
        case .unreadablePhoto: "This photo couldn’t be opened."
        case .http(let status, let message):
            status == 401 ? "Claude rejected the API key. Check it in Settings → Photo ID." : "Claude returned \(status): \(message)"
        case .noAnswer: "Claude didn’t return card data for this photo."
        }
    }
}

final class ClaudeCardID: @unchecked Sendable {
    static let shared = ClaudeCardID()

    private enum Keys {
        static let model = "PokemonTracker.photoModel"
    }

    var model: ClaudeModel {
        get { ClaudeModel(rawValue: UserDefaults.standard.string(forKey: Keys.model) ?? "") ?? .sonnet }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Keys.model) }
    }

    var hasKey: Bool { apiKey != nil }

    var apiKey: String? {
        if let stored = Keychain.read(), !stored.isEmpty { return stored }
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return env }
        return nil
    }

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { Keychain.delete() } else { Keychain.save(trimmed) }
    }

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 180
        return URLSession(configuration: configuration)
    }()

    // MARK: Identify

    /// Sends one photo to Claude and returns every card it found.
    func identify(photo url: URL) async throws -> (PhotoReadResult, CGImage) {
        guard let key = apiKey else { throw ClaudeCardIDError.noKey }
        guard let image = Self.loadImage(url, maxPixel: 1568), let jpeg = Self.jpeg(image) else {
            throw ClaudeCardIDError.unreadablePhoto
        }
        let model = self.model.rawValue
        let cache: [String: String] = ["type": "ephemeral"]
        let system: [[String: Any]] = [
            ["type": "text", "text": CardIDSkill.instructions, "cache_control": cache]
        ]
        let source: [String: String] = ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
        let content: [[String: Any]] = [
            ["type": "image", "source": source],
            ["type": "text", "text": "Identify every Pokémon card or sealed product in this photo and report them with the tool."]
        ]
        let messages: [[String: Any]] = [["role": "user", "content": content]]
        // Some models refuse a forced tool choice, so Claude picks the tool itself (the skill
        // tells it to), and a JSON reply in plain text is read as a fallback.
        let choice: [String: String] = ["type": "auto"]
        var body: [String: Any] = [:]
        body["model"] = model
        body["max_tokens"] = 8000
        body["system"] = system
        body["tools"] = [CardIDSkill.tool]
        body["tool_choice"] = choice
        body["messages"] = messages
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        var attempt = 0
        while true {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if (status == 429 || status == 529 || status >= 500) && attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .seconds(Double(attempt) * 2))
                continue
            }
            guard (200..<300).contains(status) else {
                let message = (try? JSONDecoder().decode(APIErrorEnvelope.self, from: data))?.error.message
                    ?? String(data: data, encoding: .utf8) ?? ""
                throw ClaudeCardIDError.http(status, String(message.prefix(200)))
            }
            let envelope = try JSONDecoder().decode(MessageEnvelope.self, from: data)
            let fromTool = envelope.content.first(where: { $0.type == "tool_use" && $0.name == CardIDSkill.toolName })?.input
            let fromText = envelope.content.compactMap(\.text).joined(separator: "\n").isEmpty ? nil
                : Self.toolInput(fromText: envelope.content.compactMap(\.text).joined(separator: "\n"))
            guard let input = fromTool ?? fromText else { throw ClaudeCardIDError.noAnswer }
            let result = PhotoReadResult(
                cards: input.cards.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty },
                photoNotes: input.photoNotes,
                model: envelope.model ?? model,
                inputTokens: envelope.usage?.inputTokens ?? 0,
                outputTokens: envelope.usage?.outputTokens ?? 0
            )
            return (result, image)
        }
    }

    /// A tiny request that checks the key works.
    func testKey() async -> String? {
        guard let key = apiKey else { return ClaudeCardIDError.noKey.localizedDescription }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let messages: [[String: String]] = [["role": "user", "content": "Reply with OK."]]
        var body: [String: Any] = [:]
        body["model"] = model.rawValue
        body["max_tokens"] = 8
        body["messages"] = messages
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(status) { return nil }
            let message = (try? JSONDecoder().decode(APIErrorEnvelope.self, from: data))?.error.message ?? "HTTP \(status)"
            return ClaudeCardIDError.http(status, message).localizedDescription
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Images

    static func loadImage(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.86) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Cuts one card out of the photo using the box Claude reported, with a little margin.
    static func crop(_ image: CGImage, box: CardRead.Box?) -> CGImage? {
        guard let box, box.width > 0.02, box.height > 0.02 else { return nil }
        let width = Double(image.width)
        let height = Double(image.height)
        let margin = 0.03
        let x = max(0, box.x - margin) * width
        let y = max(0, box.y - margin) * height
        let w = min(1 - max(0, box.x - margin), box.width + margin * 2) * width
        let h = min(1 - max(0, box.y - margin), box.height + margin * 2) * height
        let rect = CGRect(x: x, y: y, width: w, height: h).integral
        guard rect.width > 8, rect.height > 8 else { return nil }
        return image.cropping(to: rect)
    }

    // MARK: Wire format

    private struct MessageEnvelope: Decodable {
        var model: String?
        var content: [Block]
        var usage: Usage?
    }

    private struct Usage: Decodable {
        var inputTokens: Int?
        var outputTokens: Int?
        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
        }
    }

    private struct Block: Decodable {
        var type: String
        var name: String?
        var input: ToolInput?
        var text: String?

        enum CodingKeys: String, CodingKey { case type, name, input, text }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = (try? container.decode(String.self, forKey: .type)) ?? ""
            name = try? container.decodeIfPresent(String.self, forKey: .name)
            input = try? container.decodeIfPresent(ToolInput.self, forKey: .input)
            text = try? container.decodeIfPresent(String.self, forKey: .text)
        }
    }

    /// Finds the {"cards": …} object in a plain-text answer, with or without a code fence.
    private static func toolInput(fromText text: String) -> ToolInput? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        let json = String(text[start...end])
        return try? JSONDecoder().decode(ToolInput.self, from: Data(json.utf8))
    }

    private struct ToolInput: Decodable {
        var cards: [CardRead]
        var photoNotes: String?
        enum CodingKeys: String, CodingKey {
            case cards
            case photoNotes = "photo_notes"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            cards = (try? container.decode([LenientCard].self, forKey: .cards))?.compactMap(\.card) ?? []
            photoNotes = try? container.decodeIfPresent(String.self, forKey: .photoNotes)
        }
    }

    /// One bad field shouldn't lose the whole photo.
    private struct LenientCard: Decodable {
        var card: CardRead?
        init(from decoder: Decoder) throws {
            card = try? CardRead(from: decoder)
        }
    }

    private struct APIErrorEnvelope: Decodable {
        struct Inner: Decodable { var message: String }
        var error: Inner
    }
}

/// The API key lives in the macOS Keychain, never in the app's files.
private enum Keychain {
    static let service = "EmeraldaTracker.ClaudeAPI"
    static let account = "api-key"

    static func read() -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) {
        delete()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: Data(value.utf8)
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func delete() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// The card identifier skill: what Claude is told, and the exact shape it must answer in.
/// The same instructions live in skills/pokemon-card-identifier/SKILL.md in the repo.
enum CardIDSkill {
    static let toolName = "report_cards"

    static let instructions = """
    You are the Pokémon card identifier for Emeralda Emporium, a Pokémon TCG card shop. You look at one photo and report every Pokémon card or sealed Pokémon product in it, so the shop's app can find the exact TCGplayer listing.

    How to read a card:
    1. Find every card in the photo. A binder page, a spread on a table, a stack, or a single card are all fine. Ignore cards that are mostly hidden. Report them left to right, top to bottom.
    2. Read the name exactly as printed, including suffixes and prefixes: ex, EX, GX, V, VMAX, VSTAR, BREAK, LV.X, Prime, Radiant, Shining, Dark, Light, a trainer's owner ("Team Rocket's", "Misty's", "Iono's"), Mega ("M" or "Mega"), and Tera. For Japanese and other non-English cards put the printed text in name_printed and the official English name in name.
    3. Read the collector number in the bottom corner exactly, keeping leading zeros and the set total: "199/165", "004/102", "TG05/TG30", "GG44/GG70", "SWSH050", "SVP 085". If no total is printed, give what is printed.
    4. Identify the set. Use the set symbol, the regulation mark, the set code printed beside the number (e.g. "MEW", "PAL", "OBF", "SV2a", "sv4a", "s8b"), the card total, the copyright year and the card's frame style. Give set_code as printed when you can see it, and set_name as the set's English TCGplayer name when you know it (for Japanese sets, the Japanese set as TCGplayer lists it, e.g. "SV2a: Pokemon Card 151").
    5. Rarity: use the rarity symbol and the card's treatment. Prefer TCGplayer's names: Common, Uncommon, Rare, Holo Rare, Double Rare, Ultra Rare, Illustration Rare, Special Illustration Rare, Hyper Rare, Art Rare, Super Rare, Special Art Rare, Ultra Rare, Secret Rare, Shiny Rare, Promo, ACE SPEC Rare.
    6. Finish (variant): "normal", "holofoil" (holo art box), "reverse holofoil" (shine outside the art), "1st edition holofoil" or "1st edition" when the 1st Edition stamp is visible. Full-art and textured cards are "holofoil".
    7. Graded slabs: if the card is in a PSA, CGC, BGS, TAG or ACE slab, report the company, grade and certificate number from the label, and still identify the card inside.
    8. Condition (raw cards only, from what the photo shows): NM, LP, MP, HP or DMG, with a short note on any whitening, scratches, creases or dents you can see. If the photo is too small or blurry to judge, say NM and note that it couldn't be judged.
    9. search_query: the words that would find this exact card on TCGplayer, in English: name plus number, e.g. "Charizard ex 199/165", "Umbreon VMAX 215/203", "Pikachu 025/SV-P". Leave out set names unless the number is missing.
    10. bounding_box: where the card is in the photo, as fractions of the photo's width and height from the top-left corner (x, y, width, height between 0 and 1).
    11. confidence: "high" when name, number and set are all clearly readable; "medium" when one is inferred; "low" when the card is blurry, cut off, or you are guessing. Never invent a number you can't read: leave it empty and lower the confidence.

    Sealed products (booster boxes, ETBs, packs, tins, collections): set is_sealed_product true, put the full product name in name, and fill set_name.

    Answer only by calling the report_cards tool once. If you cannot call tools, reply with only the same JSON object the tool takes ({"cards": [...], "photo_notes": "..."}) and nothing else. If there are no Pokémon cards in the photo, report an empty cards list and say what you see in photo_notes.
    """

    static let tool: Any = (try? JSONSerialization.jsonObject(with: Data(toolJSON.utf8))) ?? [:] as [String: Any]

    static let toolJSON = #"""
{
  "name": "report_cards",
  "description": "Report every Pokémon card or sealed product found in the photo.",
  "input_schema": {
    "type": "object",
    "required": [
      "cards"
    ],
    "properties": {
      "cards": {
        "type": "array",
        "items": {
          "type": "object",
          "required": [
            "name",
            "confidence",
            "search_query"
          ],
          "properties": {
            "position": {
              "type": "string",
              "description": "Where the card sits, e.g. \"top left\" or \"only card\"."
            },
            "name": {
              "type": "string",
              "description": "English card name exactly as TCGplayer would list it."
            },
            "name_printed": {
              "type": "string",
              "description": "Name as printed when not English."
            },
            "language": {
              "type": "string",
              "enum": [
                "English",
                "Japanese",
                "Chinese",
                "Korean",
                "Other"
              ]
            },
            "set_name": {
              "type": "string"
            },
            "set_code": {
              "type": "string",
              "description": "Set code printed on the card, e.g. MEW, PAL, SV2a."
            },
            "number": {
              "type": "string",
              "description": "Collector number as printed, e.g. 199/165."
            },
            "rarity": {
              "type": "string"
            },
            "variant": {
              "type": "string",
              "enum": [
                "normal",
                "holofoil",
                "reverse holofoil",
                "1st edition holofoil",
                "1st edition",
                "other"
              ]
            },
            "hp": {
              "type": "integer"
            },
            "is_sealed_product": {
              "type": "boolean"
            },
            "graded": {
              "type": "object",
              "properties": {
                "company": {
                  "type": "string"
                },
                "grade": {
                  "type": "string"
                },
                "cert_number": {
                  "type": "string"
                }
              }
            },
            "condition": {
              "type": "object",
              "properties": {
                "grade": {
                  "type": "string",
                  "enum": [
                    "NM",
                    "LP",
                    "MP",
                    "HP",
                    "DMG"
                  ]
                },
                "notes": {
                  "type": "string"
                }
              }
            },
            "confidence": {
              "type": "string",
              "enum": [
                "high",
                "medium",
                "low"
              ]
            },
            "search_query": {
              "type": "string"
            },
            "bounding_box": {
              "type": "object",
              "required": [
                "x",
                "y",
                "width",
                "height"
              ],
              "properties": {
                "x": {
                  "type": "number"
                },
                "y": {
                  "type": "number"
                },
                "width": {
                  "type": "number"
                },
                "height": {
                  "type": "number"
                }
              }
            },
            "notes": {
              "type": "string"
            }
          }
        }
      },
      "photo_notes": {
        "type": "string"
      }
    }
  }
}
"""#
}
