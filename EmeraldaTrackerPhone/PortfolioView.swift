import Charts
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct PortfolioView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var store = PriceHistoryStore.shared
    @AppStorage("PokemonTracker.curveMode") private var modeRaw = CurveMode.sinceAdded.rawValue
    @State private var curve: [ChartDay]?
    @State private var movers: [Mover] = []
    @State private var loadingHistory = false

    private var mode: CurveMode { CurveMode(rawValue: modeRaw) ?? .sinceAdded }

    var body: some View {
        let quote = session.price(for:)
        let totals = PortfolioMath.totals(lots: library.lots, sales: library.sales, quote: quote)
        let fallback = PortfolioMath.dailySeries(library.snapshots, in: session.chartRange)
        let points = curve ?? fallback
        let holdings = Array(PortfolioMath.sorted(library.lots, by: .value, quote: quote).prefix(8))
        let recent = Array(library.sales.sorted { $0.soldAt > $1.soldAt }.prefix(6))
        let collections = PortfolioMath.breakdown(collections: library.collections, lots: library.lots, quote: quote)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {

                if library.lots.isEmpty && library.sales.isEmpty {
                    EmptyState(
                        title: "Start your collection",
                        message: "Search any card, add what you own, and this page tracks its value every day with TCGplayer price history — gains, losses, and your biggest movers.",
                        button: "Search cards",
                        symbol: "rectangle.stack.badge.plus"
                    ) {
                        session.section = .research
                    }
                    .appear(1)
                } else {
                    PortfolioHero(
                        points: points,
                        currentValue: totals.marketValue,
                        range: session.chartRange,
                        mode: mode,
                        fromHistory: curve != nil,
                        loading: loadingHistory,
                        progress: historyProgress,
                        unpricedUnits: totals.unpricedUnits,
                        onRange: { session.chartRange = $0 },
                        onMode: { modeRaw = $0.rawValue }
                    )
                    .appear(0)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
                        MetricTile(label: "On hand", value: "\(totals.units)", detail: "\(totals.lots) \(totals.lots == 1 ? "lot" : "lots")", symbol: "square.stack.3d.up.fill")
                        MetricTile(label: "Cost basis", value: Money.usd(totals.costBasis), detail: "What the cards on hand cost", symbol: "dollarsign.circle.fill")
                        MetricTile(
                            label: "Unrealized",
                            value: Money.signedUSD(totals.unrealized),
                            detail: totals.unrealizedRatio.map(Money.signedPercent) ?? "No priced cards yet",
                            valueColor: Theme.tone(totals.unrealized),
                            detailColor: Theme.tone(totals.unrealized),
                            symbol: "chart.line.uptrend.xyaxis"
                        )
                        MetricTile(label: "Total sold", value: Money.usd(totals.revenue), detail: "\(totals.soldUnits) \(totals.soldUnits == 1 ? "card" : "cards")", symbol: "cart.fill")
                        MetricTile(
                            label: "Realized profit",
                            value: Money.signedUSD(totals.realized),
                            detail: "Sale price minus what you paid",
                            valueColor: Theme.tone(totals.realized),
                            detailColor: Theme.tone(totals.realized),
                            symbol: "banknote.fill"
                        )
                    }
                    .appear(1)

                    if !movers.isEmpty {
                        moversSection.appear(2)
                    }

                    if !holdings.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Eyebrow(text: "Top holdings")
                                Spacer()
                                Button("See all") {
                                    session.section = .inventory
                                }
                                .buttonStyle(TapButtonStyle())
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.gold)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 10)], spacing: 12) {
                                ForEach(Array(holdings.enumerated()), id: \.element.id) { index, lot in
                                    HoldingTile(lot: lot, quote: session.price(for: lot)) {
                                        SoundFX.shared.play(.select)
                                        session.selectedLotID = lot.id
                                        session.section = .inventory
                                    }
                                    .appear(index + 3, step: 0.03)
                                }
                            }
                        }
                        .cardSurface(padding: 16, radius: 18)
                        .appear(3)
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        collectionsPanel(collections, total: totals.marketValue)
                        salesPanel(recent)
                    }
                    .appear(4)

                    Text("Values use TCGplayer market prices. The line is rebuilt from TCGplayer’s price history for each card you hold, so it has a real shape from day one. Graded cards and cards with your own price stay at the price you set.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .refreshable { await session.refreshAll(using: library) }
        .background(ScreenBackground())
        .navigationTitle("Portfolio")
        .navigationSubtitle(session.isRefreshing ? (session.refreshLabel ?? "Refreshing prices…") : greeting)
        .toolbar { AppToolbar(session: session, library: library) }
        .task(id: curveKey(totals.marketValue)) {
            await rebuild()
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Portfolio")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.text)
                Text(session.isRefreshing ? (session.refreshLabel ?? "Refreshing…") : greeting)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            Button {
                Task { await session.refreshAll(using: library) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.pulse, isActive: session.isRefreshing)
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(session.isRefreshing || library.lots.isEmpty)
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let part = hour < 12 ? "Good morning" : (hour < 18 ? "Good afternoon" : "Good evening")
        return part
    }

    private var historyProgress: (done: Int, total: Int) {
        let range = PortfolioHistory.historyRange(for: session.chartRange)
        let ids = Set(library.lots.filter(PortfolioHistory.traceable).map(\.cardID))
        let done = ids.filter { store.cached($0, range) != nil }.count
        return (done, ids.count)
    }

    // MARK: Movers

    private var moversSection: some View {
        let gainers = movers.filter { $0.change > 0.004 }.sorted { $0.change > $1.change }.prefix(5)
        let losers = movers.filter { $0.change < -0.004 }.sorted { $0.change < $1.change }.prefix(5)
        return VStack(alignment: .leading, spacing: 12) {
            moverColumn(title: "Biggest gains", symbol: "arrow.up.right.circle.fill", tint: Theme.up, rows: Array(gainers), empty: "Nothing went up over the \(session.chartRange.longTitle).")
            moverColumn(title: "Biggest drops", symbol: "arrow.down.right.circle.fill", tint: Theme.down, rows: Array(losers), empty: "Nothing went down over the \(session.chartRange.longTitle).")
        }
    }

    private func moverColumn(title: String, symbol: String, tint: Color, rows: [Mover], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                Eyebrow(text: title)
                Spacer()
                Text(session.chartRange.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.faint)
            }
            if rows.isEmpty {
                Text(empty)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 6)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, mover in
                    Button {
                        SoundFX.shared.play(.select)
                        session.selectedLotID = mover.lot.id
                        session.section = .inventory
                    } label: {
                        HStack(spacing: 10) {
                            CardThumb(urlString: mover.lot.imageSmall, width: 30, grade: mover.lot.grade)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mover.lot.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text("\(Money.usd(mover.startPrice)) → \(Money.usd(mover.nowPrice))\(mover.lot.quantity > 1 ? " · ×\(mover.lot.quantity)" : "")")
                                    .font(.system(size: 11, design: .rounded))
                                    .foregroundStyle(Theme.faint)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Money.signedUSD(mover.change))
                                    .figure(13, weight: .semibold)
                                    .foregroundStyle(tint)
                                if let ratio = mover.ratio {
                                    Text(Money.signedPercent(ratio))
                                        .figure(11, weight: .semibold)
                                        .foregroundStyle(tint)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(tint.opacity(0.13), in: Capsule())
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(radius: 10)
                    .appear(index, step: 0.04)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 16, radius: 18)
    }

    // MARK: Panels

    private func collectionsPanel(_ rows: [CollectionBreakdown], total: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Collections")
            ForEach(rows) { row in
                Button {
                    SoundFX.shared.play(.select)
                    session.collectionFilter = row.id.uuidString
                    session.section = .inventory
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Text("\(row.units) cards")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.faint)
                            Text(Money.usd(row.value))
                                .figure(13, weight: .semibold)
                                .foregroundStyle(Theme.text)
                                .frame(minWidth: 90, alignment: .trailing)
                        }
                        GeometryReader { geometry in
                            let share = total > 0 ? row.value / total : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.06))
                                Capsule()
                                    .fill(Theme.accentGradient)
                                    .frame(width: max(4, geometry.size.width * share))
                            }
                        }
                        .frame(height: 5)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight(radius: 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 16, radius: 18)
    }

    private func salesPanel(_ recent: [SaleRecord]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Latest sales")
            if recent.isEmpty {
                Text("No sales yet.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(recent) { sale in
                    Button {
                        SoundFX.shared.play(.select)
                        session.selectedSaleID = sale.id
                        session.section = .sold
                    } label: {
                        HStack(spacing: 10) {
                            CardThumb(urlString: sale.imageSmall, width: 30, grade: sale.grade)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sale.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(sale.soldAt.formatted(date: .abbreviated, time: .omitted))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.faint)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Money.usd(sale.revenue))
                                    .figure(13, weight: .semibold)
                                    .foregroundStyle(Theme.text)
                                Text(Money.signedUSD(sale.profit))
                                    .figure(11)
                                    .foregroundStyle(Theme.tone(sale.profit))
                            }
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(radius: 10)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(padding: 16, radius: 18)
    }

    // MARK: History

    private func curveKey(_ value: Double) -> String {
        let lots = library.lots.map { lot in
            "\(lot.id.uuidString.prefix(8))\(lot.quantity)\(lot.averageCost)\(lot.acquiredAt.timeIntervalSince1970)\(lot.condition ?? "")\(lot.grade ?? "")\(lot.priceOverride ?? -1)"
        }
        .joined()
        return "\(session.chartRange.rawValue)|\(modeRaw)|\(Int(value * 100))|\(lots.hashValue)"
    }

    private func rebuild() async {
        let range = session.chartRange
        let historyRange = PortfolioHistory.historyRange(for: range)
        compute(range: range, historyRange: historyRange)
        let ids = Array(Set(library.lots.filter(PortfolioHistory.traceable).map(\.cardID)))
        let missing = ids.filter { id in
            guard let hit = store.cached(id, historyRange) else { return true }
            return Date().timeIntervalSince(hit.fetchedAt) > historyRange.freshFor
        }
        guard !missing.isEmpty else { return }
        loadingHistory = true
        await store.loadMany(missing, historyRange)
        loadingHistory = false
        guard !Task.isCancelled else { return }
        withAnimation(Motion.smooth) {
            compute(range: range, historyRange: historyRange)
        }
    }

    private func compute(range: ChartRange, historyRange: HistoryRange) {
        let lots = library.lots
        let lookup: (String) -> CardHistory? = { store.cached($0, historyRange) }
        curve = PortfolioHistory.curve(
            lots: lots,
            range: range,
            mode: mode,
            history: lookup,
            japanese: { _ in nil },
            unitValueNow: { PortfolioMath.unitValue($0, quote: session.price(for: $0)) },
            snapshots: library.snapshots
        )
        movers = PortfolioHistory.movers(
            lots: lots,
            range: range,
            history: lookup,
            japanese: { _ in nil },
            unitMarketNow: { PortfolioMath.unitMarket($0, quote: session.price(for: $0)) }
        )
    }
}

