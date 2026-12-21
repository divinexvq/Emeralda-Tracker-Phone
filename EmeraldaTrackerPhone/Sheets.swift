import UIKit
import SwiftUI
import UniformTypeIdentifiers

struct AddLotSheet: View {
    var request: AddRequest
    var initialCollectionID: UUID
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var variant: String
    @State private var quantity = 1
    @State private var unitCost: Double
    @State private var collectionID: UUID
    @State private var acquiredAt = Date()
    @State private var notes = ""
    @State private var newCollectionName = ""
    @State private var condition: CardCondition = .nearMint
    @State private var grade: SlabGrade = .raw
    @State private var marketInput = 0.0

    init(request: AddRequest, initialCollectionID: UUID) {
        self.request = request
        self.initialCollectionID = initialCollectionID
        _variant = State(initialValue: request.variant)
        _collectionID = State(initialValue: initialCollectionID)
        _condition = State(initialValue: request.condition)
        _grade = State(initialValue: request.grade)
        let quote = request.card.priceMap[request.variant]
        _unitCost = State(initialValue: quote?.best ?? 0)
    }

    var body: some View {
        let variants = availableVariants
        let quote = request.card.priceMap[variant]
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                CardThumb(
                    urlString: request.card.images?.small,
                    width: grade == .raw ? 54 : 120,
                    grade: grade.stored
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add to inventory")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                    Text(request.card.name)
                        .font(.system(size: 18, weight: .semibold))
                    Text(request.card.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }

            Picker("Printing", selection: $variant) {
                ForEach(variants, id: \.self) { key in
                    Text(printingLabel(key)).tag(key)
                }
            }

            Picker("Grade", selection: $grade) {
                ForEach(SlabGrade.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }

            if grade == .raw {
                ConditionChooser(value: condition) { condition = $0 }
            }

            Picker("Collection", selection: $collectionID) {
                ForEach(library.collections) { collection in
                    Text(collection.name).tag(collection.id)
                }
            }

            TextField("Or create a collection", text: $newCollectionName)
                .textFieldStyle(.roundedBorder)

            Stepper(value: $quantity, in: 1...500) {
                Text("Quantity \(quantity)")
            }

            if grade == .raw {
                CurrencyAmountField(title: "Price paid each", usd: $unitCost)
                Text(costCaption(quote))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            } else {
                CurrencyAmountField(title: "Current market each", usd: $marketInput)
                CurrencyAmountField(title: "Price paid each", usd: $unitCost)
                Text("PSA prices are not on TCGPlayer. Type the current market and what you paid.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DatePicker("Acquired", selection: $acquiredAt, displayedComponents: .date)

            TextField("Notes", text: $notes)
                .textFieldStyle(.roundedBorder)

            HStack {
                Text("You paid")
                    .foregroundStyle(Theme.muted)
                Spacer()
                Text(Money.usd(unitCost * Double(quantity)))
                    .figure(14, weight: .semibold)
            }
            if grade == .raw, let market = shownMarket(quote) {
                HStack {
                    Text(condition == .nearMint ? "Market value" : "\(condition.shortName) price")
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    Text(Money.usd(market * Double(quantity)))
                        .figure(14, weight: .semibold)
                }
            } else if grade != .raw, marketInput > 0 {
                HStack {
                    Text("Market value")
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    Text(Money.usd(marketInput * Double(quantity)))
                        .figure(14, weight: .semibold)
                }
            }

            if let show = library.activeShow {
                Text("This buy is logged on \(show.name).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(QuietButtonStyle())
                Button("Add to inventory") { commit() }
                    .buttonStyle(GoldButtonStyle())
                    .disabled(quantity < 1 || unitCost < 0 || (grade != .raw && marketInput <= 0))
            }
        }
        .padding(22)
        
        .onChange(of: variant) { oldValue, newValue in
            guard grade == .raw else { return }
            let previous = shownMarket(request.card.priceMap[oldValue])
            let stillAutomatic = unitCost == 0 || (previous != nil && abs(unitCost - (previous ?? 0)) < 0.001)
            if stillAutomatic {
                unitCost = shownMarket(request.card.priceMap[newValue]) ?? unitCost
            }
        }
        .onChange(of: condition) { oldValue, newValue in
            guard grade == .raw else { return }
            let previous = shownMarket(quote, condition: oldValue)
            let stillAutomatic = unitCost == 0 || (previous != nil && abs(unitCost - (previous ?? 0)) < 0.001)
            if stillAutomatic {
                unitCost = shownMarket(quote, condition: newValue) ?? unitCost
            }
        }
        .onChange(of: grade) { _, newValue in
            if newValue == .raw {
                unitCost = shownMarket(request.card.priceMap[variant]) ?? 0
                marketInput = 0
            } else {
                unitCost = 0
                marketInput = 0
            }
        }
        .task(id: "\(request.card.id)|\(condition.rawValue)|\(grade.rawValue)") {
            guard grade == .raw else { return }
            await session.ensureConditions(
                cardID: request.card.id,
                language: request.card.set.series == "Japan" ? "Japanese" : "English"
            )
            let nm = request.card.priceMap[variant]?.market ?? request.card.priceMap[variant]?.best
            if unitCost == 0 || (nm != nil && abs(unitCost - (nm ?? 0)) < 0.001),
               let next = shownMarket(request.card.priceMap[variant]) {
                unitCost = next
            }
        }
    }

    private var availableVariants: [String] {
        let keys = VariantName.sorted(Array(request.card.priceMap.keys))
        return keys.isEmpty ? ["normal"] : keys
    }

    private func printingLabel(_ key: String) -> String {
        let name = VariantName.display(key)
        if let price = request.card.priceMap[key]?.best {
            return "\(name) · \(Money.usd(price))"
        }
        return name
    }

    /// The condition's own TCGPlayer listing. Near Mint uses the printing's market instead.
    private var playedMarket: Double? {
        guard condition != .nearMint else { return nil }
        return session.conditionListing(cardID: request.card.id, condition: condition)
    }

    private func shownMarket(_ quote: TCGPrice?, condition: CardCondition? = nil) -> Double? {
        let selected = condition ?? self.condition
        return ConditionPrice.value(
            nmMarket: quote?.market ?? quote?.best,
            condition: selected,
            listing: session.conditionListing(cardID: request.card.id, condition: selected)
        )
    }

    private func costCaption(_ quote: TCGPrice?) -> String {
        if let market = shownMarket(quote) {
            let name = condition == .nearMint ? "Market" : condition.shortName
            return "\(name) is \(Money.usd(market)). Change this to what you actually paid."
        }
        return "Type what you paid. This card has no market price yet."
    }

    private func commit() {
        var destination = collectionID
        let typed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, let created = library.createCollection(name: typed) {
            destination = created
        }
        if let message = library.addLot(
            card: request.card,
            variant: variant,
            quantity: quantity,
            unitCost: unitCost,
            collectionID: destination,
            acquiredAt: acquiredAt,
            notes: notes,
            condition: condition,
            grade: grade,
            market: grade == .raw ? playedMarket : marketInput
        ) {
            session.showBanner(message, sound: .coin)
            dismiss()
        }
    }
}

struct SellSheet: View {
    var lotID: UUID
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var quantity: Int
    @State private var unitPrice: Double
    @State private var soldAt = Date()
    @State private var notes = ""

    init(lot: Lot, asking: Double?) {
        lotID = lot.id
        _quantity = State(initialValue: max(lot.quantity, 1))
        _unitPrice = State(initialValue: asking ?? lot.averageCost)
    }

    var body: some View {
        if let lot = library.lots.first(where: { $0.id == lotID }) {
            let proceeds = unitPrice * Double(quantity)
            let cost = lot.averageCost * Double(quantity)
            let profit = proceeds - cost
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    CardThumb(urlString: lot.imageSmall, width: 54, grade: lot.grade)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Mark sold")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                        Text(lot.name)
                            .font(.system(size: 18, weight: .semibold))
                        Text("\(lot.quantity) on hand · paid \(Money.usd(lot.averageCost)) each")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }

                Stepper(value: $quantity, in: 1...max(lot.quantity, 1)) {
                    Text("Sell \(quantity)")
                }
                CurrencyAmountField(title: "Sale price each", usd: $unitPrice)
                Text("Starts at the listing price, which is a bit over market unless you set this card yourself.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                if let market = session.price(for: lot)?.best {
                    Text("Latest fetched TCGPlayer market is \(Money.usd(market)). This number is not saved.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
                DatePicker("Sold", selection: $soldAt, displayedComponents: .date)
                TextField("Notes", text: $notes)
                    .textFieldStyle(.roundedBorder)

                VStack(spacing: 6) {
                    summary("Proceeds", Money.usd(proceeds), Theme.text)
                    summary("Cost", Money.usd(cost), Theme.muted)
                    summary("Profit", Money.signedUSD(profit), profit >= 0 ? Theme.up : Theme.down)
                }

                Text("These copies leave inventory and the sale is added to Sold.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                if let show = library.activeShow {
                    Text("This sale counts toward \(show.name).")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.gold)
                }

                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(QuietButtonStyle())
                    Button("Record sale") {
                        if let message = library.sell(
                            id: lot.id,
                            quantity: quantity,
                            unitPrice: unitPrice,
                            date: soldAt,
                            notes: notes
                        ) {
                            if library.lots.contains(where: { $0.id == lot.id }) == false {
                                session.selectedLotID = nil
                            }
                            session.showBanner(message, sound: .sale)
                            dismiss()
                        }
                    }
                    .buttonStyle(GoldButtonStyle())
                    .disabled(quantity < 1 || quantity > lot.quantity || unitPrice < 0)
                }
            }
            .padding(22)
            
        } else {
            Text("That lot is no longer in inventory.")
                .padding()
        }
    }

    private func summary(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).figure(14, weight: .semibold).foregroundStyle(color)
        }
        .font(.system(size: 13))
    }
}

