import CryptoKit
import Foundation
import Observation
import Security
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Syncs the library between the Mac and iPhone through the free Cloudflare server in
/// sync-server/. Each card lot, sale, collection, show and snapshot is its own record, so two
/// devices editing different cards never overwrite each other. The same file is used in both apps.
enum SyncKind: String, CaseIterable, Codable {
    case collection, lot, sale, snapshot, show, event
}

/// Records that arrived from the server, ready for Library.applySync.
struct SyncChange {
    var collections: [CardCollection] = []
    var lots: [Lot] = []
    var sales: [SaleRecord] = []
    var snapshots: [PortfolioSnapshot] = []
    var shows: [ShowSession] = []
    var events: [ShowEvent] = []
    var deleted: [SyncKind: Set<UUID>] = [:]

    var isEmpty: Bool {
        collections.isEmpty && lots.isEmpty && sales.isEmpty && snapshots.isEmpty
            && shows.isEmpty && events.isEmpty && deleted.values.allSatisfy(\.isEmpty)
    }

    func removed(_ kind: SyncKind) -> Set<UUID> {
        deleted[kind] ?? []
    }
}

@MainActor
@Observable
final class SyncEngine {
    static let shared = SyncEngine()

    enum Phase: Equatable {
        case off, idle, syncing
    }

    private(set) var phase: Phase = .off
    private(set) var lastSynced: Date?
    private(set) var lastError: String?
    /// Set when this device would delete many records at once, which usually means its
    /// library was replaced or failed to load. Nothing is deleted until the user decides.
    private(set) var pendingMassDelete: Int?
    private(set) var address: String

    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var state: SyncState
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var soonTask: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private var allowMassDelete = false

    private static let addressKey = "EmeraldaSync.address"
    private static let pushLimit = 15
    private static let interval: Duration = .seconds(30)

    @ObservationIgnored private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    @ObservationIgnored private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private init() {
        address = UserDefaults.standard.string(forKey: Self.addressKey) ?? ""
        state = SyncState.load()
    }

    var isConfigured: Bool {
        !address.isEmpty && SyncKeychain.read() != nil
    }

    var hasKey: Bool {
        SyncKeychain.read() != nil
    }

    // MARK: Setup

    func attach(_ library: Library) {
        guard self.library !== library else { return }
        self.library = library
        library.onSaved = { [weak self] in
            self?.syncSoon()
        }
        restartLoop()
    }

    /// The same Cloudflare server hosts eBay listing photos.
    var photoHost: (address: String, key: String)? {
        guard !address.isEmpty, let key = SyncKeychain.read() else { return nil }
        return (address, key)
    }