// MARK: - Hero

/// Big value, change for the range, and the interactive chart. Hover the line to see any day.
private struct PortfolioHero: View {
    var points: [ChartDay]
    var currentValue: Double
    var range: ChartRange
    var mode: CurveMode
    var fromHistory: Bool
    var loading: Bool
    var progress: (done: Int, total: Int)
    var unpricedUnits: Int
    var onRange: (ChartRange) -> Void
    var onMode: (CurveMode) -> Void

    @State private var hover: ChartDay?

    var body: some View {
        let first = points.first
        let shownValue = hover?.marketValue ?? currentValue
        let base = first?.marketValue ?? 0
        let delta = shownValue - base
        let ratio = base > 0.009 ? delta / base : nil
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: hover == nil ? "Collection value" : hover!.date.formatted(date: .abbreviated, time: .omitted))
                RollingMoney(value: shownValue, size: 40, weight: .bold)
                    .shadow(color: Theme.gold.opacity(0.18), radius: 20)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 8) {
                    if points.count >= 2 {
                        ChangeBadge(amount: delta, ratio: ratio)
                        Text(hover == nil ? range.longTitle : "since \(first?.date.formatted(date: .abbreviated, time: .omitted) ?? "")")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                    } else {
                        Text("Your line appears once prices load.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                    }
                }
            }

            ZStack(alignment: .topLeading) {
                if points.count >= 2 {
                    PortfolioChart(points: points, range: range, hover: $hover)
                        .frame(height: 210)
                        .id("\(range.rawValue)|\(mode.rawValue)|\(fromHistory)")
                        .transition(.opacity)
                } else {
                    SkeletonBlock(height: 210, radius: 14)
                }
            }
            .animation(Motion.smooth, value: range)

            VStack(spacing: 8) {
                SlidingPills(items: ChartRange.allCases, selection: range, title: \.title, onSelect: onRange)
                SlidingPills(items: CurveMode.allCases, selection: mode, title: \.title, onSelect: onMode)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 14) {
                legendDot(Theme.gold, "Value")
                legendDot(Color.white.opacity(0.45), "Cost", dashed: true)
                Spacer()
                if loading && progress.total > 0 {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Loading price history \(progress.done) of \(progress.total)")
                            .contentTransition(.numericText())
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .transition(.opacity)
                } else if fromHistory {
                    Label("TCGplayer price history", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                } else if unpricedUnits > 0 {
                    Text("\(unpricedUnits) \(unpricedUnits == 1 ? "card has" : "cards have") no market price and count at cost.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
            }
            .animation(Motion.quick, value: loading)
        }
        .cardSurface(padding: 16, radius: 22)
    }

    private func legendDot(_ color: Color, _ title: String, dashed: Bool = false) -> some View {
        HStack(spacing: 6) {
            if dashed {
                Capsule().fill(color).frame(width: 12, height: 2)
            } else {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.muted)
        }
    }
}

struct PortfolioChart: View {
    var points: [ChartDay]
    var range: ChartRange
    @Binding var hover: ChartDay?
    @State private var reveal: CGFloat = 0

    var body: some View {
        let rate = CurrencyStore.shared.fromUSD(1)
        let values = points.flatMap { [$0.marketValue, $0.costBasis] }
        let low = (values.min() ?? 0) * rate
        let high = (values.max() ?? 0) * rate
        let pad = max((high - low) * 0.12, max(high * 0.02, 1))
        let baseline = max(0, low - pad)
        Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    yStart: .value("Base", baseline),
                    yEnd: .value("Value", point.marketValue * rate)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [Theme.gold.opacity(0.36), Theme.gold.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Value", point.marketValue * rate),
                    series: .value("Series", "Value")
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(Theme.gold)
                .lineStyle(StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            }
            ForEach(points) { point in
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Value", point.costBasis * rate),
                    series: .value("Series", "Cost")
                )
                .interpolationMethod(.stepEnd)
                .foregroundStyle(Color.white.opacity(0.32))
                .lineStyle(StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [4, 4]))
            }
            if let hover {
                RuleMark(x: .value("Date", hover.date))
                    .foregroundStyle(Color.white.opacity(0.28))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                PointMark(x: .value("Date", hover.date), y: .value("Value", hover.marketValue * rate))
                    .foregroundStyle(Theme.gold)
                    .symbolSize(90)
                PointMark(x: .value("Date", hover.date), y: .value("Value", hover.marketValue * rate))
                    .foregroundStyle(Color.white)
                    .symbolSize(22)
            } else if let last = points.last {
                PointMark(x: .value("Date", last.date), y: .value("Value", last.marketValue * rate))
                    .foregroundStyle(Theme.gold)
                    .symbolSize(60)
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: baseline...(high + pad))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: range == .d7 ? 7 : 5)) { _ in
                AxisGridLine().foregroundStyle(Theme.line.opacity(0.5))
                AxisValueLabel(format: range == .all || range == .d365 ? .dateTime.month(.abbreviated).year(.twoDigits) : .dateTime.month(.abbreviated).day())
                    .foregroundStyle(Theme.faint)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel(format: .currency(code: CurrencyStore.shared.displayCode).precision(.fractionLength(0)))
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
                if nearest?.date != hover?.date {
                    hover = nearest
                    #if os(iOS)
                    UISelectionFeedbackGenerator().selectionChanged()
                    #endif
                }
            }
        }
        .mask(alignment: .leading) {
            GeometryReader { geometry in
                Rectangle().frame(width: geometry.size.width * reveal)
            }
        }
        .onAppear {
            reveal = 0
            withAnimation(.easeOut(duration: 1.0)) { reveal = 1 }
        }
    }
}

