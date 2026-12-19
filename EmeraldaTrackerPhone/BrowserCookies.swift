import Foundation
import WebKit

enum BrowserCookies {
    static let ebayHostKey = "PokemonTracker.ebayHost"

    static func header(from text: String) -> String {
        var raw = text.replacingOccurrences(of: "\r\n", with: "\n")
        for marker in ["\npriority", "\nreferer", "\n:method", "\n:path", "\nuser-agent", "\naccept"] {
            if let range = raw.range(of: marker, options: .caseInsensitive) {
                raw = String(raw[..<range.lowerBound])
            }
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func pairs(from text: String, defaultName: String?) -> [(name: String, value: String)] {
        var raw = header(from: text)
        if raw.lowercased().hasPrefix("cookie:") {
            raw = String(raw.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if raw.hasPrefix("{"), let defaultName {
            return [(defaultName, raw)]
        }
        let skipped: Set<String> = ["path", "domain", "expires", "max-age", "secure", "httponly", "samesite", "partitioned"]
        var pairs: [(name: String, value: String)] = []
        for part in raw.split(separator: ";") {
            let piece = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let split = piece.firstIndex(of: "=") else { continue }
            let name = String(piece[..<split]).trimmingCharacters(in: .whitespacesAndNewlines)
            var value = String(piece[piece.index(after: split)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let newline = value.firstIndex(where: \.isNewline) {
                value = String(value[..<newline]).trimmingCharacters(in: .whitespaces)
            }
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            guard !name.isEmpty,
                  !value.isEmpty,
                  name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  !skipped.contains(name.lowercased()),
                  !value.contains(","),
                  !value.contains(";") else { continue }
            pairs.append((name, value))
        }
        return pairs
    }

    @MainActor
    static func install(_ pairs: [(name: String, value: String)], domain: String) async -> Int {
        let store = WKWebsiteDataStore.default().httpCookieStore
        var saved = 0
        for pair in pairs {
            guard let cookie = makeCookie(name: pair.name, value: pair.value, domain: domain) else { continue }
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
            saved += 1
        }
        return saved
    }

    private static func makeCookie(name: String, value: String, domain: String) -> HTTPCookie? {
        let expires = Date().addingTimeInterval(60 * 60 * 24 * 180)
        func build(_ value: String) -> HTTPCookie? {
            HTTPCookie(properties: [
                .domain: domain,
                .path: "/",
                .name: name,
                .value: value,
                .secure: true,
                .expires: expires
            ])
        }
        if let cookie = build(value) { return cookie }
        let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? value
        return build(encoded)
    }

    @MainActor
    static func installedNames(domainContains: String) async -> [String] {
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        return cookies.filter { $0.domain.contains(domainContains) }.map(\.name)
    }
}

@MainActor
@Observable
final class SessionCookies {
    static let shared = SessionCookies()

    private(set) var revision = 0
    var ebayStatus = ""

    func saveEbay(_ text: String) async -> Bool {
        let pairs = BrowserCookies.pairs(from: text, defaultName: nil)
        guard !pairs.isEmpty else {
            ebayStatus = "Paste the cookie header from a signed-in eBay page."
            return false
        }
        let australian = text.localizedCaseInsensitiveContains("ebay.com.au")
            || pairs.contains { $0.name == "dp1" && $0.value.localizedCaseInsensitiveContains("en-AU") }
        let domain = australian ? ".ebay.com.au" : ".ebay.com"
        UserDefaults.standard.set(australian ? "www.ebay.com.au" : "www.ebay.com", forKey: BrowserCookies.ebayHostKey)
        let saved = await BrowserCookies.install(pairs, domain: domain)
        guard saved > 0 else {
            ebayStatus = "Those cookies could not be saved."
            return false
        }
        let names = Set(await BrowserCookies.installedNames(domainContains: australian ? "ebay.com.au" : "ebay.com"))
        let missing = ["ebay", "nonsession", "ebaysid"].filter { !names.contains($0) }
        guard missing.isEmpty else {
            ebayStatus = "The sign-in cookies were not saved. Copy the whole Cookie row again."
            return false
        }
        EbaySoldSearch.shared.cancelSignIn()
        revision += 1
        ebayStatus = australian
            ? "Saved \(saved) eBay Australia cookies on this Mac."
            : "Saved \(saved) eBay cookies on this Mac."
        return true
    }
}
