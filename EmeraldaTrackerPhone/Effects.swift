import Charts
import SwiftUI

// MARK: Loading shimmer

struct Shimmer: ViewModifier {
    var active: Bool = true
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                if active {
                    GeometryReader { geometry in
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.10), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geometry.size.width * 0.6)
                        .offset(x: phase * geometry.size.width * 1.6)
                    }
                    .allowsHitTesting(false)
                    .clipped()
                }
            }
            .onAppear {
                guard active else { return }
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}

/// Grey placeholder block that shimmers while content loads.
struct SkeletonBlock: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var radius: CGFloat = 6

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.surface2)
            .frame(width: width, height: height)
            .modifier(Shimmer())
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: Appear animation

/// Fades and slides a view up when it first appears, delayed by its position in a list.
struct StaggeredAppear: ViewModifier {
    var index: Int
    var step: Double = 0.025
    var cap: Int = 18
    @State private var shown: Bool

    init(index: Int, step: Double = 0.025, cap: Int = 18) {
        self.index = index
        self.step = step
        self.cap = cap
        _shown = State(initialValue: index > cap)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .scaleEffect(shown ? 1 : 0.985, anchor: .top)
            .onAppear {
                guard !shown else { return }
                // Only the first screenful animates in; rows that scroll in later just appear.
                guard index <= cap else {
                    shown = true
                    return
                }
                let delay = Double(index) * step
                withAnimation(Motion.smooth.delay(delay)) { shown = true }
            }
    }
}

extension View {
    func shimmer(_ active: Bool = true) -> some View { modifier(Shimmer(active: active)) }

    func appear(_ index: Int = 0, step: Double = 0.025) -> some View {
        modifier(StaggeredAppear(index: index, step: step))
    }
}

// MARK: Animated money

/// A money amount that rolls its digits when it changes.
struct RollingMoney: View {
    var value: Double
    var size: CGFloat
    var weight: Font.Weight = .semibold
    var signed = false
    var color: Color = Theme.text

    var body: some View {
        Text(signed ? Money.signedUSD(value) : Money.usd(value))
            .figure(size, weight: weight)
            .foregroundStyle(color)
            .contentTransition(.numericText(value: value))
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .animation(Motion.smooth, value: value)
    }
}

/// A rounded pill showing an up or down change with an arrow.
struct ChangeBadge: View {
    var amount: Double
    var ratio: Double?
    var compact = false

