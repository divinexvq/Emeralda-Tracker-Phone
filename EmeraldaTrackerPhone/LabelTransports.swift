import CoreBluetooth
import Foundation
import Observation
#if os(macOS)
import Darwin
#endif

// Ways to reach the label printer.
// Bluetooth LE: the AumiLabel printers also advertise over BLE (the Kmart listing says the app works on iOS),
// so the app finds the printer, picks its write characteristic and listens on its notify characteristic.
// Serial (Mac): if the printer is paired as a classic Bluetooth serial port it shows up as /dev/cu.*.

enum LabelTransportError: LocalizedError {
    case bluetoothOff, notFound, noWriteCharacteristic, disconnected, serial(String)
    var errorDescription: String? {
        switch self {
        case .bluetoothOff: "Bluetooth is off or not allowed for Emeralda Tracker."
        case .notFound: "The printer wasn’t found. Turn it on and keep it close."
        case .noWriteCharacteristic: "Connected, but this device has no way to send it print data. It may not be the label printer."
        case .disconnected: "The printer disconnected."
        case .serial(let message): message
        }
    }
}

struct FoundPrinter: Identifiable, Hashable {
    var id: UUID
    var name: String
    var rssi: Int
    var likely: Bool
}

@MainActor
@Observable
final class BLEPrinterScanner: NSObject, CBCentralManagerDelegate {
    static let shared = BLEPrinterScanner()

    private(set) var found: [FoundPrinter] = []
    private(set) var scanning = false
    private(set) var poweredOn = false
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var connectWaiters: [UUID: CheckedContinuation<CBPeripheral, Error>] = [:]
    @ObservationIgnored private var powerWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var transports: [UUID: BLELabelTransport] = [:]

    static func looksLikePrinter(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["aumi", "label", "al-", "al_", "jlr", "anko", "print", "lp", "d11", "d110", "p15"].contains { n.contains($0) } || n.hasPrefix("al")
    }

    private func manager() -> CBCentralManager {
        if let central { return central }
        let made = CBCentralManager(delegate: self, queue: .main)
        central = made
        return made
    }

    private func waitForPower() async {
        let c = manager()
        if c.state == .poweredOn { return }
        await withCheckedContinuation { powerWaiters.append($0) }
    }

    func startScan() async {
        await waitForPower()
        guard poweredOn else { return }
        found = []
        scanning = true
        manager().scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        try? await Task.sleep(nanoseconds: 12_000_000_000)
        stopScan()
    }

    func stopScan() {
        central?.stopScan()
        scanning = false
    }

