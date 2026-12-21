import SwiftUI

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @State private var showingICloudLink = false
    @State private var bundleDetent: PresentationDetent = .medium
    @State private var tradeDetent: PresentationDetent = .medium
    @State private var showLogDetent: PresentationDetent = .medium

    @State private var labelStore = LabelStore.shared
    @State private var listingStore = ListingStore.shared

    var body: some View {
        @Bindable var session = session
        @Bindable var labels = labelStore
        @Bindable var listings = listingStore
        TabView(selection: tabSelection) {
            Tab("Portfolio", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.portfolio) {
                NavigationStack { PortfolioView() }
            }
            Tab("Collection", systemImage: "square.stack.3d.up.fill", value: AppTab.inventory) {
                NavigationStack { InventoryView() }
            }
            Tab("Scan", systemImage: "camera.viewfinder", value: AppTab.photo) {
                NavigationStack { PhotoIDView() }
            }
            Tab("Activity", systemImage: "clock.arrow.circlepath", value: AppTab.activity) {
                NavigationStack { ActivityView() }
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack { ResearchView() }
            }
        }
        .tint(Theme.gold)
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(SessionAccessory())
        .overlay(alignment: .top) {
            if let banner = session.banner {
                BannerBar(banner: banner)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { withAnimation(Motion.snappy) { session.banner = nil } }
            }
        }
        .animation(Motion.bouncy, value: session.banner)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $labels.showDesigner) {
            NavigationStack {
                LabelsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { labelStore.showDesigner = false } } }
            }
            .environment(library)
            .environment(session)
        }
        .sheet(isPresented: $listings.showList) {
            NavigationStack {
                ListingsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { listingStore.showList = false } } }
            }
            .environment(library)
            .environment(session)
        }
        .sheet(item: $labels.request) { request in
            PriceLabelSheet(request: request)
                .environment(session)
                .presentationDetents([.medium, .large])
        }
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
        .sheet(isPresented: $session.settingsOpen) {
            NavigationStack {
                SettingsView(libraryPath: library.fileURL.path)
                    .environment(CurrencyStore.shared)
                    .navigationTitle("Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { session.settingsOpen = false } } }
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
    }

    /// Tabs map onto the app's sections; Sold and Shows share the Activity tab.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: {
                switch session.section {
                case .portfolio: .portfolio
                case .inventory: .inventory
                case .photo: .photo
                case .research: .search
                case .sold, .shows: .activity
                }
            },
            set: { tab in
                SoundFX.shared.play(.select)
                switch tab {
                case .portfolio: session.section = .portfolio
                case .inventory: session.section = .inventory
                case .photo: session.section = .photo
                case .search: session.section = .research
                case .activity: session.section = session.lastActivity
                }
            }
        )
    }
}

enum AppTab: Hashable {
    case portfolio, inventory, photo, activity, search
}

