import SwiftUI
import UniformTypeIdentifiers

// Label maker screen: design price tags and labels for the Anko / AumiLabel printer.
// The same views build the Mac and iPhone apps.

private enum LabelMode: String, CaseIterable, Identifiable {
    case price, label
    var id: String { rawValue }
    var title: String { self == .price ? "Price label template" : "Label" }
}

private func labelText(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }

struct LabelsView: View {
    @State private var store = LabelStore.shared
    @State private var mode: LabelMode = .price
    @State private var selected: String?
    @State private var copies = 1
    @State private var designName = ""
    @State private var busy = false
    @State private var showingPrinter = false
    @State private var importing = false
    @State private var exporting = false
    @State private var dragStart: (id: String, x: Double, y: Double)?
    @Environment(Session.self) private var session

    private var design: LabelDesign { mode == .price ? store.settings.priceTemplate : store.settings.current }

    private func update(_ change: (inout LabelDesign) -> Void) {
        if mode == .price { change(&store.settings.priceTemplate) } else { change(&store.settings.current) }
    }

    private func updateItem(_ id: String, _ change: (inout LabelItem) -> Void) {
        update { d in if let i = d.items.firstIndex(where: { $0.id == id }) { change(&d.items[i]) } }
    }

    private func run(_ job: @escaping () async throws -> Void) {
        busy = true
        Task {
            do { try await job() } catch { session.showBanner((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, error: true) }
            busy = false
        }
    }

    var body: some View {
        let rendered = LabelRenderer.render(design, fields: mode == .price ? LabelSample.fields : nil)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Labels").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(Theme.text)
                    Text("Design price tags and labels for the Anko / AumiLabel printer. Price labels fill in each card’s name, set and your list price.")
                        .font(labelText(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                PrinterButton { showingPrinter = true }
            }
            .padding(.horizontal, Device.isPhone ? 16 : 28)
            .padding(.top, Device.isPhone ? 12 : 26)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("", selection: $mode) { ForEach(LabelMode.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 360)
                        .onChange(of: mode) { _, _ in selected = nil }

                    preview(rendered)

                    if mode == .price {
                        Text("Placeholders: \(LabelSpec.placeholders). The preview uses a sample card; printing fills in each card. Turn on “Shrink to fit” so long names stay on the label.")
                            .font(labelText(12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }

                    addButtons

                    HStack(spacing: 10) {
                        Stepper("Copies \(copies)", value: $copies, in: 1...50).fixedSize()
                        Button {
                            run { try await store.print(design, fields: [mode == .price ? LabelSample.fields : nil], copies: copies); SoundFX.shared.play(.success) }
                        } label: { Label(mode == .price ? "Print a sample" : "Print", systemImage: "printer") }
                            .buttonStyle(GoldButtonStyle(enabled: !busy))
                            .disabled(busy)
                        Button("Feed") { run { try await store.feed() } }.buttonStyle(QuietButtonStyle()).disabled(busy)
                        Button("Find label edge") { run { try await store.calibrate(paper: design.paper) } }.buttonStyle(QuietButtonStyle()).disabled(busy)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if mode == .price {
                        Text("To print price labels for your cards, use “Price label” in Inventory, a card’s details or Photo ID.")
                            .font(labelText(12)).foregroundStyle(Theme.muted)
                    }

                    if let id = selected, let item = design.items.first(where: { $0.id == id }) {
                        ItemEditor(item: item, change: { change in updateItem(id, change) },
                                   delete: { update { $0.items.removeAll { $0.id == id } }; selected = nil },
                                   duplicate: {
                                       var copy = item
                                       copy.id = LabelItem.newID(); copy.x += 8; copy.y += 4
                                       update { $0.items.append(copy) }
                                       selected = copy.id
                                   })
                    }

                    designPanel
                    itemsPanel
                    printingPanel
                    savedDesigns

                    if !store.log.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Eyebrow(text: "Printer")
                            Text(store.log.suffix(10).joined(separator: "\n"))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.faint).textSelection(.enabled)
                        }
                        .cardSurface(padding: 12)
                    }
                }
                .padding(.horizontal, Device.isPhone ? 16 : 28)
                .padding(.bottom, 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ScreenBackground())
        .sheet(isPresented: $showingPrinter) { PrinterConnectSheet { showingPrinter = false } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { session.showBanner(try store.importDesigns(Data(contentsOf: url)), sound: .success) } catch { session.showBanner("That file has no label designs.", error: true) }
        }
        .fileExporter(isPresented: $exporting, document: JSONFile(data: (try? JSONEncoder().encode(design)) ?? Data()), contentType: .json, defaultFilename: designName.isEmpty ? "label" : designName) { _ in }
    }

    private func preview(_ rendered: RenderedLabel) -> some View {
        let scale: CGFloat = Device.isPhone ? 1.6 : 3
        let w = CGFloat(rendered.width) * scale, h = CGFloat(rendered.height) * scale
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if let image = rendered.image() {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: w, height: h)
                }
                if let id = selected, let box = rendered.boxes[id] {
                    Rectangle().stroke(Theme.premium, lineWidth: 2)
                        .frame(width: box.width * scale + 4, height: box.height * scale + 4)
                        .offset(x: box.minX * scale - 2, y: box.minY * scale - 2)
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let start = CGPoint(x: g.startLocation.x / scale, y: g.startLocation.y / scale)
                if dragStart == nil {
                    let hit = design.items.reversed().first { rendered.boxes[$0.id]?.insetBy(dx: -3, dy: -3).contains(start) ?? false }
                    selected = hit?.id
                    if let hit { dragStart = (hit.id, hit.x, hit.y) }
                }
                if let d = dragStart {
                    updateItem(d.id) { $0.x = (d.x + g.translation.width / scale).rounded(); $0.y = (d.y + g.translation.height / scale).rounded() }
                }
            }.onEnded { _ in dragStart = nil })
            Text("\(Int(design.lenMm)) mm × 12 mm · \(rendered.width) × 96 dots · drag items to move them")
                .font(labelText(11)).foregroundStyle(Theme.faint)
        }
        .padding(12)
        .background(Color(red: 0.1, green: 0.14, blue: 0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var addButtons: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([(LabelItem.Kind.text, "Text", "textformat"), (.qr, "QR", "qrcode"), (.barcode, "Barcode", "barcode"), (.image, "Picture", "photo"), (.box, "Box", "square")], id: \.1) { kind, title, symbol in
                    Button {
                        let item = LabelItem.make(kind, in: design)
                        update { $0.items.append(item) }
                        selected = item.id
                    } label: { Label(title, systemImage: symbol) }
                        .buttonStyle(QuietButtonStyle())
                }
            }
        }
    }

    private var designPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(text: "Label")
            Stepper("Length \(Int(design.lenMm)) mm", value: Binding(get: { design.lenMm }, set: { v in update { $0.lenMm = v } }), in: 10...120)
            Picker("Paper", selection: Binding(get: { design.paper == "00" }, set: { v in update { $0.paper = v ? "00" : "01" } })) {
                Text("Labels with gaps").tag(true)
                Text("Continuous tape").tag(false)
            }
            Stepper("Darkness \(design.density)", value: Binding(get: { design.density }, set: { v in update { $0.density = v } }), in: 1...15)
            Toggle("Border", isOn: Binding(get: { design.border }, set: { v in update { $0.border = v } }))
            Toggle("White on black", isOn: Binding(get: { design.invert }, set: { v in update { $0.invert = v } }))
            Toggle("Smooth photos", isOn: Binding(get: { design.dither }, set: { v in update { $0.dither = v } }))
            Toggle("Flip 180°", isOn: Binding(get: { design.flip }, set: { v in update { $0.flip = v } }))
        }
        .font(labelText(13))
        .foregroundStyle(Theme.text)
        .cardSurface(padding: 14)
    }

    private var itemsPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(text: "Items")
            if design.items.isEmpty { Text("Add text, a QR code, a barcode, a picture or a box.").font(labelText(12)).foregroundStyle(Theme.faint) }
            ForEach(design.items) { item in
                Button { selected = item.id } label: {
                    HStack {
                        Text(item.summary).lineLimit(1)
                        Spacer()
                        if selected == item.id { Image(systemName: "checkmark").foregroundStyle(Theme.gold) }
                    }
                    .font(labelText(13)).foregroundStyle(Theme.text)
                    .padding(.vertical, 6).padding(.horizontal, 8)
                    .background(selected == item.id ? Theme.goldDim : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .cardSurface(padding: 14)
    }

    private var printingPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(text: "Printing")
            Stepper(String(format: "Feed adjust %+.1f mm", store.settings.feedAdjMm), value: $store.settings.feedAdjMm, in: -10...10, step: 0.5)
            Toggle("Line up each label (labels with gaps)", isOn: $store.settings.realign)
            Toggle("Feed before the first label", isOn: $store.settings.prefeed)
        }
        .font(labelText(13))
        .foregroundStyle(Theme.text)
        .cardSurface(padding: 14)
    }

    private var savedDesigns: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow(text: "Saved designs")
            HStack(spacing: 8) {
                TextField("Design name", text: $designName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Button("Save") {
                    let name = designName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    store.settings.designs[name] = design
                    session.showBanner("Saved “\(name)”.", sound: .success)
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(designName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(spacing: 8) {
                Button { importing = true } label: { Label("Import from Card Identifier…", systemImage: "square.and.arrow.down") }.buttonStyle(QuietButtonStyle())
                Button { exporting = true } label: { Label("Export", systemImage: "square.and.arrow.up") }.buttonStyle(QuietButtonStyle())
                Button(mode == .price ? "Reset template" : "New blank") {
                    if mode == .price { store.settings.priceTemplate = .priceTemplate } else { var d = LabelDesign(); d.items = []; store.settings.current = d }
                    selected = nil
                }
                .buttonStyle(QuietButtonStyle())
            }
            if !store.settings.designs.isEmpty {
                ForEach(store.settings.designs.keys.sorted(), id: \.self) { name in
                    HStack {
                        Button(name) {
                            update { $0 = store.settings.designs[name]! }
                            designName = name
                            selected = nil
                            SoundFX.shared.play(.select)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.gold)
                        Spacer()
                        Button { store.settings.designs[name] = nil } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Theme.faint)
                    }
                    .font(labelText(13))
                }
            }
            Text("Import reads the designs and the price label template from the Card Identifier’s data/settings.json.")
                .font(labelText(11)).foregroundStyle(Theme.faint)
        }
        .cardSurface(padding: 14)
    }
}

