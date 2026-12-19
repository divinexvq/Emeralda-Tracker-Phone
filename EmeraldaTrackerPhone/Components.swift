import UIKit
import SwiftUI

enum SlabArt {
    static let imageAspect: CGFloat = 1024.0 / 616.0
    static let windowX: CGFloat = 72.0 / 616.0
    static let windowY: CGFloat = 275.0 / 1024.0
    static let windowW: CGFloat = 473.0 / 616.0
    static let windowH: CGFloat = 664.0 / 1024.0

    static func image(for grade: SlabGrade) -> UIImage? {
        guard let name = grade.slabResource else { return nil }
        return images[name]
    }

    private static let images: [String: UIImage] = {
        var loaded: [String: UIImage] = [:]
        for grade in SlabGrade.allCases {
            guard let name = grade.slabResource,
                  let url = Bundle.main.url(forResource: name, withExtension: "png"),
                  let image = UIImage(contentsOfFile: url.path) else { continue }
            loaded[name] = image
        }
        return loaded
    }()
}

struct CardThumb: View {
    var urlString: String?
    var width: CGFloat = 44
    var grade: String? = nil

    private var height: CGFloat { width * 1.4 }

    var body: some View {
        if let slab = SlabArt.image(for: SlabGrade.resolve(grade)) {
            slabbed(slab)
        } else {
            rawCard
        }
    }

    private var rawCard: some View {
        cardFill
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(Theme.line, lineWidth: 1)
            )
    }

    private func slabbed(_ slab: UIImage) -> some View {
        let slabWidth = width / SlabArt.windowW
        let slabHeight = slabWidth * SlabArt.imageAspect
        let windowWidth = slabWidth * SlabArt.windowW
        let windowHeight = slabHeight * SlabArt.windowH
        return ZStack(alignment: .topLeading) {
            cardFill
                .frame(width: windowWidth, height: windowHeight)
                .clipShape(RoundedRectangle(cornerRadius: max(2, windowWidth * 0.02), style: .continuous))
                .offset(x: slabWidth * SlabArt.windowX, y: slabHeight * SlabArt.windowY)
            Image(uiImage: slab)
                .resizable()
                .interpolation(.high)
                .frame(width: slabWidth, height: slabHeight)
        }
        .frame(width: slabWidth, height: slabHeight)
    }

    private var cardFill: some View {
        AsyncImage(url: URL(string: urlString ?? "")) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.surface2)
            }
        }
    }
}

struct ConditionChooser: View {
    var value: CardCondition?
    var onChange: (CardCondition) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CardCondition.allCases, id: \.self) { item in
                Button {
                    onChange(item)
                } label: {
                    Text(item.shortName)
                        .font(.system(size: 12, weight: value == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .foregroundStyle(value == item ? Theme.text : Theme.muted)
                        .background {
                            if value == item {
                                Capsule().fill(Color.white.opacity(0.22))
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(.thinMaterial, in: Capsule())
    }
}

struct Eyebrow: View {
    var text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.05)
            .foregroundStyle(Theme.faint)
    }
}

struct MetricTile: View {
    var label: String
    var value: String
    var detail: String?
    var valueColor: Color = Theme.text
    var detailColor: Color = Theme.muted

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(text: label)
            Text(value)
                .figure(20, weight: .semibold)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(detailColor)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

struct GainText: View {
    var amount: Double?
    var ratio: Double?
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        if let amount {
            let color: Color = amount > 0.004 ? Theme.up : (amount < -0.004 ? Theme.down : Theme.muted)
            VStack(alignment: alignment, spacing: 1) {
                Text(Money.signedUSD(amount))
                    .foregroundStyle(color)
                if let ratio {
                    Text(Money.signedPercent(ratio))
                        .font(.system(size: 11))
                        .foregroundStyle(color)
                }
            }
        } else {
            Text("—")
                .foregroundStyle(Theme.faint)
        }
    }
}

struct PillButton: View {
    var title: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Theme.ink : Theme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? Theme.gold : Color.white.opacity(0.04))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct BannerBar: View {
    var banner: Banner

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(banner.text)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(banner.isError ? Theme.down : Theme.up)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.line, lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
}

struct EmptyState: View {
    var title: String
    var message: String
    var button: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: 460, alignment: .leading)
            if let button, let action {
                Button(button, action: action)
                    .buttonStyle(GoldButtonStyle())
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

struct PriceTable: View {
    var prices: [String: TCGPrice]
    var highlight: String?

    var body: some View {
        let keys = VariantName.sorted(Array(prices.keys))
        VStack(alignment: .leading, spacing: 10) {
            ForEach(keys, id: \.self) { key in
                let price = prices[key]
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(VariantName.display(key))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(key == highlight ? Theme.gold : Theme.text)
                        Spacer()
                        Text((price?.market ?? price?.best).map(Money.usd) ?? "—")
                            .figure(13, weight: .semibold)
                            .foregroundStyle(Theme.text)
                    }
                    Text("Low \(money(price?.low)) · Mid \(money(price?.mid)) · High \(money(price?.high))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
            }
        }
    }

    private func money(_ value: Double?) -> String {
        value.map(Money.usd) ?? "—"
    }
}

private struct RetractIslandKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var retractIsland: () -> Void {
        get { self[RetractIslandKey.self] }
        set { self[RetractIslandKey.self] = newValue }
    }
}

struct RetractIslandOnScroll: ViewModifier {
    @Environment(\.retractIsland) private var retractIsland

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        retractIsland()
                    }
                }
        } else {
            content
        }
    }
}
