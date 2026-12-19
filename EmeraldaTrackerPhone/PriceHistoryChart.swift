import Charts
import SwiftUI

/// Collectr-style price history for one card: hover to scrub, switch range, variant and condition.
struct PriceHistoryPanel: View {
    var cardID: String
    var variantKey: String?
    var condition: CardCondition = .nearMint
    var japanese: Bool?
    /// Shown as the latest price when the history has no bucket for today.
    var currentPrice: Double?

    @State private var store = PriceHistoryStore.shared
    @AppStorage("PokemonTracker.cardHistoryRange") private var rangeRaw = HistoryRange.quarter.rawValue
    @State private var pickedVariant: String?
    @State private var pickedCondition: String?
    @State private var hover: HistoryPoint?

    private var range: HistoryRange { HistoryRange(rawValue: rangeRaw) ?? .quarter }

    var body: some View {
        let history = store.cached(cardID, range)
        let series = selectedSeries(history)
        let points = series?.points ?? []
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center) {
                    Eyebrow(text: "Price history")
                    Spacer(minLength: 12)
                    rangePills
                }
                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Price history")
                    rangePills
                }
            }

            headline(points: points, series: series)

            ZStack {
                if points.count >= 2 {
                    HistoryChart(points: points, hover: $hover)
                        .frame(height: 170)
                        .id("\(cardID)|\(range.rawValue)|\(series?.id ?? "")")
                        .transition(.opacity)
                } else if store.isLoading(cardID, range) || history == nil && !store.didFail(cardID, range) {
                    SkeletonBlock(height: 170, radius: 12)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.system(size: 22))
                            .foregroundStyle(Theme.faint)
                        Text(store.didFail(cardID, range) ? "TCGplayer didn’t send a price history. Try again in a moment." : "No sales recorded in this range.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 170)
                }
            }
            .animation(Motion.smooth, value: points.count)

            if points.count >= 2 {
                VolumeStrip(points: points, hover: hover)
                    .frame(height: 26)
            }

            if let history, history.variants.count > 1 || conditions(history).count > 1 {
                HStack(spacing: 8) {
                    if history.variants.count > 1 {
                        Menu {
                            ForEach(history.variants, id: \.self) { variant in
                                Button(variant) {
                                    SoundFX.shared.play(.select)
                                    pickedVariant = variant
                                    pickedCondition = nil
                                }
                            }
                        } label: {
                            Label(series?.variant ?? "Variant", systemImage: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                    let options = conditions(history)
                    if options.count > 1 {
                        HStack(spacing: 2) {
                            ForEach(options, id: \.self) { name in
                                let short = CardCondition.resolve(name).shortName
                                let active = series?.condition == name
                                Button {
                                    SoundFX.shared.play(.select)
                                    withAnimation(Motion.snappy) { pickedCondition = name }
                                } label: {
                                    Text(short)
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .foregroundStyle(active ? Theme.ink : Theme.muted)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background {
                                            if active { Capsule().fill(Theme.accentGradient) }
                                        }
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(Color.white.opacity(0.045), in: Capsule())
                    }
                }
            }

            if let series {
                let sold = series.points.reduce(0) { $0 + $1.sold }
                Text("\(sold) sold on TCGplayer over the \(range.longTitle) · \(series.variant) · \(series.condition)\(series.language == "English" ? "" : " · \(series.language)")")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardSurface(padding: 14, radius: 16)
        .task(id: "\(cardID)|\(range.rawValue)") {
            await store.load(cardID, range)
        }
        .onChange(of: cardID) { _, _ in
            pickedVariant = nil
            pickedCondition = nil
            hover = nil
        }
    }

    private var rangePills: some View {
        SlidingPills(items: HistoryRange.allCases, selection: range, title: \.title) { next in
            rangeRaw = next.rawValue
            hover = nil
        }
    }

    @ViewBuilder
    private func headline(points: [HistoryPoint], series: HistorySeries?) -> some View {
        let first = points.first?.market
        // Only use the card's own price when the chart is for the same condition;
        // otherwise compare the chart with itself so the change is honest.
        let sameCondition = series.map { $0.condition == (pickedCondition ?? condition.rawValue) } ?? true
        let latest = (sameCondition ? currentPrice : nil) ?? points.last?.market
        let shown = hover?.market ?? latest
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let shown {
                    RollingMoney(value: shown, size: 24, weight: .bold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Text("—").figure(24, weight: .bold).foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 8)
                Text(hover.map { $0.date.formatted(date: .abbreviated, time: .omitted) } ?? range.longTitle.capitalized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            if let first, let shown, first > 0 {
                ChangeBadge(amount: shown - first, ratio: (shown - first) / first, compact: true)
            }
            if let series, !sameCondition {
                Label("No \(CardCondition.resolve(pickedCondition ?? condition.rawValue).shortName) sales in this range, so this shows \(CardCondition.resolve(series.condition).shortName).", systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.premium)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(Motion.quick, value: hover?.date)
    }

    private func selectedSeries(_ history: CardHistory?) -> HistorySeries? {
        guard let history else { return nil }
        let variant = pickedVariant
        if variant != nil || pickedCondition != nil {
            let pool = history.series.filter { (variant == nil || $0.variant == variant) && !$0.points.isEmpty }
            let wanted = pickedCondition ?? condition.rawValue
            if let match = pool.first(where: { $0.condition == wanted }) ?? pool.first(where: { $0.condition == CardCondition.nearMint.rawValue }) ?? pool.first {
                return match
            }
        }
        return history.best(variantKey: variantKey, condition: condition.rawValue, japanese: japanese)
    }

    private func conditions(_ history: CardHistory) -> [String] {
        let series = selectedSeries(history)
        return history.conditions(variant: series?.variant ?? "", language: series?.language)
    }
}

/// Line + gradient area with a hover cursor. Draws itself in from the left when it appears.
struct HistoryChart: View {
    var points: [HistoryPoint]
    @Binding var hover: HistoryPoint?
    @State private var reveal: CGFloat = 0

    var body: some View {
        let rate = CurrencyStore.shared.fromUSD(1)
        let rising = (points.last?.market ?? 0) >= (points.first?.market ?? 0)
        let tint = rising ? Theme.up : Theme.down
        let values = points.map(\.market)
        let low = (values.min() ?? 0) * rate
        let high = (values.max() ?? 0) * rate
        let pad = max((high - low) * 0.12, high * 0.01)
        Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    yStart: .value("Base", low - pad),
                    yEnd: .value("Price", point.market * rate)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [tint.opacity(0.32), tint.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Date", point.date), y: .value("Price", point.market * rate))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            if let hover {
                RuleMark(x: .value("Date", hover.date))
                    .foregroundStyle(Color.white.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(x: .value("Date", hover.date), y: .value("Price", hover.market * rate))
                    .foregroundStyle(tint)
                    .symbolSize(70)
                PointMark(x: .value("Date", hover.date), y: .value("Price", hover.market * rate))
                    .foregroundStyle(Color.white)
                    .symbolSize(18)
            } else if let last = points.last {
                PointMark(x: .value("Date", last.date), y: .value("Price", last.market * rate))
                    .foregroundStyle(tint)
                    .symbolSize(40)
            }
        }
        .chartYScale(domain: (low - pad)...(high + pad))
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .foregroundStyle(Theme.faint)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel(format: .currency(code: CurrencyStore.shared.displayCode).precision(.fractionLength(0...2)))
                    .foregroundStyle(Theme.faint)
            }
        }
        .chartOverlay { proxy in
            ChartScrubber(proxy: proxy) { date in
                guard let date else {
                    hover = nil
                    return
                }
                let nearest = points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                if nearest?.date != hover?.date { hover = nearest }
            }
        }
        .mask(alignment: .leading) {
            GeometryReader { geometry in
                Rectangle().frame(width: geometry.size.width * reveal)
            }
        }
        .onAppear {
            reveal = 0
            withAnimation(.easeOut(duration: 0.9)) { reveal = 1 }
        }
    }
}

/// Small bars of how many copies sold in each bucket.
struct VolumeStrip: View {
    var points: [HistoryPoint]
    var hover: HistoryPoint?

    var body: some View {
        Chart {
            ForEach(points) { point in
                BarMark(x: .value("Date", point.date), y: .value("Sold", point.sold))
                    .foregroundStyle(hover?.date == point.date ? Theme.gold : Theme.gold.opacity(0.28))
                    .cornerRadius(1.5)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .overlay(alignment: .topLeading) {
            if let hover {
                Text("\(hover.sold) sold")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.gold)
            }
        }
    }
}

/// Hover on a Mac or drag a finger on an iPhone to read any day off a chart.
struct ChartScrubber: View {
    var proxy: ChartProxy
    var onDate: (Date?) -> Void

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                #if os(iOS)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in onDate(date(at: value.location.x, in: geometry)) }
                        .onEnded { _ in onDate(nil) }
                )
                #else
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): onDate(date(at: location.x, in: geometry))
                    case .ended: onDate(nil)
                    }
                }
                #endif
        }
    }

    private func date(at x: CGFloat, in geometry: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        return proxy.value(atX: x - geometry[frame].origin.x)
    }
}