    func connect(_ id: UUID) async throws -> BLELabelTransport {
        await waitForPower()
        guard poweredOn else { throw LabelTransportError.bluetoothOff }
        let c = manager()
        let peripheral: CBPeripheral
        if let known = peripherals[id] { peripheral = known } else if let again = c.retrievePeripherals(withIdentifiers: [id]).first { peripheral = again } else { throw LabelTransportError.notFound }
        peripherals[id] = peripheral
        stopScan()
        let connected: CBPeripheral = try await withCheckedThrowingContinuation { continuation in
            connectWaiters[id] = continuation
            c.connect(peripheral)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if let waiter = self.connectWaiters.removeValue(forKey: id) {
                    c.cancelPeripheralConnection(peripheral)
                    waiter.resume(throwing: LabelTransportError.notFound)
                }
            }
        }
        let transport = BLELabelTransport(peripheral: connected, central: c)
        transports[id] = transport
        try await transport.discover()
        return transport
    }

    // MARK: CBCentralManagerDelegate

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            poweredOn = central.state == .poweredOn
            if central.state != .unknown && central.state != .resetting {
                let waiters = powerWaiters
                powerWaiters = []
                waiters.forEach { $0.resume() }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
            guard !name.isEmpty else { return }
            peripherals[peripheral.identifier] = peripheral
            let entry = FoundPrinter(id: peripheral.identifier, name: name, rssi: RSSI.intValue, likely: Self.looksLikePrinter(name))
            if let i = found.firstIndex(where: { $0.id == entry.id }) { found[i] = entry } else { found.append(entry) }
            found.sort { ($0.likely ? 1 : 0, $0.rssi) > ($1.likely ? 1 : 0, $1.rssi) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { connectWaiters.removeValue(forKey: peripheral.identifier)?.resume(returning: peripheral) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { connectWaiters.removeValue(forKey: peripheral.identifier)?.resume(throwing: error ?? LabelTransportError.notFound) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            transports.removeValue(forKey: peripheral.identifier)?.disconnected()
        }
    }
}

final class BLELabelTransport: NSObject, LabelTransport, CBPeripheralDelegate, @unchecked Sendable {
    let peripheral: CBPeripheral
    weak var central: CBCentralManager?
    var onReceive: ((String) -> Void)?
    var onDisconnect: (() -> Void)?
    private var writeCharacteristic: CBCharacteristic?
    private var discoverWaiter: CheckedContinuation<Void, Error>?
    private var pendingServices = 0
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    private var writeWaiter: CheckedContinuation<Void, Error>?

    var name: String { peripheral.name ?? "Label printer" }

    // Write characteristics used by common BLE label and receipt printers, best first.
    private static let preferred = ["49535343-8841-43F4-A8D4-ECBE34729BB3", "FF02", "FFE1", "2AF1", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F", "FFF2", "AE01", "FF01"]

    init(peripheral: CBPeripheral, central: CBCentralManager) {
        self.peripheral = peripheral
        self.central = central
        super.init()
        peripheral.delegate = self
    }

    func discover() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            discoverWaiter = continuation
            peripheral.discoverServices(nil)
        }
        guard writeCharacteristic != nil else { throw LabelTransportError.noWriteCharacteristic }
    }

    func write(_ data: Data) async throws {
        guard peripheral.state == .connected, let characteristic = writeCharacteristic else { throw LabelTransportError.disconnected }
        let withResponse = !characteristic.properties.contains(.writeWithoutResponse)
        let type: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
        let chunk = max(20, peripheral.maximumWriteValueLength(for: type))
        var at = 0
        while at < data.count {
            let end = min(at + chunk, data.count)
            let piece = data.subdata(in: at..<end)
            if withResponse {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    writeWaiter = continuation
                    peripheral.writeValue(piece, for: characteristic, type: .withResponse)
                }
            } else {
                while !peripheral.canSendWriteWithoutResponse {
                    await withCheckedContinuation { readyWaiters.append($0) }
                }
                peripheral.writeValue(piece, for: characteristic, type: .withoutResponse)
                try? await Task.sleep(nanoseconds: 4_000_000)
            }
            at = end
        }
    }

    func close() {
        if let central { central.cancelPeripheralConnection(peripheral) }
    }

    func disconnected() {
        writeWaiter?.resume(throwing: LabelTransportError.disconnected)
        writeWaiter = nil
        readyWaiters.forEach { $0.resume() }
        readyWaiters = []
        onDisconnect?()
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        pendingServices = services.count
        if services.isEmpty { finishDiscovery() }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.properties.contains(.notify) || c.properties.contains(.indicate) { peripheral.setNotifyValue(true, for: c) }
        }
        pendingServices -= 1
        if pendingServices <= 0 { finishDiscovery() }
    }

    private func finishDiscovery() {
        let all = (peripheral.services ?? []).flatMap { $0.characteristics ?? [] }
        let writable = all.filter { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
        writeCharacteristic = Self.preferred.lazy.compactMap { id in writable.first { $0.uuid.uuidString.uppercased() == id } }.first
            ?? writable.first { $0.properties.contains(.writeWithoutResponse) }
            ?? writable.first
        discoverWaiter?.resume()
        discoverWaiter = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value, !value.isEmpty else { return }
        onReceive?(String(value.map { Character(UnicodeScalar($0)) }))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { writeWaiter?.resume(throwing: error) } else { writeWaiter?.resume() }
        writeWaiter = nil
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        let waiters = readyWaiters
        readyWaiters = []
        waiters.forEach { $0.resume() }
    }
}

#if os(macOS)
/// A classic Bluetooth serial port (/dev/cu.*) at 115200 baud, as the Card Identifier uses on Windows.
final class SerialLabelTransport: LabelTransport, @unchecked Sendable {
    let path: String
    var onReceive: ((String) -> Void)?
    private var fd: Int32 = -1
    private var reader: Thread?

    var name: String { (path as NSString).lastPathComponent }

    static func ports() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.filter { $0.hasPrefix("cu.") && !$0.contains("Bluetooth-Incoming") && !$0.contains("debug-console") && !$0.contains("wlan") }
            .sorted().map { "/dev/\($0)" }
    }

    init(path: String) throws {
        self.path = path
        fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw LabelTransportError.serial("Couldn’t open \(path): \(String(cString: strerror(errno)))") }
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(B115200))
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tcsetattr(fd, TCSANOW, &t)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        let handle = fd
        let thread = Thread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 256)
            while true {
                let n = read(handle, &buffer, 256)
                if n <= 0 { break }
                let text = String(buffer[0..<n].map { Character(UnicodeScalar($0)) })
                self?.onReceive?(text)
            }
        }
        reader = thread
        thread.start()
    }

    func write(_ data: Data) async throws {
        let handle = fd
        guard handle >= 0 else { throw LabelTransportError.disconnected }
        let written = data.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, data.count) }
        if written < 0 { throw LabelTransportError.serial(String(cString: strerror(errno))) }
    }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }
}
#endif