struct RemoveSheet: View {
    var lotID: UUID
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var quantity: Int

    init(lot: Lot) {
        lotID = lot.id
        _quantity = State(initialValue: max(lot.quantity, 1))
    }

    var body: some View {
        if let lot = library.lots.first(where: { $0.id == lotID }) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Remove without selling")
                    .font(.system(size: 18, weight: .semibold))
                Text("\(lot.name) · \(lot.quantity) on hand")
                    .foregroundStyle(Theme.muted)
                Stepper(value: $quantity, in: 1...max(lot.quantity, 1)) {
                    Text("Remove \(quantity)")
                }
                Text("This does not count as a sale. Use it when a lot was added by mistake or you no longer want to track the copies.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(QuietButtonStyle())
                    Button("Remove without selling") {
                        if let message = library.removeCopies(id: lot.id, quantity: quantity) {
                            if !library.lots.contains(where: { $0.id == lot.id }) {
                                session.selectedLotID = nil
                            }
                            session.showBanner(message, sound: .whoosh)
                            dismiss()
                        }
                    }
                    .buttonStyle(GoldButtonStyle())
                }
            }
            .padding(22)
            
        }
    }
}

struct SettingsView: View {
    var libraryPath: String
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(CurrencyStore.self) private var currency
    @State private var pickingLibrary = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.system(size: 20, weight: .semibold))

            Divider().overlay(Theme.line)

            CookiePasteSection()

            Divider().overlay(Theme.line)

            Text("Currency")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)
            Picker("Currency", selection: Binding(
                get: { currency.code },
                set: { currency.code = $0 }
            )) {
                ForEach(CurrencyStore.choices) { choice in
                    Text("\(choice.code) · \(choice.name)").tag(choice.code)
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 120)
            .labelsHidden()
            if let warning = currency.warning {
                Text(warning)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.gold)
            } else if currency.code != "USD", !currency.rateDate.isEmpty {
                Text("Rate date \(currency.rateDate).")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
            }

            Divider().overlay(Theme.line)

            VStack(alignment: .leading, spacing: 8) {
                Text("Listing")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                Stepper(value: Binding(
                    get: { ListSettings.shared.markupPercent },
                    set: { ListSettings.shared.setMarkup($0) }
                ), in: 0...100, step: 5) {
                    Text("List price: market +\(Int(ListSettings.shared.markupPercent.rounded()))%")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
            }

            Divider().overlay(Theme.line)

            SyncSettingsSection()

            Divider().overlay(Theme.line)

            PhotoIDSettingsSection()

            Divider().overlay(Theme.line)

            SoundSettingsSection()

            Divider().overlay(Theme.line)

            Text("Library")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)
            Text(TrackerStore.usesPickedLocation ? "Using iCloud Drive → PokemonTracker, same folder as the Mac." : "Using a copy on this iPhone.")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.gold)
            Text(library.fileURL.path)
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .textSelection(.enabled)
            Button("Choose PokemonTracker in iCloud Drive") {
                pickingLibrary = true
            }
            .buttonStyle(GoldButtonStyle())
            if TrackerStore.usesPickedLocation {
                Button("Use this iPhone’s copy") {
                    TrackerStore.clearPickedLocation()
                    library.reloadFromStore()
                    session.showBanner("Using the library on this iPhone.")
                }
                .buttonStyle(QuietButtonStyle())
            }
            Button("Share library file") {
                shareLibrary(library.fileURL.path)
            }
            .buttonStyle(QuietButtonStyle())
            Text("Both apps use the same folder: iCloud Drive → PokemonTracker. In Files, open Browse → iCloud Drive → PokemonTracker, then pick that folder or library.json. Same Apple ID as the Mac, with iCloud Drive on.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            }
            .padding(22)
        }
        
        .task { await CurrencyStore.shared.refresh() }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $pickingLibrary,
            allowedContentTypes: [.json, .folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                applyPickedLibrary(url, library: library, session: session)
            case .failure(let error):
                session.showBanner(error.localizedDescription, error: true)
            }
        }
    }
}

