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
        RemoteImage(url: URL(string: urlString ?? "")) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.surface2)
                .overlay(
                    Image(systemName: "photo")
                        .font(.system(size: max(8, width * 0.22)))
                        .foregroundStyle(Theme.faint.opacity(0.5))
                )
                .shimmer(urlString?.isEmpty == false)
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
    var symbol: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.gold.opacity(0.8))
                }
                Eyebrow(text: label)
            }
            Text(value)
                .figure(21, weight: .semibold)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(Motion.smooth, value: value)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(detailColor)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 14, radius: 14)
        .hoverLift(scale: 1.015, lift: 2)
    }
}

struct GainText: View {
    var amount: Double?
    var ratio: Double?
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        if let amount {
            let color = Theme.tone(amount)
            VStack(alignment: alignment, spacing: 1) {
                Text(Money.signedUSD(amount))
                    .foregroundStyle(color)
                if let ratio {
                    Text(Money.signedPercent(ratio))
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(color.opacity(0.85))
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
    @State private var hovering = false

    var body: some View {
        Button {
            SoundFX.shared.play(.select)
            withAnimation(Motion.snappy) { action() }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? Theme.ink : (hovering ? Theme.text : Theme.muted))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    if selected {
                        Capsule().fill(Theme.accentGradient)
                    } else {
                        Capsule().fill(Color.white.opacity(hovering ? 0.09 : 0.045))
                    }
                }
                .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.line, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

/// Floating toast at the top of the content area.
struct BannerBar: View {
    var banner: Banner

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill((banner.isError ? Theme.down : Theme.up).opacity(0.18))
                    .frame(width: 26, height: 26)
                Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(banner.isError ? Theme.down : Theme.up)
                    .symbolEffect(.bounce, value: banner.text)
            }
            Text(banner.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Theme.surface2.opacity(0.7), in: Capsule())
        .overlay(Capsule().strokeBorder((banner.isError ? Theme.down : Theme.gold).opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

struct EmptyState: View {
    var title: String
    var message: String
    var button: String?
    var symbol: String = "sparkles"
    var action: (() -> Void)?

    init(title: String, message: String, button: String? = nil, symbol: String = "sparkles", action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.button = button
        self.symbol = symbol
        self.action = action
    }

    @State private var float = false

    var body: some View {
        HStack(alignment: .center, spacing: 22) {
            ZStack {
                Circle()
                    .fill(Theme.goldDim)
                    .frame(width: 78, height: 78)
                    .blur(radius: float ? 6 : 2)
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.accentGradient)
                    .offset(y: float ? -3 : 3)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { float = true }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.text)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: 480, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let button, let action {
                    Button(button, action: action)
                        .buttonStyle(GoldButtonStyle())
                        .padding(.top, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 22, radius: 18)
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