// MARK: - Holding tile

private struct HoldingTile: View {
    var lot: Lot
    var quote: TCGPrice?
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        let value = PortfolioMath.value(lot, quote: quote)
        let gain = PortfolioMath.gainAmount(lot, quote: quote)
        let ratio = PortfolioMath.gainRatio(lot, quote: quote)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    CardThumb(urlString: lot.imageLarge.isEmpty ? lot.imageSmall : lot.imageLarge, width: 92, grade: lot.grade)
                        .frame(maxWidth: .infinity)
                        .shadow(color: .black.opacity(hovering ? 0.5 : 0.3), radius: hovering ? 14 : 6, y: hovering ? 8 : 3)
                    if lot.quantity > 1 {
                        CountBadge(count: lot.quantity)
                            .padding(4)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(lot.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(Money.usd(value))
                        .figure(14, weight: .bold)
                        .foregroundStyle(Theme.text)
                    if let gain {
                        Text("\(Money.signedUSD(gain))\(ratio.map { " · " + Money.signedPercent($0) } ?? "")")
                            .figure(11, weight: .semibold)
                            .foregroundStyle(Theme.tone(gain))
                            .lineLimit(1)
                    }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovering ? Color.white.opacity(0.05) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(hovering ? 1.03 : 1)
        .offset(y: hovering ? -3 : 0)
        .animation(Motion.snappy, value: hovering)
        .onHover { hovering = $0 }
    }
}

// Kept for any screen that still draws the simple value chart.
struct ValueChart: View {
    var points: [ChartDay]
    var range: ChartRange
    @State private var hover: ChartDay?

    var body: some View {
        PortfolioChart(points: points, range: range, hover: $hover)
    }
}