struct JSONFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct ItemEditor: View {
    var item: LabelItem
    var change: ((inout LabelItem) -> Void) -> Void
    var delete: () -> Void
    var duplicate: () -> Void
    @State private var picking = false

    private func number(_ title: String, _ value: Double?, _ range: ClosedRange<Double>, _ set: @escaping (inout LabelItem, Double) -> Void) -> some View {
        Stepper("\(title) \(Int(value ?? 0))", value: Binding(get: { value ?? 0 }, set: { v in change { set(&$0, v) } }), in: range)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Eyebrow(text: item.type == .qr ? "QR code" : item.type.rawValue.capitalized)
                Spacer()
                Button(action: duplicate) { Image(systemName: "plus.square.on.square") }.buttonStyle(.plain)
                Button(action: delete) { Image(systemName: "trash") }.buttonStyle(.plain)
            }
            .foregroundStyle(Theme.muted)
            switch item.type {
            case .text:
                TextField("Text", text: Binding(get: { item.text ?? "" }, set: { v in change { $0.text = v } }), axis: .vertical).textFieldStyle(.roundedBorder)
                number("Size", item.size, 4...96) { $0.size = $1 }
                Picker("Font", selection: Binding(get: { item.font ?? "sans-serif" }, set: { v in change { $0.font = v } })) {
                    Text("Sans").tag("sans-serif"); Text("Serif").tag("serif"); Text("Mono").tag("monospace"); Text("Heavy").tag("Arial Black"); Text("Fun").tag("Comic Sans MS")
                    if !["sans-serif", "serif", "monospace", "Arial Black", "Comic Sans MS"].contains(item.font ?? "sans-serif") { Text(item.font ?? "").tag(item.font ?? "") }
                }
                Picker("Align", selection: Binding(get: { item.align ?? "center" }, set: { v in change { $0.align = v } })) {
                    Text("Left").tag("left"); Text("Centre").tag("center"); Text("Right").tag("right")
                }
                .pickerStyle(.segmented)
                Toggle("Bold", isOn: Binding(get: { item.bold ?? false }, set: { v in change { $0.bold = v } }))
                Toggle("Shrink to fit", isOn: Binding(get: { item.fit ?? false }, set: { v in change { $0.fit = v } }))
            case .qr:
                TextField("Text or link, e.g. {url}", text: Binding(get: { item.data ?? "" }, set: { v in change { $0.data = v } })).textFieldStyle(.roundedBorder)
                number("Size", item.size, 21...96) { $0.size = $1 }
            case .barcode:
                TextField("Digits or text, e.g. {id}", text: Binding(get: { item.data ?? "" }, set: { v in change { $0.data = v } })).textFieldStyle(.roundedBorder)
                Picker("Type", selection: Binding(get: { item.format ?? "CODE128" }, set: { v in change { $0.format = v } })) {
                    ForEach(["CODE128", "CODE39", "EAN13", "UPC", "ITF"], id: \.self) { Text($0).tag($0) }
                }
                number("Height", item.height, 10...96) { $0.height = $1 }
                number("Bar width", item.module, 1...4) { $0.module = $1 }
                Toggle("Show digits", isOn: Binding(get: { item.showText ?? true }, set: { v in change { $0.showText = v } }))
            case .image:
                Button((item.src ?? "").isEmpty ? "Choose picture…" : "Change picture…") { picking = true }.buttonStyle(QuietButtonStyle())
                number("Width", item.w, 8...600) { $0.w = $1 }
            case .box:
                number("Width", item.w, 2...900) { $0.w = $1 }
                number("Height", item.h, 2...96) { $0.h = $1 }
                number("Line", item.thick, 1...20) { $0.thick = $1 }
                Toggle("Filled", isOn: Binding(get: { item.fill ?? false }, set: { v in change { $0.fill = v } }))
            }
            number("X", item.x, -500...2000) { $0.x = $1 }
            number("Y", item.y, -96...192) { $0.y = $1 }
        }
        .font(labelText(13))
        .foregroundStyle(Theme.text)
        .cardSurface(padding: 14)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
            change { $0.src = "data:\(type);base64,\(data.base64EncodedString())" }
        }
    }
}

