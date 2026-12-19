import UIKit
import SwiftUI
import WebKit

struct EbayFetch: Sendable {
    var sales: [AuctionSale]
    var needsSignIn: Bool
}

enum EbayListingParser {
    static func sale(id: String, text: String, image: String, cardName _: String) -> AuctionSale? {
        let cleaned = text
            .replacingOccurrences(of: "Opens in a new window or tab", with: "\n")
            .replacingOccurrences(of: "derosnopS", with: "")
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let title = lines.first(where: { !isMeta($0) && $0.count > 6 }) else { return nil }
        guard title.range(of: "shop on ebay", options: .caseInsensitive) == nil else { return nil }
        let price = firstPrice(in: lines) ?? 0
        let blob = lines.joined(separator: "\n")
        let classified = MarketFeeds.classify(service: "", title: blob)
        let seller = lines.first { isSeller($0) }
        let source = seller.map { "eBay - \($0)" } ?? "eBay"
        return AuctionSale(
            id: "ebay-\(id)",
            source: source,
            title: title,
            price: price,
            date: soldDate(in: blob),
            slab: classified.slab,
            grade: classified.label,
            saleType: saleType(in: blob),
            imageURL: image.isEmpty ? nil : image,
            url: URL(string: "https://www.ebay.com/itm/\(id)")
        )
    }