    func configure(address rawAddress: String, key rawKey: String?) {
        var trimmed = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("http") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let changedServer = trimmed != address
        address = trimmed
        UserDefaults.standard.set(trimmed, forKey: Self.addressKey)
        if let rawKey {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                SyncKeychain.delete()
            } else {
                SyncKeychain.save(key)
            }
        }
        if changedServer {
            // A different server has its own change numbers, so start over and send everything.
            state = SyncState(deviceID: state.deviceID)
            state.save()
            lastSynced = nil
        }
        lastError = nil
        pendingMassDelete = nil
        restartLoop()
    }

    func turnOff() {
        configure(address: "", key: "")
        phase = .off
    }

    /// A random key for the server's SYNC_TOKEN secret.
    static func makeKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// One line holding the address and key, for copying from the Mac to the phone.
    var setupCode: String? {
        guard !address.isEmpty, let key = SyncKeychain.read() else { return nil }
        let payload = ["address": address, "key": key]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return nil }
        return "emeralda-sync:" + data.base64EncodedString()
    }

    @discardableResult
    func applySetupCode(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("emeralda-sync:"),
              let data = Data(base64Encoded: String(trimmed.dropFirst("emeralda-sync:".count))),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let address = payload["address"], let key = payload["key"],
              !address.isEmpty, !key.isEmpty else { return false }
        configure(address: address, key: key)
        return true
    }

    // MARK: Running

    func syncSoon() {
        guard isConfigured else { return }
        soonTask?.cancel()
        soonTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    private func restartLoop() {
        loopTask?.cancel()
        soonTask?.cancel()
        guard isConfigured, library != nil else {
            phase = .off
            return
        }
        phase = .idle
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func syncNow() async {
        guard let library, isConfigured else { return }
        if running {
            runAgain = true
            return
        }
        running = true
        phase = .syncing
        defer {
            running = false
            if phase == .syncing { phase = .idle }
        }
        repeat {
            runAgain = false
            do {
                if !state.started {
                    // First contact with this server: take what's there before sending anything,
                    // so a brand-new device adopts the existing library instead of adding a blank one.
                    try await pull(into: library, firstSync: true)
                    state.started = true
                    state.save()
                }
                try await push(from: library)
                try await pull(into: library, firstSync: false)
                lastSynced = .now
                lastError = nil
            } catch is CancellationError {
                return
            } catch let error as SyncError {
                lastError = error.message
            } catch {
                lastError = "Couldn't reach the sync server. \(error.localizedDescription)"
            }
        } while runAgain
    }

    /// Delete the records this device no longer has, everywhere.
    func confirmMassDelete() {
        allowMassDelete = true
        pendingMassDelete = nil
        Task { await syncNow() }
    }

    /// Bring back everything on the server, keeping anything only this device has.
    func restoreFromCloud() {
        state.synced = [:]
        state.lastSeq = 0
        state.started = false
        state.save()
        pendingMassDelete = nil
        Task { await syncNow() }
    }

    // MARK: Push

    private struct LocalRecord {
        var kind: SyncKind
        var id: String
        var json: Data
        var hash: String
    }

    private func localRecords(_ library: Library) -> [String: LocalRecord] {
        var result: [String: LocalRecord] = [:]
        func add<T: Encodable & Identifiable>(_ kind: SyncKind, _ items: [T]) where T.ID == UUID {
            for item in items {
                guard let json = try? encoder.encode(item) else { continue }
                let id = item.id.uuidString
                result[Self.key(kind, id)] = LocalRecord(kind: kind, id: id, json: json, hash: Self.hash(json))
            }
        }
        add(.collection, library.collections)
        add(.lot, library.lots)
        add(.sale, library.sales)
        add(.snapshot, library.snapshots)
        add(.show, library.shows)
        add(.event, library.events)
        return result
    }

    private func push(from library: Library) async throws {
        guard library.loadError == nil else {
            throw SyncError("Sync is paused because this device's library didn't load. Fix the library first, or use Restore from cloud.")
        }
        let current = localRecords(library)
        var upserts = current.filter { state.synced[$0.key] != $0.value.hash }
            .sorted { $0.key < $1.key }
            .map(\.value)
        let deletions = state.synced.keys.filter { current[$0] == nil }.sorted()

        if deletions.count > 25, deletions.count * 2 > state.synced.count, !allowMassDelete {
            pendingMassDelete = deletions.count
            throw SyncError("Sync is paused: this device would delete \(deletions.count) records everywhere.")
        }
        allowMassDelete = false
        pendingMassDelete = nil

        // Collections first, so a new lot never arrives before the collection it belongs to.
        upserts.sort { order($0.kind) < order($1.kind) }

        var batch: [[String: Any]] = []
        var batchKeys: [(key: String, hash: String?)] = []
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        func flush() async throws {
            guard !batch.isEmpty else { return }
            let body: [String: Any] = ["device": state.deviceID, "records": batch]
            _ = try await request("POST", "/v1/push", body: body)
            for entry in batchKeys {
                if let hash = entry.hash {
                    state.synced[entry.key] = hash
                } else {
                    state.synced.removeValue(forKey: entry.key)
                }
            }
            state.save()
            batch = []
            batchKeys = []
        }

        for record in upserts {
            let object = try JSONSerialization.jsonObject(with: record.json)
            batch.append(["kind": record.kind.rawValue, "id": record.id, "data": object, "updatedAt": now])
            batchKeys.append((Self.key(record.kind, record.id), record.hash))
            if batch.count == Self.pushLimit { try await flush() }
        }
        for key in deletions {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                state.synced.removeValue(forKey: key)
                continue
            }
            batch.append(["kind": parts[0], "id": parts[1], "deleted": true, "updatedAt": now])
            batchKeys.append((key, nil))
            if batch.count == Self.pushLimit { try await flush() }
        }
        try await flush()
    }

    private func order(_ kind: SyncKind) -> Int {
        SyncKind.allCases.firstIndex(of: kind) ?? 0
    }

    // MARK: Pull

    private func pull(into library: Library, firstSync: Bool) async throws {
        var more = true
        while more {
            let response = try await request("GET", "/v1/changes?since=\(state.lastSeq)", body: nil)
            let records = response["records"] as? [[String: Any]] ?? []
            var change = SyncChange()
            for record in records {
                guard let kindName = record["kind"] as? String,
                      let kind = SyncKind(rawValue: kindName),
                      let id = record["id"] as? String,
                      let uuid = UUID(uuidString: id) else { continue }
                let key = Self.key(kind, id)
                if (record["deleted"] as? Bool) == true {
                    change.deleted[kind, default: []].insert(uuid)
                    state.synced.removeValue(forKey: key)
                    continue
                }
                guard let object = record["data"], !(object is NSNull),
                      let json = try? JSONSerialization.data(withJSONObject: object) else { continue }
                guard let hash = decode(kind, json, into: &change) else { continue }
                state.synced[key] = hash
            }
            if !change.isEmpty {
                library.applySync(change, replacingBlankStart: firstSync)
            }
            if let latest = response["latest"] as? Int {
                state.lastSeq = max(state.lastSeq, latest)
            }
            state.save()
            more = (response["more"] as? Bool) == true && !records.isEmpty
        }
    }

    /// Decodes one record into the change and returns its hash in this app's own encoding,
    /// so it compares equal to the same record read from the library.
    private func decode(_ kind: SyncKind, _ json: Data, into change: inout SyncChange) -> String? {
        func canonical<T: Codable>(_ type: T.Type) -> (T, String)? {
            guard let value = try? decoder.decode(type, from: json),
                  let encoded = try? encoder.encode(value) else { return nil }
            return (value, Self.hash(encoded))
        }
        switch kind {
        case .collection:
            guard let decoded = canonical(CardCollection.self) else { return nil }
            change.collections.append(decoded.0)
            return decoded.1
        case .lot:
            guard let decoded = canonical(Lot.self) else { return nil }
            change.lots.append(decoded.0)
            return decoded.1
        case .sale:
            guard let decoded = canonical(SaleRecord.self) else { return nil }
            change.sales.append(decoded.0)
            return decoded.1
        case .snapshot:
            guard let decoded = canonical(PortfolioSnapshot.self) else { return nil }
            change.snapshots.append(decoded.0)
            return decoded.1
        case .show:
            guard let decoded = canonical(ShowSession.self) else { return nil }
            change.shows.append(decoded.0)
            return decoded.1
        case .event:
            guard let decoded = canonical(ShowEvent.self) else { return nil }
            change.events.append(decoded.0)
            return decoded.1
        }
    }

    // MARK: Network

    func testConnection() async -> String? {
        do {
            let response = try await request("GET", "/v1/health", body: nil)
            return (response["ok"] as? Bool) == true ? nil : "The server answered, but not as expected."
        } catch let error as SyncError {
            return error.message
        } catch {
            return "Couldn't reach the sync server. \(error.localizedDescription)"
        }
    }

    private func request(_ method: String, _ path: String, body: [String: Any]?) async throws -> [String: Any] {
        guard let key = SyncKeychain.read(), let url = URL(string: address + path) else {
            throw SyncError("Sync isn't set up yet.")
        }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch status {
        case 200..<300:
            return object
        case 401:
            throw SyncError("The sync key doesn't match the server's SYNC_TOKEN.")
        case 404 where object.isEmpty:
            throw SyncError("No sync server at that address.")
        default:
            let message = object["error"] as? String ?? "HTTP \(status)"
            throw SyncError("The sync server said: \(message)")
        }
    }

    private static func key(_ kind: SyncKind, _ id: String) -> String {
        "\(kind.rawValue)/\(id)"
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct SyncError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// What this device has already sent and received. Kept outside iCloud on purpose.
private struct SyncState: Codable {
    var deviceID: String
    var lastSeq: Int = 0
    var started = false
    var synced: [String: String] = [:]

    init(deviceID: String = SyncState.makeDeviceID()) {
        self.deviceID = deviceID
    }

    static var fileURL: URL {
        TrackerStore.localDirectory().appendingPathComponent("sync-state.json")
    }

    static func load() -> SyncState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else {
            return SyncState()
        }
        return state
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    private static func makeDeviceID() -> String {
        #if os(macOS)
        let name = Host.current().localizedName ?? "Mac"
        #else
        let name = "iPhone"
        #endif
        return "\(name)-\(UUID().uuidString.prefix(6))"
    }
}

private enum SyncKeychain {
    static let service = "EmeraldaTracker.Sync"
    static let account = "sync-key"

    static func read() -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    static func save(_ value: String) {
        delete()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: Data(value.utf8)
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func delete() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    static func read() -> String? {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #else
        return UIPasteboard.general.string
        #endif
    }
}

// MARK: Settings

struct SyncSettingsSection: View {
    @State private var sync = SyncEngine.shared
    @State private var address = SyncEngine.shared.address
    @State private var key = ""
    @State private var note: String?
    @State private var testing = false
    @State private var showAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sync")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)

            statusLine

            if sync.isConfigured {
                HStack(spacing: 8) {
                    Button(sync.phase == .syncing ? "Syncing…" : "Sync now") {
                        Task { await sync.syncNow() }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(sync.phase == .syncing)
                    Button("Copy setup code") {
                        if let code = sync.setupCode {
                            Clipboard.copy(code)
                            note = "Copied. Paste it into Settings → Sync on your other device."
                            SoundFX.shared.play(.success)
                        }
                    }
                    .buttonStyle(QuietButtonStyle())
                    Button("Edit") { showAdvanced.toggle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.faint)
                }
            } else {
                Button("Paste setup code") {
                    if let text = Clipboard.read(), sync.applySetupCode(text) {
                        address = sync.address
                        note = "Connected. Your library will sync in a moment."
                        SoundFX.shared.play(.success)
                    } else {
                        note = "The clipboard doesn't hold a setup code. Copy it from Settings → Sync on the device that's already set up."
                        SoundFX.shared.play(.error)
                    }
                }
                .buttonStyle(GoldButtonStyle(enabled: true))
            }

            if let count = sync.pendingMassDelete {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This device no longer has \(count) records the other devices still have. That usually means its library was replaced or reset.")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Restore from cloud") { sync.restoreFromCloud() }
                            .buttonStyle(GoldButtonStyle(enabled: true))
                        Button("Delete them everywhere") { sync.confirmMassDelete() }
                            .buttonStyle(QuietButtonStyle())
                    }
                }
            }

            if showAdvanced || !sync.isConfigured {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Server address (https://emeralda-sync.….workers.dev)", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    HStack(spacing: 8) {
                        SecureField(sync.hasKey ? "Key saved — type a new one to replace it" : "Sync key", text: $key)
                            .textFieldStyle(.roundedBorder)
                        Button("New key") {
                            key = SyncEngine.makeKey()
                            Clipboard.copy(key)
                            note = "A new key is copied. Save it as the SYNC_TOKEN secret on GitHub, then press Save here."
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                    HStack(spacing: 8) {
                        Button("Save") {
                            sync.configure(address: address, key: key.isEmpty ? nil : key)
                            key = ""
                            showAdvanced = false
                            note = sync.isConfigured ? "Saved. Syncing…" : "Add both the address and the key."
                        }
                        .buttonStyle(GoldButtonStyle(enabled: !address.trimmingCharacters(in: .whitespaces).isEmpty))
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button(testing ? "Testing…" : "Test") {
                            testing = true
                            Task {
                                if !address.isEmpty, address != sync.address || !key.isEmpty {
                                    sync.configure(address: address, key: key.isEmpty ? nil : key)
                                    key = ""
                                }
                                let problem = await sync.testConnection()
                                note = problem ?? "The server answered and the key works."
                                SoundFX.shared.play(problem == nil ? .success : .error)
                                testing = false
                            }
                        }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(testing || !sync.hasKey && key.isEmpty)
                        if sync.isConfigured {
                            Button("Turn off") {
                                sync.turnOff()
                                address = ""
                                note = "Sync is off on this device. Nothing was deleted."
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                        }
                    }
                }
            }

            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Keeps your Mac and iPhone in step through your own free Cloudflare server. Each card, sale and collection syncs on its own, so editing on both devices doesn't overwrite anything, and every change is kept on the server so a mistake can be undone. The key stays in your Keychain.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
        }
        if let error = sync.lastError {
            Text(error)
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dotColor: Color {
        if !sync.isConfigured { return Theme.faint }
        if sync.lastError != nil { return .orange }
        return .green
    }

    private var statusText: String {
        guard sync.isConfigured else { return "Not set up" }
        if sync.phase == .syncing { return "Syncing…" }
        guard let last = sync.lastSynced else { return "Connecting…" }
        return "Synced \(last.formatted(.relative(presentation: .named)))"
    }
}