struct PrinterButton: View {
    var action: () -> Void
    @State private var store = LabelStore.shared

    var body: some View {
        Button(action: action) {
            Label(store.connected ? (store.info.isEmpty ? "Printer connected" : store.info.components(separatedBy: " · ").first ?? "Connected") : "Connect printer",
                  systemImage: store.connected ? "printer.fill" : "printer")
        }
        .buttonStyle(QuietButtonStyle())
    }
}

/// Finds the printer over Bluetooth (and, on the Mac, serial ports) and connects.
struct PrinterConnectSheet: View {
    var onClose: () -> Void
    @State private var scanner = BLEPrinterScanner.shared
    @State private var store = LabelStore.shared
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Label printer").font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
            Text("Turn the printer on. It usually shows up named after its model (AL-…, AumiLabel or similar). If it doesn’t appear, close the AumiLabel app on other devices so it isn’t holding the connection.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if store.connected {
                HStack {
                    Label("Connected to \(store.printerName)", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.up)
                    Spacer()
                    Button("Disconnect") { store.disconnect() }.buttonStyle(QuietButtonStyle())
                }
                if !store.info.isEmpty { Text(store.info).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            }
            HStack {
                Eyebrow(text: "Bluetooth")
                Spacer()
                if scanner.scanning { ProgressView().controlSize(.small) }
                Button(scanner.scanning ? "Searching…" : "Search again") { Task { await scanner.startScan() } }.buttonStyle(QuietButtonStyle()).disabled(scanner.scanning)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(scanner.found) { p in
                        Button {
                            Task {
                                do { try await store.connect(bluetooth: p.id); SoundFX.shared.play(.success); error = nil } catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                            }
                        } label: {
                            HStack {
                                Image(systemName: p.likely ? "printer.fill" : "dot.radiowaves.left.and.right")
                                Text(p.name)
                                Spacer()
                                Text("\(p.rssi) dBm").foregroundStyle(Theme.faint)
                            }
                            .font(.system(size: 13)).foregroundStyle(p.likely ? Theme.text : Theme.muted)
                            .padding(8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverHighlight()
                    }
                    if scanner.found.isEmpty && !scanner.scanning { Text("Nothing found yet.").font(.system(size: 12)).foregroundStyle(Theme.faint) }
                }
            }
            .frame(maxHeight: 220)
            #if os(macOS)
            let ports = SerialLabelTransport.ports()
            if !ports.isEmpty {
                Eyebrow(text: "Serial ports (Bluetooth paired as a serial port)")
                ForEach(ports, id: \.self) { path in
                    Button((path as NSString).lastPathComponent) {
                        Task {
                            do { try await store.connect(serial: path); SoundFX.shared.play(.success); error = nil } catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                        }
                    }
                    .buttonStyle(.link)
                }
            }
            #endif
            if store.connecting { HStack { ProgressView().controlSize(.small); Text("Connecting…").font(.system(size: 12)).foregroundStyle(Theme.muted) } }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.down) }
            HStack { Spacer(); Button("Done", action: onClose).buttonStyle(GoldButtonStyle()) }
        }
        .padding(22)
        .frame(minWidth: Device.isPhone ? nil : 420)
        .background(ScreenBackground())
        .task { await scanner.startScan() }
        .onDisappear { scanner.stopScan() }
    }
}