private struct CookiePasteSection: View {
    @State private var ebayPaste = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cookies")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)
            Text("Paste a cookie from your own signed-in browser. It stays in this app and is not written into the library.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            Text("eBay cookies")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("From a signed-in ebay.com or ebay.com.au request, copy the whole Cookie header.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $ebayPaste)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.text)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 72)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.line, lineWidth: 1))
            Button("Save eBay cookies") {
                let pasted = ebayPaste
                Task {
                    if await SessionCookies.shared.saveEbay(pasted) {
                        ebayPaste = ""
                    }
                }
            }
            .buttonStyle(GoldButtonStyle(enabled: !ebayPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            .disabled(ebayPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !SessionCookies.shared.ebayStatus.isEmpty {
                Text(SessionCookies.shared.ebayStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.gold)
            }
        }
    }
}


struct ICloudLinkSheet: View {
    @Environment(Library.self) private var library
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Link the Mac library")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("The Mac app saves cards in iCloud Drive → PokemonTracker. Choose that folder, or library.json inside it, so this phone uses the same file.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose PokemonTracker") { picking = true }
                .buttonStyle(GoldButtonStyle())
            Button("Not now") {
                TrackerStore.declineICloudLink()
                dismiss()
            }
            .buttonStyle(QuietButtonStyle())
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $picking,
            allowedContentTypes: [.json, .folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                applyPickedLibrary(url, library: library, session: session)
                dismiss()
            case .failure(let error):
                session.showBanner(error.localizedDescription, error: true)
            }
        }
    }
}