    var body: some View {
        let color = Theme.tone(amount)
        HStack(spacing: 4) {
            Image(systemName: amount > 0.004 ? "arrow.up.right" : (amount < -0.004 ? "arrow.down.right" : "arrow.right"))
                .font(.system(size: compact ? 9 : 11, weight: .bold))
            Text(Money.signedUSD(amount))
                .contentTransition(.numericText(value: amount))
            if let ratio {
                Text("(\(Money.signedPercent(ratio)))")
                    .opacity(0.85)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .figure(compact ? 11 : 13, weight: .semibold)
        .foregroundStyle(color)
        .padding(.horizontal, compact ? 6 : 9)
        .padding(.vertical, compact ? 2 : 4)
        .background(color.opacity(0.13), in: Capsule())
        .animation(Motion.smooth, value: amount)
    }
}

// MARK: Segmented pills with a sliding thumb

struct SlidingPills<Item: Hashable & Identifiable>: View {
    var items: [Item]
    var selection: Item
    var title: (Item) -> String
    var onSelect: (Item) -> Void
    @Namespace private var thumb

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(items) { item in
                    let selected = item == selection
                    Button {
                        guard !selected else { return }
                        SoundFX.shared.play(.select)
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) { onSelect(item) }
                    } label: {
                        Text(title(item))
                            .lineLimit(1)
                            .fixedSize()
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(selected ? Theme.ink : Theme.muted)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(minWidth: 36)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(Theme.gold.opacity(0.001))
                                        .glassEffect(.regular.tint(Theme.gold).interactive(), in: Capsule())
                                        .matchedGeometryEffect(id: "thumb", in: thumb)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .glassEffect(.regular, in: Capsule())
        }
    }
}

// MARK: Holographic card

/// Large card art that tilts toward the pointer with a moving holo sheen, like holding the card.
struct HoloCard<Content: View>: View {
    var maxTilt: Double = 11
    @ViewBuilder var content: () -> Content
    @State private var point = CGPoint(x: 0.5, y: 0.5)
    @State private var hovering = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            content()
                .frame(width: size.width, height: size.height)
                .overlay {
                    LinearGradient(
                        colors: [
                            .clear,
                            Color(red: 0.6, green: 1.0, blue: 0.9).opacity(0.16),
                            Color.white.opacity(0.22),
                            Color(red: 1.0, green: 0.75, blue: 0.95).opacity(0.14),
                            .clear
                        ],
                        startPoint: UnitPoint(x: point.x - 0.6, y: point.y - 0.6),
                        endPoint: UnitPoint(x: point.x + 0.6, y: point.y + 0.6)
                    )
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: size.width * 0.045, style: .continuous))
                .drawingGroup()
                .rotation3DEffect(
                    .degrees(hovering ? (0.5 - point.y) * maxTilt * 2 : 0),
                    axis: (x: 1, y: 0, z: 0),
                    perspective: 0.6
                )
                .rotation3DEffect(
                    .degrees(hovering ? (point.x - 0.5) * maxTilt * 2 : 0),
                    axis: (x: 0, y: 1, z: 0),
                    perspective: 0.6
                )
                .scaleEffect(hovering ? 1.03 : 1)
                .shadow(color: .black.opacity(hovering ? 0.5 : 0.35), radius: hovering ? 18 : 12, y: hovering ? 14 : 8)
                .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.8), value: point)
                .animation(Motion.bouncy, value: hovering)
                #if os(iOS)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            point = CGPoint(
                                x: (min(1, max(0, value.location.x / max(size.width, 1))) * 40).rounded() / 40,
                                y: (min(1, max(0, value.location.y / max(size.height, 1))) * 40).rounded() / 40
                            )
                            if !hovering { hovering = true }
                        }
                        .onEnded { _ in
                            point = CGPoint(x: 0.5, y: 0.5)
                            hovering = false
                        }
                )
                #endif
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        // Snap to a fine grid so tiny pointer jitters don't redraw the card.
                        let next = CGPoint(
                            x: (min(1, max(0, location.x / max(size.width, 1))) * 40).rounded() / 40,
                            y: (min(1, max(0, location.y / max(size.height, 1))) * 40).rounded() / 40
                        )
                        if next != point { point = next }
                        if !hovering { hovering = true }
                    case .ended:
                        point = CGPoint(x: 0.5, y: 0.5)
                        hovering = false
                    }
                }
        }
    }
}

// MARK: Sparkline

/// A tiny price line drawn as one path. Much cheaper than a chart, so a long list stays smooth.
struct Sparkline: View {
    var values: [Double]
    var color: Color? = nil

    var body: some View {
        let first = values.first ?? 0
        let last = values.last ?? 0
        let tint = color ?? Theme.tone(last - first)
        Canvas { context, size in
            guard values.count >= 2, let low = values.min(), let high = values.max() else {
                var flat = Path()
                flat.move(to: CGPoint(x: 0, y: size.height / 2))
                flat.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(flat, with: .color(Theme.line), lineWidth: 1)
                return
            }
            let span = max(high - low, 0.0001)
            let step = size.width / CGFloat(values.count - 1)
            var line = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: CGFloat(index) * step,
                    y: 2 + (size.height - 4) * CGFloat(1 - (value - low) / span)
                )
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [tint.opacity(0.25), tint.opacity(0)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            ))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: Small badges

struct CountBadge: View {
    var count: Int

    var body: some View {
        Text("×\(count)")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.accentGradient, in: Capsule())
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
    }
}

struct Tag: View {
    var text: String
    var color: Color = Theme.muted

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