/// Prints price labels for a set of cards.
struct PriceLabelSheet: View {
    var request: PriceLabelRequest
    @State private var copies: [UUID: Int] = [:]
    @State private var store = LabelStore.shared
    @State private var showingPrinter = false
    @State private var busy = false
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let total = request.items.reduce(0) { $0 + (copies[$1.id] ?? $1.copies) }
        VStack(alignment: .leading, spacing: 14) {
            Text("Price labels").font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(Theme.text)
            if let first = request.items.first, let image = LabelRenderer.render(store.settings.priceTemplate, fields: first.fields).image() {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().frame(height: 96 * 1.6).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(request.items) { item in
                        HStack {
                            Text(item.title).lineLimit(1)
                            Spacer()
                            Text(item.fields["price"].flatMap { $0.isEmpty ? nil : $0 } ?? "—").foregroundStyle(Theme.gold).monospacedDigit()
                            Stepper("\(copies[item.id] ?? item.copies)×", value: Binding(get: { copies[item.id] ?? item.copies }, set: { copies[item.id] = $0 }), in: 0...50).fixedSize()
                        }
                        .font(.system(size: 13)).foregroundStyle(Theme.text)
                    }
                }
            }
            .frame(maxHeight: 300)
            HStack {
                PrinterButton { showingPrinter = true }
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(QuietButtonStyle())
                Button {
                    busy = true
                    Task {
                        do {
                            try await store.printPriceLabels(request.items.map { ($0.fields, copies[$0.id] ?? $0.copies) })
                            session.showBanner("Printed \(total) price \(total == 1 ? "label" : "labels").", sound: .success)
                            dismiss()
                        } catch {
                            session.showBanner((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, error: true)
                            if !store.connected { showingPrinter = true }
                        }
                        busy = false
                    }
                } label: { Label(busy ? "Printing…" : "Print \(total)", systemImage: "printer") }
                    .buttonStyle(GoldButtonStyle(enabled: total > 0 && !busy))
                    .disabled(total == 0 || busy)
            }
        }
        .padding(22)
        .frame(minWidth: Device.isPhone ? nil : 460)
        .background(ScreenBackground())
        .sheet(isPresented: $showingPrinter) { PrinterConnectSheet { showingPrinter = false } }
    }
}

/// Settings row: the offline card index and a button to fetch the newest one.
struct CardIndexStatusRow: View {
    @State private var index = CardIndexStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Offline card index").foregroundStyle(Theme.text)
                Spacer()
                Text(index.state == .ready ? "\(index.count.formatted()) cards\(index.built.isEmpty ? "" : " · \(index.built)")" : index.state == .idle ? "Not loaded yet" : index.message)
                    .foregroundStyle(index.state == .failed ? Theme.down : Theme.muted)
                    .lineLimit(1)
                Button("Update now") { Task { await index.load(force: true) } }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(index.state == .loading)
            }
            Text("Cards are recognised on this device first, against every English and Japanese card on TCGplayer (about 12 MB, rebuilt weekly). Claude is only asked when that isn’t sure, or when you choose Ask Claude.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
    }
}