@MainActor
private func applyPickedLibrary(_ url: URL, library: Library, session: Session) {
    do {
        _ = try TrackerStore.adoptPickedURL(url)
        library.reloadFromStore()
        if library.lots.isEmpty, !FileManager.default.fileExists(atPath: library.fileURL.path) {
            session.showBanner("Linked iCloud Drive → PokemonTracker. If cards are still downloading, wait a moment and reopen the app.")
        } else {
            session.showBanner("Using iCloud Drive → PokemonTracker, same folder as the Mac.")
        }
    } catch {
        session.showBanner(error.localizedDescription, error: true)
    }
}

private func shareLibrary(_ path: String) {
    let url = URL(fileURLWithPath: path)
    let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
        .first { $0.isKeyWindow }?
        .rootViewController?
        .present(av, animated: true)
}

private struct SoundSettingsSection: View {
    @State private var sound = SoundFX.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sounds")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)
            Toggle("Play interface sounds", isOn: Binding(
                get: { sound.enabled },
                set: { sound.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .tint(Theme.gold)
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .foregroundStyle(Theme.faint)
                Slider(value: Binding(
                    get: { sound.volume },
                    set: { sound.setVolume($0) }
                ), in: 0...1, onEditingChanged: { editing in
                    if !editing { sound.preview(.coin) }
                })
                .tint(Theme.gold)
                Image(systemName: "speaker.wave.3.fill")
                    .foregroundStyle(Theme.faint)
            }
            .disabled(!sound.enabled)
            WrapLayout(spacing: 6) {
                ForEach([SoundFX.Effect.select, .coin, .sale, .success, .refresh, .error], id: \.self) { effect in
                    Button(effect.rawValue.capitalized) { sound.preview(effect) }
                        .buttonStyle(QuietButtonStyle())
                        .controlSize(.small)
                }
            }
            .disabled(!sound.enabled)
            Text("Short, quiet sounds for adding cards, sales, refreshes and navigation. ⇧⌘M turns them on or off.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PhotoIDSettingsSection: View {
    @State private var key = ""
    @State private var hasKey = ClaudeCardID.shared.hasKey
    @State private var model = ClaudeCardID.shared.model
    @State private var status: String?
    @State private var testing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Photo ID")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)
            CardIndexStatusRow()
            HStack(spacing: 8) {
                SecureField(hasKey ? "Key saved — paste a new one to replace it" : "Claude API key (sk-ant-…)", text: $key)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    ClaudeCardID.shared.saveKey(key)
                    key = ""
                    hasKey = ClaudeCardID.shared.hasKey
                    status = hasKey ? "Saved to your Keychain." : nil
                    NotificationCenter.default.post(name: .claudeKeyChanged, object: nil)
                    SoundFX.shared.play(.success)
                }
                .buttonStyle(GoldButtonStyle(enabled: !key.trimmingCharacters(in: .whitespaces).isEmpty))
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Picker("Model", selection: Binding(
                get: { model },
                set: { model = $0; ClaudeCardID.shared.model = $0 }
            )) {
                ForEach(ClaudeModel.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            HStack(spacing: 8) {
                Button(testing ? "Testing…" : "Test key") {
                    testing = true
                    Task {
                        let problem = await ClaudeCardID.shared.testKey()
                        status = problem ?? "The key works."
                        SoundFX.shared.play(problem == nil ? .success : .error)
                        testing = false
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(!hasKey || testing)
                if hasKey {
                    Button("Remove key") {
                        ClaudeCardID.shared.saveKey("")
                        hasKey = false
                        status = "Key removed."
                        NotificationCenter.default.post(name: .claudeKeyChanged, object: nil)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                }
                if let status {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }
            Text("Photos sent to Claude go with the card identifier skill and billed to this key by Anthropic, usually a cent or two per photo with Sonnet. Get a key at console.anthropic.com. It’s kept in your Mac’s Keychain.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
