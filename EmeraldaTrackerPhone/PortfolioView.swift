import Charts
import SwiftUI

struct PortfolioView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    var body: some View {
        let quote = session.price(for:)
        let totals = PortfolioMath.totals(lots: library.lots, sales: library.sales, quote: quote)
        let points = PortfolioMath.dailySeries(library.snapshots, in: session.chartRange)
        let growth = PortfolioMath.growth(of: points)
        let holdings = PortfolioMath.sorted(library.lots, by: .value, quote: quote).prefix(6)
        let recent = library.sales.sorted { $0.soldAt > $1.soldAt }.prefix(6)
        let collections = PortfolioMath.breakdown(collections: library.collections, lots: library.lots, quote: quote)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Portfolio")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(Theme.text)
                    }
                    Spacer()
                }

                if library.lots.isEmpty && library.sales.isEmpty {
                    EmptyState(
                        title: "Your inventory is empty",
                        message: "Search a card, add what you own, and this page will track value, cost, growth, and sales. Prices come from TCGPlayer.",
                        button: "Research cards"
                    ) {
                        session.section = .research
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: "Inventory value")
                        Text(Money.usd(totals.marketValue))
                            .figure(46, weight: .semibold)
                            .foregroundStyle(Theme.text)
                        growthLine(growth)
                        if totals.unpricedUnits > 0 {
                            Text("\(totals.unpricedUnits) \(totals.unpricedUnits == 1 ? "card is" : "cards are") missing a market price and counted at cost.")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.faint)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                        MetricTile(
                            label: "On hand",
                            value: "\(totals.units)",
                            detail: "\(totals.lots) \(totals.lots == 1 ? "lot" : "lots")"
                        )
                        MetricTile(
                            label: "Cost basis",
                            value: Money.usd(totals.costBasis),
                            detail: "What the cards on hand cost"
                        )
                        MetricTile(
                            label: "Unrealized",
                            value: Money.signedUSD(totals.unrealized),
                            detail: totals.unrealizedRatio.map(Money.signedPercent) ?? "No priced cards yet",
                            valueColor: tone(totals.unrealized),
                            detailColor: tone(totals.unrealized)
                        )
                        MetricTile(
                            label: "Total sold",
                            value: Money.usd(totals.revenue),
                            detail: "\(totals.soldUnits) \(totals.soldUnits == 1 ? "card" : "cards")"
                        )
                        MetricTile(
                            label: "Realized profit",
                            value: Money.signedUSD(totals.realized),
                            detail: "Sale price minus what you paid",
                            valueColor: tone(totals.realized),
                            detailColor: tone(totals.realized)
                        )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Eyebrow(text: "Inventory growth")
                            Spacer()
                            HStack(spacing: 6) {
                                ForEach(ChartRange.allCases) { range in
                                    PillButton(title: range.title, selected: session.chartRange == range) {
                                        session.chartRange = range
                                    }
                                }
                            }
                        }
                        HStack {
                            Spacer()
                            legend
                        }
                        if points.count >= 2 {
                            ValueChart(points: points, range: session.chartRange)
                                .frame(height: 230)
                            Text("\(Money.signedUSD(growth.deltaValue)) value · \(signedCount(growth.deltaUnits)) cards over \(session.chartRange.title)")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.muted)
                        } else {
                            Text("Growth shows up after the next add, sale, or price refresh. Each change is kept so the line can start today.")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.muted)
                                .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                        }
                    }
                    .cardSurface()

                    HStack(alignment: .top, spacing: 16) {
                        panel(title: "Largest holdings") {
                            if holdings.isEmpty {
                                Text("Nothing on hand.")
                                    .foregroundStyle(Theme.muted)
                            } else {
                                ForEach(Array(holdings)) { lot in
                                    Button {
                                        session.selectedLotID = lot.id
                                        session.section = .inventory
                                    } label: {
                                        holdingRow(lot)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        panel(title: "Latest sales") {
                            if recent.isEmpty {
                                Text("No sales yet.")
                                    .foregroundStyle(Theme.muted)
                            } else {
                                ForEach(Array(recent)) { sale in
                                    Button {
                                        session.selectedSaleID = sale.id
                                        session.section = .sold
                                    } label: {
                                        saleRow(sale)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "Collections")
                        ForEach(collections) { row in
                            Button {
                                session.collectionFilter = row.id.uuidString
                                session.section = .inventory
                            } label: {
                                HStack {
                                    Text(row.name)
                                        .foregroundStyle(Theme.text)
                                    Spacer()
                                    Text("\(row.units) on hand")
                                        .foregroundStyle(Theme.muted)
                                    Text(Money.usd(row.value))
                                        .figure(13, weight: .semibold)
                                        .foregroundStyle(Theme.text)
                                        .frame(width: 110, alignment: .trailing)
                                }
                                .font(.system(size: 13))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .cardSurface()

                    Text("TCGPlayer prices load when you search or refresh, and they are not saved on this Mac. Inventory, what you paid, and sales stay in a local file.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .padding(.bottom, 88)
        }
        .background(Theme.bg)
    }

    private var legend: some View {
        HStack(spacing: 12) {
            labelDot(Theme.gold, "Value")
            labelDot(Color.white.opacity(0.45), "Cost")
        }
    }

    private func labelDot(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.muted)
        }
    }

    private func growthLine(_ growth: GrowthSummary) -> some View {
        Group {
            if growth.hasHistory {
                let percent = growth.percent.map { " (" + Money.signedPercent($0) + ")" } ?? ""
                Text(Money.signedUSD(growth.deltaValue) + percent + " · " + session.chartRange.title)
                    .figure(14, weight: .medium)
                    .foregroundStyle(tone(growth.deltaValue))
            } else {
                Text("Change over \(session.chartRange.title) appears after another value update.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
            }
        }
    }

    private func tone(_ value: Double) -> Color {
        if value > 0.004 { return Theme.up }
        if value < -0.004 { return Theme.down }
        return Theme.muted
    }

    private func signedCount(_ value: Int) -> String {
        if value > 0 { return "+\(value)" }
        return "\(value)"
    }

    private func panel<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func holdingRow(_ lot: Lot) -> some View {
        HStack(spacing: 10) {
            CardThumb(urlString: lot.imageSmall, width: 32, grade: lot.grade)
            VStack(alignment: .leading, spacing: 2) {
                Text(lot.name)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text("\(lot.quantity) · \(VariantName.display(lot.variant))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.usd(PortfolioMath.value(lot, quote: session.price(for: lot))))
                    .figure(13, weight: .semibold)
                    .foregroundStyle(Theme.text)
                GainText(amount: PortfolioMath.gainAmount(lot, quote: session.price(for: lot)), ratio: nil)
                    .font(.system(size: 11))
            }
        }
    }

    private func saleRow(_ sale: SaleRecord) -> some View {
        HStack(spacing: 10) {
            CardThumb(urlString: sale.imageSmall, width: 32, grade: sale.grade)
            VStack(alignment: .leading, spacing: 2) {
                Text(sale.name)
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
                    .foregroundStyle(tone(sale.profit))
            }
        }
    }
}

struct ValueChart: View {
    var points: [ChartDay]
    var range: ChartRange

    var body: some View {
        let rate = CurrencyStore.shared.fromUSD(1)
        let stride = range.days == 7 ? 1 : (range.days == 30 ? 5 : 15)
        Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    y: .value("Amount", point.marketValue * rate),
                    series: .value("Series", "Value")
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(
                    LinearGradient(
                        colors: [Theme.gold.opacity(0.34), Theme.gold.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Amount", point.marketValue * rate),
                    series: .value("Series", "Value")
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(Theme.gold)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(
                    x: .value("Date", last.date),
                    y: .value("Amount", last.marketValue * rate)
                )
                .foregroundStyle(Theme.gold)
                .symbolSize(36)
            }
            ForEach(points) { point in
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Amount", point.costBasis * rate),
                    series: .value("Series", "Cost")
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(Color.white.opacity(0.38))
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 4]))
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartPlotStyle { plot in
            plot.padding(.top, 12)
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: stride)) { _ in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .foregroundStyle(Theme.faint)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel(format: .currency(code: CurrencyStore.shared.displayCode).precision(.fractionLength(0)))
                    .foregroundStyle(Theme.faint)
            }
        }
    }
}