    private static func isMeta(_ line: String) -> Bool {
        let value = line.lowercased()
        if value.hasPrefix("sold") || value.hasPrefix("$") || value.hasPrefix("+$") { return true }
        if value.hasPrefix("us $") || value.hasPrefix("au $") { return true }
        let exact = ["buy it now", "or best offer", "best offer", "auction", "new (other)", "brand new", "pre-owned", "sponsored", "shop on ebay"]
        if exact.contains(value) { return true }
        if value.contains("delivery") || value.contains("located in") || value.contains("watcher") { return true }
        if value.contains("out of 5 stars") || value.contains("product rating") { return true }
        if value.contains("opens in a new window") { return true }
        return value.range(of: #"^\d+\s+bids?$"#, options: .regularExpression) != nil
    }

    private static func isSeller(_ line: String) -> Bool {
        let value = line.lowercased()
        guard value.hasPrefix("ebay - ") || value.hasPrefix("seller ") else { return false }
        return value.count < 40
    }

    private static func firstPrice(in lines: [String]) -> Double? {
        for line in lines where !line.hasPrefix("+") {
            guard let match = line.range(of: #"\$\s*[0-9][0-9,]*(?:\.[0-9]{2})?"#, options: .regularExpression) else { continue }
            let digits = line[match]
                .replacingOccurrences(of: "$", with: "")
                .replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let value = Double(digits), value > 0 { return value }
        }
        return nil
    }

    private static func saleType(in blob: String) -> String {
        let value = blob.lowercased()
        if value.contains("best offer") { return "Best Offer" }
        if value.contains("auction") || value.contains("bid") { return "Auction" }
        return "Fixed Price"
    }

    private static func soldDate(in blob: String) -> Date? {
        let patterns = [
            (#"Sold\s+([A-Za-z]{3,9}\s+\d{1,2},\s+\d{4})"#, "MMM d, yyyy"),
            (#"Sold\s+(\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4})"#, "d MMM yyyy")
        ]
        for (pattern, format) in patterns {
            guard let match = blob.range(of: pattern, options: .regularExpression) else { continue }
            let phrase = String(blob[match])
            let dateText = phrase.replacingOccurrences(of: "Sold", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: dateText) { return date }
        }
        return nil
    }
}

@MainActor
final class EbaySoldSearch: NSObject, WKNavigationDelegate {
    static let shared = EbaySoldSearch()

    let webView: WKWebView

    private var cardName = ""
    private var pageToken = 0
    private var interactive = false
    private var collected: [AuctionSale] = []
    private var pendingKeywords: [String] = []
    private var onInteractive: (([AuctionSale]) -> Void)?
    private var waiter: CheckedContinuation<EbayFetch, Never>?
    private var timeout: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var batchLimit = 10
    private var buffered: [AuctionSale] = []
    private var slabFilter = "Raw"
    private var searchKeyword = ""
    private var searchPage = 1

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 640), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    }

    func fetch(keyword: String, cardName: String, slab: String = "Raw", limit: Int = 10) async -> EbayFetch {
        if interactive { cancelSignIn() }
        buffered = []
        searchKeyword = scopedKeyword(keyword, slab: slab)
        searchPage = 1
        return await load(keyword: searchKeyword, cardName: cardName, slab: slab, limit: limit, page: 1)
    }

    func fetchMore(keyword: String, cardName: String, slab: String = "Raw", limit: Int = 10) async -> EbayFetch {
        if interactive { cancelSignIn() }
        if !buffered.isEmpty {
            let count = min(limit, buffered.count)
            let next = Array(buffered.prefix(count))
            buffered.removeFirst(count)
            return EbayFetch(sales: next, needsSignIn: false)
        }
        guard searchPage < 6 else { return EbayFetch(sales: [], needsSignIn: false) }
        searchPage += 1
        let query = searchKeyword.isEmpty ? scopedKeyword(keyword, slab: slab) : searchKeyword
        return await load(keyword: query, cardName: cardName, slab: slab, limit: limit, page: searchPage)
    }

    private func scopedKeyword(_ keyword: String, slab: String) -> String {
        switch slab {
        case "PSA": return keyword + " PSA"
        case "CGC": return keyword + " CGC"
        case "Other": return keyword
        default: return keyword
        }
    }

    func startSignIn(keyword: String, cardName: String, onSales: @escaping ([AuctionSale]) -> Void) {
        cancelWaiter()
        pageToken += 1
        interactive = true
        self.cardName = cardName
        collected = []
        pendingKeywords = [keyword + " PSA"]
        onInteractive = onSales
        webView.load(URLRequest(url: soldURL(keyword, page: 1)))
    }

    func cancelSignIn() {
        interactive = false
        onInteractive = nil
        pendingKeywords = []
        collected = []
        buffered = []
        pageToken += 1
        pollTask?.cancel()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        watch(token: pageToken)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        watch(token: pageToken)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        deliver(EbayFetch(sales: [], needsSignIn: false))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        deliver(EbayFetch(sales: [], needsSignIn: false))
    }

    private func load(keyword: String, cardName: String, slab: String, limit: Int, page: Int) async -> EbayFetch {
        cancelWaiter()
        pageToken += 1
        self.cardName = cardName
        slabFilter = slab
        batchLimit = max(limit, 1)
        interactive = false
        return await withCheckedContinuation { continuation in
            waiter = continuation
            let token = pageToken
            timeout = Task { @MainActor in
                try? await Task.sleep(for: .seconds(28))
                guard token == self.pageToken, self.waiter != nil else { return }
                let url = self.webView.url?.absoluteString.lowercased() ?? ""
                if Self.signInWall(url) {
                    self.deliver(EbayFetch(sales: [], needsSignIn: true))
                } else {
                    let sales = await self.readSales()
                    self.deliver(EbayFetch(sales: self.taken(sales), needsSignIn: false))
                }
            }
            webView.load(URLRequest(url: soldURL(keyword, page: page)))
        }
    }

    private static func signInWall(_ url: String) -> Bool {
        url.contains("signin.ebay") || url.contains("splashui") || url.contains("/challenge")
    }

    private func watch(token: Int) {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            var latest: [AuctionSale] = []
            for _ in 0..<20 {
                if Task.isCancelled || token != self.pageToken { return }
                let url = self.webView.url?.absoluteString.lowercased() ?? ""
                if Self.signInWall(url) {
                    try? await Task.sleep(for: .milliseconds(700))
                    continue
                }
                latest = await self.readSales()
                if self.interactive {
                    if !latest.isEmpty {
                        self.accept(token: token, sales: latest)
                        return
                    }
                } else if self.matching(latest).count >= self.batchLimit {
                    self.accept(token: token, sales: latest)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard token == self.pageToken else { return }
            let url = self.webView.url?.absoluteString.lowercased() ?? ""
            if Self.signInWall(url) {
                guard !self.interactive else { return }
                self.deliver(EbayFetch(sales: [], needsSignIn: true))
            } else if url.contains("/sch/") {
                self.accept(token: token, sales: latest)
            }
        }
    }

    private func accept(token: Int, sales: [AuctionSale]) {
        guard token == pageToken else { return }
        if interactive {
            collected.append(contentsOf: sales)
            if pendingKeywords.isEmpty {
                let done = dedupe(collected)
                let callback = onInteractive
                onInteractive = nil
                interactive = false
                callback?(done)
            } else {
                let next = pendingKeywords.removeFirst()
                pageToken += 1
                webView.load(URLRequest(url: soldURL(next, page: 1)))
            }
            return
        }
        deliver(EbayFetch(sales: taken(sales), needsSignIn: false))
    }

    private func matchesSlab(_ sale: AuctionSale) -> Bool {
        if slabFilter == "Raw" { return true }
        return sale.slab == slabFilter
    }

    private func matching(_ sales: [AuctionSale]) -> [AuctionSale] {
        dedupe(sales).filter(matchesSlab)
    }

    private func taken(_ sales: [AuctionSale]) -> [AuctionSale] {
        let ordered = matching(sales)
        let lead = Array(ordered.prefix(batchLimit))
        var seen = Set(lead.map(\.id))
        seen.formUnion(buffered.map(\.id))
        for sale in ordered.dropFirst(batchLimit) where seen.insert(sale.id).inserted {
            buffered.append(sale)
        }
        return lead
    }

    private func readSales() async -> [AuctionSale] {
        let script = """
        (() => {
          const cards = Array.from(document.querySelectorAll('li.s-card'));
          return JSON.stringify(cards.map(card => ({
            id: card.getAttribute('data-listingid') || '',
            text: card.innerText || '',
            img: (card.querySelector('img') || {}).currentSrc || (card.querySelector('img') || {}).src || ''
          })).filter(card => card.id && !/shop on ebay/i.test(card.text)));
        })()
        """
        guard let json = try? await webView.evaluateJavaScript(script) as? String,
              let data = json.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["id"] as? String, let text = row["text"] as? String else { return nil }
            return EbayListingParser.sale(id: id, text: text, image: row["img"] as? String ?? "", cardName: cardName)
        }
    }

    private func deliver(_ value: EbayFetch) {
        timeout?.cancel()
        timeout = nil
        let continuation = waiter
        waiter = nil
        continuation?.resume(returning: value)
    }

    private func cancelWaiter() {
        deliver(EbayFetch(sales: [], needsSignIn: false))
    }

    private func soldURL(_ keyword: String, page: Int) -> URL {
        let stored = UserDefaults.standard.string(forKey: BrowserCookies.ebayHostKey) ?? "www.ebay.com"
        let host = stored == "www.ebay.com.au" ? stored : "www.ebay.com"
        var components = URLComponents(string: "https://\(host)/sch/i.html")!
        components.queryItems = [
            URLQueryItem(name: "_nkw", value: keyword),
            URLQueryItem(name: "LH_Sold", value: "1"),
            URLQueryItem(name: "LH_Complete", value: "1"),
            URLQueryItem(name: "_sop", value: "13"),
            URLQueryItem(name: "rt", value: "nc"),
            URLQueryItem(name: "_ipg", value: "60"),
            URLQueryItem(name: "_pgn", value: String(max(page, 1)))
        ]
        return components.url!
    }

    private func dedupe(_ sales: [AuctionSale]) -> [AuctionSale] {
        var seen = Set<String>()
        return sales.filter { seen.insert($0.id).inserted }
    }
}

struct EbayLoginSheet: View {
    var keyword: String
    var cardName: String
    var onSales: ([AuctionSale]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("eBay sold listings")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Sign in here, or paste the eBay cookie header in Settings. Sold listings, including PSA 10s, load after that.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            EbayWebRepresentable()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .padding(16)
        .preferredColorScheme(.dark)
        .onAppear {
            EbaySoldSearch.shared.startSignIn(keyword: keyword, cardName: cardName) { sales in
                onSales(sales)
                dismiss()
            }
        }
        .onDisappear {
            EbaySoldSearch.shared.cancelSignIn()
        }
    }
}

private struct EbayWebRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        EbaySoldSearch.shared.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
