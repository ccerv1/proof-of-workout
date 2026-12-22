import CoreBluetooth
import RingCore

/// The Bluetooth connection to one ring. Runs one request at a time.
@MainActor
final class RingLink: NSObject, RingTransport {
    enum Failure: LocalizedError {
        case bluetoothOff, notAuthorized, notFound, stalePairing, timedOut

        var errorDescription: String? {
            switch self {
            case .bluetoothOff: return "Bluetooth is off."
            case .notAuthorized: return "Allow Bluetooth for this app in Settings."
            case .notFound:
                return "No ring found. Put it on its powered charger next to the phone, and close the Oura app."
            case .stalePairing:
                return "The ring no longer recognizes this iPhone. In Settings → Bluetooth, forget the ring, then try again."
            case .timedOut: return "The ring did not finish connecting. Keep it close and try again."
            }
        }
    }

    private struct Request {
        let id: Int
        let isLast: (Packet) -> Bool
        var packets: [Packet] = []
        let continuation: CheckedContinuation<[Packet], Error>
    }

    private static let service = CBUUID(string: RingUUID.service)
    private static let savedRing = "ringPeripheral"

    var onLiveBeat: ((Double) -> Void)?
    var onDisconnect: (() -> Void)?

    // Created on first use, because creating it shows the permission prompt.
    private lazy var central = CBCentralManager(delegate: self, queue: .main)
    private var peripheral: CBPeripheral?
    private var writer: CBCharacteristic?
    private var candidates: [(peripheral: CBPeripheral, rssi: Int)] = []

    private var ready: CheckedContinuation<Void, Error>?
    private var request: Request?
    private var requestCount = 0
    private var idleTimer: Task<Void, Never>?

    var isConnected: Bool { writer != nil }

    // MARK: Connecting

    func connect() async throws {
        if isConnected { return }
        try await waitForBluetooth()

        // Try the known ring first. After a factory reset it can come back under
        // a new identifier, so fall back to scanning.
        if let saved = UserDefaults.standard.string(forKey: Self.savedRing).flatMap(UUID.init),
           let known = central.retrievePeripherals(withIdentifiers: [saved]).first {
            do {
                return try await open(known)
            } catch Failure.timedOut {}
        }
        try await open(try await findRing())
    }

    func disconnect() {
        guard let peripheral else { return }
        central.cancelPeripheralConnection(peripheral)
        closed(by: RingError.interrupted)
    }

    private func waitForBluetooth() async throws {
        for _ in 0..<100 {
            switch central.state {
            case .poweredOn: return
            case .poweredOff: throw Failure.bluetoothOff
            case .unauthorized, .unsupported: throw Failure.notAuthorized
            default: try await Task.sleep(for: .milliseconds(200))
            }
        }
        throw Failure.bluetoothOff
    }

    /// The closest ring wins, after a short look around.
    private func findRing() async throws -> CBPeripheral {
        if let held = central.retrieveConnectedPeripherals(withServices: [Self.service]).first { return held }
        candidates = []
        central.scanForPeripherals(withServices: [Self.service])
        defer { central.stopScan() }
        for _ in 0..<20 {
            try await Task.sleep(for: .seconds(1))
            if !candidates.isEmpty {
                try await Task.sleep(for: .seconds(2))
                return candidates.max { $0.rssi < $1.rssi }!.peripheral
            }
        }
        throw Failure.notFound
    }

