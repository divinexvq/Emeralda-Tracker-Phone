import SwiftUI

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var islandOpen = false
    @State private var moreOpen = false
    @State private var showingSettings = false
    @State private var showingICloudLink = false
    @State private var bundleDetent: PresentationDetent = .medium
    @State private var tradeDetent: PresentationDetent = .medium
    @State private var showLogDetent: PresentationDetent = .medium

    var body: some View {
        @Bindable var session = session
        ZStack(alignment: .bottom) {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                if let banner = session.banner {
                    BannerBar(banner: banner)
                        .padding(.bottom, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onTapGesture { withAnimation(Motion.snappy) { session.banner = nil } }
                }
                section
                    .id(session.section)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            IslandBar(expanded: $islandOpen, moreOpen: $moreOpen)
                .padding(.bottom, 4)
                .zIndex(100)
                .allowsHitTesting(true)
        }
        .animation(Motion.smooth, value: session.section)
        .animation(Motion.bouncy, value: session.banner)
        .environment(\.retractIsland, retractIsland)
        .preferredColorScheme(.dark)
        .sheet(item: $session.addRequest) { request in
            NavigationStack {
                AddLotSheet(
                    request: request,
                    initialCollectionID: library.defaultCollectionID(preferring: session.collectionFilter)
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { session.addRequest = nil }
                    }
                }
            }
            .presentationDetents([.large])
        }
        .sheet(item: $session.sellRequest) { request in
            if let lot = library.lots.first(where: { $0.id == request.lotID }) {
                NavigationStack {
                    SellSheet(
                        lot: lot,
                        asking: ListPrice.storedUSD(
                            listPriceUSD: lot.listPrice,
                            marketUSD: PortfolioMath.unitMarket(lot, quote: session.price(for: lot)),
                            markupPercent: ListSettings.shared.markupPercent
                        )
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { session.sellRequest = nil }
                        }
                    }
                }
            }
        }
        .sheet(item: $session.removeRequest) { request in
            if let lot = library.lots.first(where: { $0.id == request.lotID }) {
                NavigationStack {
                    RemoveSheet(lot: lot)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { session.removeRequest = nil }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $session.startShowSheet) {
            NavigationStack { StartShowSheet() }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView(libraryPath: library.fileURL.path)
                    .environment(CurrencyStore.shared)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSettings = false } } }
            }
        }
        .sheet(isPresented: $showingICloudLink) {
            ICloudLinkSheet()
        }
        .sheet(isPresented: Binding(
            get: { session.selectedLotID != nil && session.section == .inventory && !session.tradeOpen && !session.tradeSheetVisible },
            set: { if !$0 { session.selectedLotID = nil } }
        )) {
            NavigationStack {
                InspectorView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { session.selectedLotID = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: Binding(
            get: { session.selectedCardID != nil && session.section == .research && !session.tradeSheetVisible && !session.bundleOpen },
            set: { if !$0 { session.selectedCardID = nil } }
        )) {
            NavigationStack {
                InspectorView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { session.selectedCardID = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: Binding(
            get: { session.selectedSaleID != nil && session.section == .sold },
            set: { if !$0 { session.selectedSaleID = nil } }
        )) {
            NavigationStack {
                InspectorView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { session.selectedSaleID = nil } } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: Binding(
            get: { session.bundleSheetVisible },
            set: { session.bundleSheetVisible = $0 }
        )) {
            NavigationStack {
                BundleColumn()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Hide") { session.hideBundleSheet() }
                        }
                    }
            }
            .presentationDetents([.medium, .large], selection: $bundleDetent)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationContentInteraction(.scrolls)
            .onAppear { bundleDetent = .medium }
        }
        .sheet(isPresented: Binding(
            get: { session.tradeSheetVisible },
            set: { session.tradeSheetVisible = $0 }
        )) {
            NavigationStack {
                TradeColumn()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Hide") { session.hideTradeSheet() }
                        }
                    }
            }
            .presentationDetents([.medium, .large], selection: $tradeDetent)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationContentInteraction(.scrolls)
            .onAppear { tradeDetent = .medium }
        }
        .task { await CurrencyStore.shared.refresh() }
        .onAppear {
            library.quoteFor = { lot in session.price(for: lot) }
            library.captureSnapshot()
            if let loadError = library.loadError {
                session.showBanner(loadError, error: true)
            }
            if TrackerStore.shouldOfferICloudLink {
                showingICloudLink = true
            }
        }
        .onChange(of: library.saveError) { _, message in
            if let message { session.showBanner(message, error: true) }
        }
        .onChange(of: moreOpen) { _, open in
            if open { showingSettings = false }
        }
        .sheet(isPresented: Binding(
            get: { session.showLogVisible },
            set: { session.showLogVisible = $0 }
        )) {
            NavigationStack {
                ShowLogSheet()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Hide") { session.hideShowLog() }
                        }
                    }
            }
            .presentationDetents([.medium, .large], selection: $showLogDetent)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationContentInteraction(.scrolls)
            .onAppear { showLogDetent = .medium }
        }
        .overlay {
            if moreOpen && islandOpen {
                ZStack {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                                moreOpen = false
                                session.dismissMoreMenu()
                            }
                        }
                    MoreHub(
                        onSettings: { showingSettings = true },
                        onClose: { moreOpen = false }
                    )
                    .padding(.bottom, 78)
                }
                .zIndex(110)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: moreOpen)
    }

    private func retractIsland() {
        guard islandOpen else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            islandOpen = false
            moreOpen = false
        }
    }

    @ViewBuilder
    private var section: some View {
        if moreOpen, islandOpen, session.section == .sold {
            SalesView()
        } else if moreOpen, islandOpen, session.section == .shows {
            ShowsView()
        } else {
            switch session.section {
            case .portfolio: PortfolioView()
            case .inventory: InventoryView()
            case .sold: SalesView()
            case .research: ResearchView()
            case .shows: ShowsView()
            case .photo: PhotoIDView()
            }
        }
    }
}

struct MoreHub: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    var onSettings: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            moreRow("Sold", "receipt") { session.section = .sold }
            moreRow("Shows", "storefront") { session.section = .shows }
            moreRow(session.isRefreshing ? (session.refreshLabel ?? "Refreshing…") : "Refresh prices", "arrow.clockwise", staysOpen: true) {
                Task { await session.refreshAll(using: library) }
            }
            .disabled(session.isRefreshing || library.lots.isEmpty)
            .opacity(session.isRefreshing || library.lots.isEmpty ? 0.45 : 1)
            moreRow("Settings", "gearshape") { onSettings() }
        }
        .padding(14)
        .frame(maxWidth: 280)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
    }

    private func moreRow(_ title: String, _ symbol: String, staysOpen: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            if title != "Settings" && !staysOpen { onClose() }
        } label: {
            HStack {
                Image(systemName: symbol)
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
