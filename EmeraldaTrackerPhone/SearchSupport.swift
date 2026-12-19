import Foundation

struct SearchSuggestion: Identifiable, Hashable {
    enum Kind: String {
        case pokemon, set, owned, recent

        var symbol: String {
            switch self {
            case .pokemon: "sparkle"
            case .set: "square.stack.3d.down.right"
            case .owned: "checkmark.seal"
            case .recent: "clock.arrow.circlepath"
            }
        }
    }

    var kind: Kind
    var title: String
    var detail: String

    var id: String { kind.rawValue + "|" + title }
}

enum EditDistance {
    /// Edit distance with an early exit once it passes `limit`.
    static func distance(_ a: String, _ b: String, limit: Int = .max) -> Int {
        let left = Array(a)
        let right = Array(b)
        if abs(left.count - right.count) > limit { return limit + 1 }
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }
        var previous = Array(0...right.count)
        var current = [Int](repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            var rowBest = current[0]
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowBest = min(rowBest, current[j])
            }
            if rowBest > limit { return limit + 1 }
            swap(&previous, &current)
        }
        return previous[right.count]
    }
}