    private func open(_ target: CBPeripheral) async throws {
        peripheral = target
        target.delegate = self
        let deadline = Task { [weak self] in
            try await Task.sleep(for: .seconds(12))
            guard let self else { return }
            // Once connected, leave time to answer the iOS pairing prompt.
            if target.state == .connected { try await Task.sleep(for: .seconds(45)) }
            if self.ready != nil {
                self.central.cancelPeripheralConnection(target)
                self.closed(by: Failure.timedOut)
            }
        }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            central.connect(target)
        }
        UserDefaults.standard.set(target.identifier.uuidString, forKey: Self.savedRing)
    }

    private func closed(by error: Error) {
        let wasConnected = isConnected
        peripheral?.delegate = nil
        peripheral = nil
        writer = nil
        ready?.resume(throwing: error)
        ready = nil
        finishRequest(.failure(error))
        if wasConnected { onDisconnect?() }
    }

    private func explain(_ error: Error?) -> Error {
        guard let error else { return RingError.interrupted }
        if let code = (error as? CBError)?.code,
           code == .peerRemovedPairingInformation || code == .encryptionTimedOut {
            return Failure.stalePairing
        }
        if let code = (error as? CBATTError)?.code,
           code == .insufficientAuthentication || code == .insufficientEncryption {
            return Failure.stalePairing
        }
        return error
    }

    // MARK: Requests

    func exchange(_ bytes: [UInt8], until isLast: @escaping (Packet) -> Bool) async throws -> [Packet] {
        guard isConnected, request == nil else { throw RingError.interrupted }
        requestCount += 1
        let id = requestCount
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                request = Request(id: id, isLast: isLast, continuation: continuation)
                restartIdleTimer()
                send(bytes)
            }
        } onCancel: {
            Task { @MainActor in
                if self.request?.id == id { self.finishRequest(.failure(CancellationError())) }
            }
        }
    }

    /// Sends without waiting for an answer.
    func send(_ bytes: [UInt8]) {
        guard let peripheral, let writer else { return }
        peripheral.writeValue(Data(bytes), for: writer, type: .withResponse)
    }

    /// Large batches take a while, so only silence counts as a failure.
    private func restartIdleTimer() {
        idleTimer?.cancel()
        idleTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.finishRequest(.failure(RingError.interrupted)) }
        }
    }

    private func finishRequest(_ result: Result<[Packet], Error>) {
        idleTimer?.cancel()
        guard let finished = request else { return }
        request = nil
        finished.continuation.resume(with: result)
    }

    private func received(_ data: Data) {
        for packet in Packet.parse([UInt8](data)) {
            if packet.extendedTag == 0x28 {
                if let bpm = LiveBeat.bpm(packet) { onLiveBeat?(bpm) }
                continue
            }
            guard request != nil else { continue }
            request!.packets.append(packet)
            restartIdleTimer()
            if request!.isLast(packet) { finishRequest(.success(request!.packets)) }
        }
    }
}

// CoreBluetooth calls back on the main queue, as requested in `central`.
extension RingLink: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn, peripheral != nil { closed(by: Failure.bluetoothOff) }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi: NSNumber
    ) {
        candidates.append((peripheral, rssi.intValue == 127 ? -127 : rssi.intValue))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral == self.peripheral { closed(by: explain(error)) }
    }

    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        if peripheral == self.peripheral { closed(by: explain(error)) }
    }
}

extension RingLink: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            central.cancelPeripheralConnection(peripheral)
            return closed(by: error.map(explain) ?? Failure.notFound)
        }
        peripheral.discoverCharacteristics(
            [CBUUID(string: RingUUID.write), CBUUID(string: RingUUID.notify)], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        guard let notify = service.characteristics?.first(where: { $0.uuid == CBUUID(string: RingUUID.notify) })
        else {
            central.cancelPeripheralConnection(peripheral)
            return closed(by: error.map(explain) ?? Failure.notFound)
        }
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard ready != nil else { return }
        let write = characteristic.service?.characteristics?.first { $0.uuid == CBUUID(string: RingUUID.write) }
        guard error == nil, let write else {
            central.cancelPeripheralConnection(peripheral)
            return closed(by: error.map(explain) ?? Failure.notFound)
        }
        writer = write
        ready?.resume()
        ready = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let data = characteristic.value { received(data) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { finishRequest(.failure(explain(error))) }
    }
}
