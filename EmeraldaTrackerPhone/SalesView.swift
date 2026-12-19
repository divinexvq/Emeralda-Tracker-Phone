import SwiftUI

struct SalesView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    var body: some View {
        @Bindable var session = session
        let rows = visibleSales
        let all = library.totals

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sold")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.text)
                    }
                    Spacer()
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    MetricTile(label: "Total sold", value: Money.usd(all.revenue), detail: "All sales")
                    MetricTile(
                        label: "Realized profit",
                        value: Money.signedUSD(all.realized),
                        detail: "After the cost of those cards",
                        valueColor: all.realized >= 0 ? Theme.up : Theme.down,
                        detailColor: all.realized >= 0 ? Theme.up : Theme.down
                    )
                    MetricTile(
                        label: "Cards sold",
                        value: "\(all.soldUnits)",
                        detail: "\(library.sales.count) \(library.sales.count == 1 ? "sale" : "sales")"
                    )
                    MetricTile(
                        label: "Average sale",
                        value: all.averageSale.map(Money.usd) ?? "—",
                        detail: "Revenue per card"
                    )
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.faint)
                    TextField("Filter sales", text: $session.soldQuery)
                        .textFieldStyle(.plain)
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(16)
            .padding(.bottom, 0)

            if library.sales.isEmpty {
                EmptyState(
                    title: "No sales yet",
                    message: "Mark a lot sold from Inventory. The copies come off the shelf, and the money, cost, and profit land here.",
                    button: "Go to inventory"
                ) {
                    session.section = .inventory
                }
                .padding(16)
                Spacer()
            } else if rows.isEmpty {
                Text("No sales match this filter.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(16)
                Spacer()
            } else {
                if !session.soldQuery.isEmpty {
                    Text("\(rows.count) \(rows.count == 1 ? "sale" : "sales")")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.faint)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { sale in
                            Button {
                                session.selectedSaleID = sale.id
                            } label: {
                                saleRow(sale)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 88)
                }
            }
        }
        .background(ScreenBackground())
    }

    private var visibleSales: [SaleRecord] {
        let query = session.soldQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows = library.sales.sorted { $0.soldAt > $1.soldAt }
        guard !query.isEmpty else { return rows }
        return rows.filter { sale in
            sale.name.lowercased().contains(query)
                || sale.setName.lowercased().contains(query)
                || sale.number.lowercased().contains(query)
                || sale.collectionName.lowercased().contains(query)
        }
    }

    private func saleRow(_ sale: SaleRecord) -> some View {
        let selected = session.selectedSaleID == sale.id
        let color: Color = sale.profit > 0.004 ? Theme.up : (sale.profit < -0.004 ? Theme.down : Theme.muted)
        return HStack(spacing: 10) {
            CardThumb(urlString: sale.imageSmall, width: 36, grade: sale.grade)
            VStack(alignment: .leading, spacing: 2) {
                Text(sale.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(saleLine(sale))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.usd(sale.revenue))
                    .figure(13, weight: .semibold)
                    .foregroundStyle(Theme.text)
                Text(Money.signedUSD(sale.profit))
                    .figure(12, weight: .semibold)
                    .foregroundStyle(color)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(selected ? Theme.goldDim : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }

    private func saleLine(_ sale: SaleRecord) -> String {
        var parts = [
            sale.soldAt.formatted(date: .abbreviated, time: .omitted),
            sale.setName,
            VariantName.display(sale.variant)
        ]
        if let grade = sale.grade, !grade.isEmpty { parts.append(grade) }
        return parts.joined(separator: " · ")
    }
}
