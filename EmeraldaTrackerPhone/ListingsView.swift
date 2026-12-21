import SwiftUI
import UniformTypeIdentifiers

// eBay screen: cards waiting to be listed, exported as an eBay File Exchange CSV (eBay AU, Trading Card Singles).

struct ListingsView: View {
    @State private var store = ListingStore.shared
    @State private var showingOptions = false
    @State private var exportFile: CSVFile?
    @State private var exportName = "eBay listings.csv"
    @State private var exportCount = 0
    @State private var pickingFor: UUID?
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("eBay").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(Theme.text)
                    Text("Cards waiting to be listed. Export makes an eBay File Exchange CSV for Seller Hub → Reports → Uploads, with your photos uploaded for the listing.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button { showingOptions = true } label: { Label("Settings", systemImage: "slider.horizontal.3") }.buttonStyle(QuietButtonStyle())
                Button { Task { await export() } } label: {
                    Label(store.exporting ? (store.progress.isEmpty ? "Exporting…" : store.progress) : "Export CSV", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(GoldButtonStyle(enabled: !store.drafts.isEmpty && !store.exporting))
                .disabled(store.drafts.isEmpty || store.exporting)
            }
            .padding(.horizontal, Device.isPhone ? 16 : 28)
            .padding(.top, Device.isPhone ? 12 : 26)
            .padding(.bottom, 14)

            if store.drafts.isEmpty {
                EmptyState(title: "Nothing to list yet",
                           message: "In Inventory or a card’s details choose “List on eBay”, or add cards from Photo ID. Scanned cards bring their scans along as listing photos.",
                           button: "Go to Inventory", symbol: "bag") { ListingStore.shared.showList = false; session.section = .inventory }
                    .padding(28)
                Spacer()
            } else {
                let missing = store.drafts.filter { $0.price == nil }.count
                let noPhotos = store.drafts.filter { $0.photoPaths.isEmpty && $0.photoURLs.isEmpty }.count
                HStack {
                    Text("\(store.drafts.count) \(store.drafts.count == 1 ? "card" : "cards") · next SKU \(store.options.skuPrefix)\(String(format: "%04d", store.options.skuStart))")
                    Spacer()
                    Text("\(missing > 0 ? "\(missing) without a price (left out) · " : "")\(noPhotos > 0 ? "\(noPhotos) without photos" : "All have photos")")
                    Button("Clear") { store.drafts = [] }.buttonStyle(.plain).foregroundStyle(Theme.down)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .padding(.horizontal, Device.isPhone ? 16 : 28)
                .padding(.bottom, 8)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach($store.drafts) { $draft in
                            DraftRow(draft: $draft, addPhotos: { pickingFor = draft.id }, remove: { store.drafts.removeAll { $0.id == draft.id } })
                        }
                    }
                    .padding(.horizontal, Device.isPhone ? 12 : 22)
                    .padding(.bottom, 24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ScreenBackground())
        .sheet(isPresented: $showingOptions) { ListingOptionsSheet { showingOptions = false } }
        .fileExporter(isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }), document: exportFile ?? CSVFile(text: ""), contentType: .commaSeparatedText, defaultFilename: exportName) { result in
            if case .success = result {
                store.exported(count: exportCount)
                session.showBanner("Saved \(exportCount) \(exportCount == 1 ? "listing" : "listings"). Upload the file in eBay Seller Hub → Reports → Uploads.", sound: .success)
            }
            exportFile = nil
        }
        .fileImporter(isPresented: Binding(get: { pickingFor != nil }, set: { if !$0 { pickingFor = nil } }), allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let id = pickingFor, let index = store.drafts.firstIndex(where: { $0.id == id }) else { return }
            store.drafts[index].photoPaths += urls.compactMap(Self.keepPhoto)
        }
    }

    /// Photos chosen from Files are copied into the app so they can be uploaded later.
    static func keepPhoto(_ url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        return url.path
        #else
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Listing photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(UUID().uuidString.prefix(8)) \(url.lastPathComponent)")
        return (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target.path : nil
        #endif
    }

    private func export() async {
        let result = await store.prepareExport(library: library)
        if !result.problems.isEmpty { session.showBanner(result.problems.prefix(3).joined(separator: " · "), error: result.csv == nil) }
        guard let csv = result.csv else { return }
        let stamp = Date().formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "")
        exportName = "eBay listings \(stamp).csv"
        exportCount = result.count
        exportFile = CSVFile(text: csv)
    }
}

