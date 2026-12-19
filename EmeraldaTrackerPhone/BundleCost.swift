import Foundation

struct BundleLine: Identifiable, Hashable {
    var id = UUID()
    var card: RemoteCard
    var variant: String
    var quantity: Int
    var estimate: Double?
    var condition: String? = nil
    var grade: String? = nil

    var publishedMarket: Double? {
        let market = card.priceMap[variant]?.market ?? 0
        return market > 0 ? market : nil
    }

    var marketEach: Double? {
        if SlabGrade.resolve(grade) != .raw {
            if let estimate, estimate > 0 { return estimate }
            return nil
        }
        if let estimate, estimate > 0 { return estimate }
        if let publishedMarket { return publishedMarket }
        return nil
    }
}

enum BundleCost {
    struct Share: Hashable {
        var id: UUID
        var quantity: Int
        var marketEach: Double
    }

    struct Result: Hashable {
        var id: UUID
        var unitCost: Double
        var lineCost: Double
        var lineMarket: Double
    }

    static func allocate(lines: [Share], paid: Double) -> [Result]? {
        guard paid >= 0, !lines.isEmpty else { return nil }
        guard lines.allSatisfy({ $0.quantity > 0 && $0.marketEach > 0 }) else { return nil }
        let market = lines.reduce(0.0) { $0 + $1.marketEach * Double($1.quantity) }
        guard market > 0 else { return nil }
        let paidCents = Int((paid * 100).rounded())
        let exact = lines.map { line in
            Double(paidCents) * line.marketEach * Double(line.quantity) / market
        }
        var cents = exact.map { Int($0.rounded(.down)) }
        var leftover = paidCents - cents.reduce(0, +)
        let order = exact.enumerated().sorted { lhs, rhs in
            let left = lhs.element - Double(cents[lhs.offset])
            let right = rhs.element - Double(cents[rhs.offset])
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }
        var cursor = 0
        while leftover > 0 {
            cents[order[cursor % order.count].offset] += 1
            leftover -= 1
            cursor += 1
        }
        return zip(lines, cents).map { line, lineCents in
            let lineCost = Double(lineCents) / 100
            return Result(
                id: line.id,
                unitCost: lineCost / Double(line.quantity),
                lineCost: lineCost,
                lineMarket: line.marketEach * Double(line.quantity)
            )
        }
    }
}

enum BundlePay {
    static func amount(market: Double, percent: Double) -> Double {
        guard market > 0, percent > 0 else { return 0 }
        let clamped = min(percent, 300)
        let cents = Int((market * clamped / 100 * 100).rounded())
        return Double(max(cents, 0)) / 100
    }
}
