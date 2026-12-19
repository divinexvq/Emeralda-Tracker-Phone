import SwiftUI

struct ResearchView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    private let suggestions = ["Charizard", "Umbreon", "Pikachu", "Mewtwo", "Lugia", "Gengar"]
    @State private var bundleBurstIDs: Set<String> = []

    var body: some View {
        @Bindable var session = session

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Research")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(Theme.text)
                    }
                    Spacer(minLength: 8)
                    if session.tradeOpen {
                        Button("View trade") { session.showTradeSheet() }
                            .buttonStyle(GoldButtonStyle())
                    } else if session.bundleOpen {
                        Button("View bundle") { session.showBundleSheet() }
                            .buttonStyle(GoldButtonStyle())
                    } else {
                        Button("Take trade") { session.openTrade() }
                            .buttonStyle(QuietButtonStyle())
                        Button("Add bundle") { session.openBundle() }
                            .buttonStyle(GoldButtonStyle())
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Theme.faint)
                    TextField("Search a card name or id", text: Binding(
                        get: { session.query },
                        set: { session.queryChanged($0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.text)
                    .onSubmit { session.submitSearch() }
                    if session.isSearching {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Theme.line, lineWidth: 1)
                )

                if session.query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
                    ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { name in
                            Button(name) { session.queryChanged(name) }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Theme.surface2)
                                .clipShape(Capsule())
                        }
                    }
                    }
                } else if let progress = session.searchProgress {
                    Text(progress)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.faint)
                } else if session.hasSearched && session.searchError == nil {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.totalCount > session.results.count
                             ? "\(session.results.count) of \(session.totalCount)"
                             : "\(session.results.count) \(session.results.count == 1 ? "card" : "cards")")
                        if !session.searchSummary.isEmpty {
                            Text(session.searchSummary)
                                .foregroundStyle(Theme.gold)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                }
            }
            .padding(16)
            .padding(.bottom, 8)

            if let error = session.searchError {
                Text(error)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.down)
                    .padding(.horizontal, 28)
                Spacer()
            } else if session.hasSearched && session.results.isEmpty && !session.isSearching {
                Text("No cards matched that search.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 28)
                Spacer()
            } else if session.results.isEmpty {
                Text("Try a name, or add a set, number, and rarity, such as Bulbasaur 151 166/165 Art Rare.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 28)
                Spacer()
            } else {
                List(selection: $session.selectedCardID) {
                    ForEach(session.results) { card in
                        researchRow(card)
                            .tag(card.id)
                            .listRowInsets(EdgeInsets(top: 3, leading: 20, bottom: 3, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .onAppear {
                                guard card.id == session.results.last?.id else { return }
                                session.loadMore()
                            }
                    }
                    if session.isLoadingMore {
                        HStack {
                            Spacer()
                            ProgressView().controlSize(.small)
                            Text("Loading more")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.faint)
                            Spacer()
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .safeAreaPadding(.bottom, 88)
                .modifier(RetractIslandOnScroll())
                .onChange(of: session.selectedCardID) { _, id in
                    guard let id, let card = session.results.first(where: { $0.id == id }) else { return }
                    session.detailCache[id] = card
                    session.rememberInventoryQuotes(using: library, cardIDs: [id])
                }
                .onAppear {
                    session.rememberInventoryQuotes(using: library, cardIDs: Set(session.results.map(\.id)))
                }
                .onChange(of: session.results.map(\.id).joined(separator: "|")) { _, _ in
                    session.rememberInventoryQuotes(using: library, cardIDs: Set(session.results.map(\.id)))
                }
            }
        }
        .background(Theme.bg)
    }

    private var addTitle: String {
        if session.tradeOpen { return "Take this" }
        return "Add"
    }

    @ViewBuilder
    private func researchRow(_ card: RemoteCard) -> some View {
        if session.tradeOpen {
            Button {
                session.addToTrade(card)
            } label: {
                resultRow(card, embeddedAction: false)
            }
            .buttonStyle(.plain)
        } else {
            resultRow(card, embeddedAction: true)
        }
    }

    private func resultRow(_ card: RemoteCard, embeddedAction: Bool) -> some View {
        let selected = session.selectedCardID == card.id
        let taking = session.tradeLines.contains { $0.card.id == card.id }
        let variant = VariantName.preferred(in: card.priceMap, rarity: card.rarity)
        let price = variant.flatMap { card.priceMap[$0]?.best }
        let owned = library.lots.filter { $0.cardID == card.id }.reduce(0) { $0 + $1.quantity }
        return HStack(spacing: 12) {
            if session.tradeOpen {
                Image(systemName: taking ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(taking ? Theme.gold : Theme.faint)
            }
            CardThumb(urlString: card.images?.small, width: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(card.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                if owned > 0 {
                    Text("\(owned) in inventory")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.gold)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(price.map(Money.usd) ?? "No price")
                    .figure(15, weight: .semibold)
                    .foregroundStyle(Theme.text)
                if let variant {
                    Text(VariantName.display(variant))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
            }
            .frame(width: 120, alignment: .trailing)
            if embeddedAction {
                let bursting = bundleBurstIDs.contains(card.id)
                Button {
                    if session.bundleOpen {
                        session.addToBundle(card)
                        bundleBurstIDs.insert(card.id)
                    } else {
                        session.beginAdd(card)
                    }
                } label: {
                    Text(addTitle)
                        .opacity(bursting ? 0 : 1)
                }
                .buttonStyle(GoldButtonStyle())
                .animation(.easeInOut(duration: 0.4), value: bursting)
                .overlay {
                    if bursting {
                        UploadCompleteBurst {
                            bundleBurstIDs.remove(card.id)
                        }
                        .padding(4)
                    }
                }
            } else {
                Text("Take this")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.gold)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(selected || taking ? Theme.goldDim : Color.clear)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(taking ? Theme.gold.opacity(0.75) : Color.clear, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
}