struct CSVFile: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

private struct DraftRow: View {
    @Binding var draft: ListingDraft
    var addPhotos: () -> Void
    var remove: () -> Void
    @State private var priceText = ""

    var body: some View {
        let photos = draft.photoPaths.count + draft.photoURLs.count
        let title = EbayCSV.title(EbayCSV.Item(name: draft.name, set: draft.set, number: draft.number, rarity: draft.rarity, year: draft.year, japanese: draft.japanese,
                                               variant: draft.variant, price: draft.price ?? 0, quantity: draft.quantity, condition: draft.condition, photos: []))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                CardThumb(urlString: draft.image, width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                    Text("\(draft.set) · \(draft.number)\(draft.japanese ? " · Japanese" : "")").font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: remove) { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
            }
            HStack(spacing: 10) {
                Picker("", selection: $draft.condition) { ForEach(EbayCSV.conditions, id: \.name) { Text($0.name).tag($0.name) } }
                    .labelsHidden().fixedSize()
                Stepper("\(draft.quantity)×", value: $draft.quantity, in: 1...99).fixedSize()
                HStack(spacing: 2) {
                    Text("A$").foregroundStyle(Theme.faint)
                    TextField("Price", text: $priceText)
                        .frame(width: 64)
                        .onSubmit(commitPrice)
                        .onChange(of: priceText) { _, _ in commitPrice() }
                }
                Spacer(minLength: 0)
                Button(action: addPhotos) { Label(photos > 0 ? "\(photos) photo\(photos == 1 ? "" : "s")" : "Photos", systemImage: "photo.badge.plus") }
                    .buttonStyle(QuietButtonStyle())
            }
            .font(.system(size: 12))
        }
        .cardSurface(padding: 12, radius: 12)
        .onAppear { priceText = draft.price.map { EbayCSV.priceText($0) } ?? "" }
    }

    private func commitPrice() {
        let value = Double(priceText.replacingOccurrences(of: ",", with: "."))
        draft.price = value.flatMap { $0 > 0 ? ($0 * 100).rounded() / 100 : nil }
    }
}

private struct ListingOptionsSheet: View {
    var onClose: () -> Void
    @State private var store = ListingStore.shared
    @State private var hash = ListingStore.shared.userhash

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Listing settings").font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
                Text("The same settings as the Card Identifier’s eBay export. Prices are your list prices in AUD (your list price, or market plus your markup).")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Eyebrow(text: "Listing")
                field("SKU prefix", $store.options.skuPrefix)
                Stepper("Next SKU number \(store.options.skuStart)", value: $store.options.skuStart, in: 1...99999)
                field("Item location", $store.options.location)
                field("Store category ID", $store.options.storeCategory)
                Picker("Default condition", selection: $store.options.defaultCondition) { ForEach(EbayCSV.conditions, id: \.name) { Text($0.name).tag($0.name) } }
                Toggle("Best offer", isOn: $store.options.bestOffer)
                Eyebrow(text: "Postage")
                field("Service 1", $store.options.ship1)
                field("Service 1 cost (A$)", $store.options.ship1Cost)
                field("Service 2 (blank for none)", $store.options.ship2)
                field("Service 2 cost (A$)", $store.options.ship2Cost)
                field("Dispatch (days)", $store.options.dispatch)
                Eyebrow(text: "Description")
                TextField("Intro", text: $store.options.intro, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
                Text("The condition line is added after this. <br> starts a new line.").font(.system(size: 11)).foregroundStyle(Theme.faint)
                Eyebrow(text: "Photos")
                Toggle("Upload photos to catbox.moe", isOn: $store.options.uploadPhotos)
                SecureField("catbox userhash (optional)", text: $hash).textFieldStyle(.roundedBorder)
                Text("eBay copies each photo from its link when it creates the listing. Each photo is uploaded once; the link is remembered and kept with the card.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Done") { store.userhash = hash; onClose() }.buttonStyle(GoldButtonStyle()) }
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .padding(22)
        }
        .frame(minWidth: Device.isPhone ? nil : 460, minHeight: Device.isPhone ? nil : 520)
        .background(ScreenBackground())
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.muted)
            Spacer()
            TextField(title, text: value).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
        }
    }
}
