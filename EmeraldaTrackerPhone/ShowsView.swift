import SwiftUI

struct ShowActivityLine: Identifiable {
    var id: String
    var date: Date
    var kind: String
    var title: String
    var subtitle: String
    var trailing: String
    var trailingColor: Color
    var saleID: UUID?
}

struct ShowsView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    var body: some View {
        let selected = selectedShow
        VStack(alignment: .leading, spacing: 0) {
            if let selected {
                review(selected)
            } else {
                EmptyState(
                    title: "No shows yet",
                    message: "Start a session when you get to a vending show.",
                    button: "Start session"
                ) {
                    session.startShowSheet = true
                }
                .padding(16)
            }
        }
        .background(ScreenBackground())
        .onAppear {
            if session.selectedShowID == nil {
                session.selectedShowID = library.activeShow?.id ?? library.shows.first?.id
            }
        }
    }

    private var selectedShow: ShowSession? {
        if let id = session.selectedShowID, let show = library.shows.first(where: { $0.id == id }) {
            return show
        }
        return library.activeShow ?? library.shows.first
    }

    private func review(_ show: ShowSession) -> some View {
        let rows = library.sales.filter { $0.showID == show.id }.sorted { $0.soldAt > $1.soldAt }
        let combined = ShowMath.combined(rows)
        let collections = ShowMath.byCollection(rows)
        let activity = activityLines(show)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(show.name)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.text)
                        if !show.notes.isEmpty {
                            Text(show.notes)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.faint)
                        }
                    }
                    Spacer()
                    Button("View log") { session.showShowLog() }
                        .buttonStyle(QuietButtonStyle())
                    if show.isLive {
                        Button("End session") {
                            if let ended = library.endShow() {
                                session.selectedShowID = ended.id
                                let review = ShowMath.combined(library.sales.filter { $0.showID == ended.id })
                                session.showBanner("Ended \(ended.name). Sold \(Money.usd(review.revenue)), made \(Money.signedUSD(review.profit)).")
                            }
                        }
                        .buttonStyle(GoldButtonStyle())
                    } else if library.activeShow == nil {
                        Button("Resume session") {
                            if let resumed = library.resumeShow(id: show.id) {
                                session.selectedShowID = resumed.id
                                session.showBanner("Resumed \(resumed.name).")
                            }
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                }

                Text("All collections")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                    MetricTile(label: "Sold", value: Money.usd(combined.revenue), detail: "\(combined.saleCount) \(combined.saleCount == 1 ? "sale" : "sales")")
                    MetricTile(
                        label: "Made",
                        value: Money.signedUSD(combined.profit),
                        detail: "After the cost of those cards",
                        valueColor: combined.profit >= 0 ? Theme.up : Theme.down,
                        detailColor: Theme.muted
                    )
                    MetricTile(label: "Cost", value: Money.usd(combined.cost), detail: "What those cards cost you")
                    MetricTile(label: "Cards", value: "\(combined.units)", detail: "Copies sold at this show")
                }

                Text("Collections")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                if collections.isEmpty {
                    Text(show.isLive
                         ? "No sales yet. Mark a card sold from Inventory and it lands in this show."
                         : "No sales were recorded during this show.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                } else {
                    VStack(spacing: 8) {
                        ForEach(collections) { bucket in
                            collectionRow(bucket)
                        }
                    }
                }

                Text("Log")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                if activity.isEmpty {
                    Text(show.isLive
                         ? "Nothing logged yet. A sale, a buy, or a trade while this session is open lands here."
                         : "Nothing was recorded during this show.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                } else {
                    VStack(spacing: 6) {
                        ForEach(activity) { line in
                            if let saleID = line.saleID {
                                Button {
                                    session.selectedSaleID = saleID
                                    session.section = .sold
                                } label: {
                                    activityRow(line)
                                }
                                .buttonStyle(.plain)
                            } else {
                                activityRow(line)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func collectionRow(_ bucket: ShowBucket) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(bucket.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("\(bucket.units) \(bucket.units == 1 ? "card" : "cards") · \(bucket.saleCount) \(bucket.saleCount == 1 ? "sale" : "sales")")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.usd(bucket.revenue))
                    .figure(14, weight: .semibold)
                Text(Money.signedUSD(bucket.profit))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(bucket.profit >= 0 ? Theme.up : Theme.down)
            }
        }
        .padding(12)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func activityLines(_ show: ShowSession) -> [ShowActivityLine] {
        var lines: [ShowActivityLine] = library.sales.compactMap { sale in
            guard sale.showID == show.id, sale.notes != "Trade" else { return nil }
            return ShowActivityLine(
                id: "sale-\(sale.id.uuidString)",
                date: sale.soldAt,
                kind: "Sold",
                title: sale.name,
                subtitle: "\(sale.collectionName) · \(sale.quantity) × \(Money.usd(sale.unitPrice))",
                trailing: Money.signedUSD(sale.profit),
                trailingColor: sale.profit >= 0 ? Theme.up : Theme.down,
                saleID: sale.id
            )
        }
        for event in library.events where event.showID == show.id {
            let kind = event.kind == "trade" ? "Trade" : "Bought"
            let detail = event.detail.isEmpty ? event.collectionName : "\(event.collectionName) · \(event.detail)"
            lines.append(ShowActivityLine(
                id: "event-\(event.id.uuidString)",
                date: event.date,
                kind: kind,
                title: event.title,
                subtitle: detail,
                trailing: event.kind == "trade" ? Money.signedUSD(event.amount) : Money.usd(event.amount),
                trailingColor: event.kind == "trade" ? (event.amount >= 0 ? Theme.up : Theme.down) : Theme.text,
                saleID: nil
            ))
        }
        return lines.sorted { $0.date > $1.date }
    }

    private func activityRow(_ line: ShowActivityLine) -> some View {
        HStack(spacing: 10) {
            Text(line.kind)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(kindColor(line.kind))
                .clipShape(Capsule())
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(line.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(line.trailing)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(line.trailingColor)
        }
        .padding(8)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func kindColor(_ kind: String) -> Color {
        switch kind {
        case "Sold": Theme.gold
        case "Trade": Theme.up
        default: Theme.surface2
        }
    }

}

struct ShowLogSheet: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Show log")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                if library.activeShow == nil {
                    Button("Start") { session.startShowSheet = true }
                        .buttonStyle(GoldButtonStyle())
                }
            }
            if library.shows.isEmpty {
                Text("No shows yet.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.faint)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(library.shows) { show in
                            logRow(show)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(ScreenBackground())
        .preferredColorScheme(.dark)
    }

    private func logRow(_ show: ShowSession) -> some View {
        let selected = session.selectedShowID == show.id || (session.selectedShowID == nil && library.activeShow?.id == show.id)
        let review = ShowMath.combined(library.sales.filter { $0.showID == show.id })
        return Button {
            session.selectedShowID = show.id
            session.hideShowLog()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(show.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if show.isLive {
                        Text("Live")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.gold)
                            .clipShape(Capsule())
                    }
                }
                Text("\(Money.usd(review.revenue)) sold · \(Money.signedUSD(review.profit))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(review.profit >= 0 ? Theme.up : Theme.down)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.goldDim : Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct StartShowSheet: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var notes = ""

    init() {
        _name = State(initialValue: "Show")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Start session")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.text)
            TextField("Show name", text: $name)
                .textFieldStyle(.roundedBorder)
            TextField("Notes", text: $notes)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(QuietButtonStyle())
                Button("Start session") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let show = library.startShow(name: trimmed, notes: notes) else { return }
                    session.selectedShowID = show.id
                    session.section = .shows
                    session.showBanner("Started \(show.name).")
                    dismiss()
                }
                .buttonStyle(GoldButtonStyle(enabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .preferredColorScheme(.dark)
    }
}
