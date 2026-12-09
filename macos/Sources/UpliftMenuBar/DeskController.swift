import AppKit
import CoreBluetooth
import UpliftProtocol

/// Owns the BLE link to the desk. Connects at launch and stays connected so the height is always
/// known; reconnects on its own after the link drops (desk power loss, out of range, Mac sleep).
/// Other processes on this Mac reach the desk through this connection.
@MainActor
final class DeskController: NSObject {
    enum Phase: Equatable {
        /// Not trying to connect: not started, quitting, or the Mac is going to sleep.
        case idle
        case waitingForBluetooth
        case searching
        case connecting
        case ready
    }

    private static let serviceUUID = CBUUID(string: "FE60")
    private static let writeUUID = CBUUID(string: "FE61")
    private static let notifyUUID = CBUUID(string: "FE62")
    private static let savedIdentifierKey = "deskPeripheralIdentifier"

    /// How long an attempt may take before its failure is reported.
    private static let connectDeadline: Duration = .seconds(10)
    /// Pause after a failed attempt before starting a fresh one.
    private static let retryInterval: Duration = .seconds(30)
    /// How long to keep scanning for the remembered desk before settling for another one.
    private static let preferSavedFor: Duration = .seconds(3)
    private static let wakeInterval: Duration = .milliseconds(100)

    /// Called after any change that affects what the UI shows.
    var onChange: (() -> Void)?

    private(set) var phase: Phase = .idle { didSet { if phase != oldValue { onChange?() } } }
    /// Last height the desk reported; kept for display while disconnected.
    private(set) var height: DeskHeight? { didSet { if height != oldValue { onChange?() } } }
    /// Whether `height` was reported on the current connection.
    private(set) var heightIsLive = false { didSet { if heightIsLive != oldValue { onChange?() } } }
    private(set) var errorMessage: String? { didSet { if errorMessage != oldValue { onChange?() } } }

    /// The desk height while connected and known; nil otherwise.
    var liveHeight: DeskHeight? { heightIsLive ? height : nil }
    /// Identifies the connected desk, so per-desk state isn't carried over to another desk.
    var deskID: String? { peripheral?.identifier.uuidString }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    /// `peripheral` connected and the connection hasn't been cancelled since; a disconnect is
    /// only news while this holds.
    private var isLinked = false
    private var fallback: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var parser = NotificationParser()
    private var pending: [Opcode] = []
    private var sendChain: Task<Void, Never>?
    /// Either the deadline of the current attempt or the wait before the next one.
    private var attemptTask: Task<Void, Never>?
    private var fallbackTask: Task<Void, Never>?
    /// The last attempt failed and the next one is scheduled.
    private var isBackingOff = false
    private var wantsConnection = false
    private var isAsleep = false
    private var sleepObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var statusLine: String {
        let heightPart = height.map { "Height \($0.displayString)" } ?? "Height unknown"
        let statePart = switch phase {
        case .ready: "Connected"
        case .connecting: errorMessage.map { "\($0) — retrying" } ?? "Connecting…"
        case .searching: errorMessage.map { "\($0) — retrying" } ?? "Searching for desk…"
        case .waitingForBluetooth: errorMessage ?? "Waiting for Bluetooth…"
        case .idle: errorMessage ?? "Not connected"
        }
        return "\(heightPart) — \(statePart)"
    }

    // MARK: Public API

    /// Connects and keeps the connection up until `shutdown()`.
    func start() {
        guard !wantsConnection else { return }
        wantsConnection = true
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wake() }
            },
        ]
        beginConnection()
    }

    /// Retries right away if the last attempt failed and the next one is still waiting.
    func ensureConnected() {
        guard wantsConnection, !isAsleep, isBackingOff else { return }
        beginConnection()
    }

    /// Sends wake×3 then `opcode`; while disconnected the command waits for the current attempt
    /// and is dropped if that attempt fails.
    func perform(_ opcode: Opcode) {
        if phase == .ready {
            send(opcode)
        } else {
            pending.append(opcode)
            ensureConnected()
        }
    }

    func shutdown() {
        wantsConnection = false
        sleepObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        sleepObservers.removeAll()
        stopAttempts()
        dropLink()
        phase = .idle
    }

    // MARK: Connection

    private var savedIdentifier: UUID? {
        get { UserDefaults.standard.string(forKey: Self.savedIdentifierKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: Self.savedIdentifierKey) }
    }

    /// Starts a fresh attempt, abandoning any link in progress.
    private func beginConnection() {
        stopAttempts()
        dropLink()
        parser = NotificationParser()

        switch central.state {
        case .poweredOn:
            break
        case .unknown, .resetting:
            phase = .waitingForBluetooth
            return
        default:
            phase = .waitingForBluetooth
            reportFailure(Self.message(for: central))
            return
        }

        let saved = savedIdentifier
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
        if let match = connected.first(where: { $0.identifier == saved }) ?? connected.first {
            connect(match)
        } else {
            phase = .searching
            if let saved, let known = central.retrievePeripherals(withIdentifiers: [saved]).first {
                // A pending connect never times out: it completes whenever the desk is in range,
                // even after scanning stops. Scan too in case the remembered identifier is stale.
                peripheral = known
                central.connect(known)
            }
            central.scanForPeripherals(withServices: [Self.serviceUUID])
        }
        startDeadline()
    }

    private func connect(_ target: CBPeripheral) {
        if let current = peripheral, current !== target {
            central.cancelPeripheralConnection(current)
        }
        stopScanning()
        peripheral = target
        isLinked = false
        phase = .connecting
        central.connect(target)
    }

    private func startDeadline() {
        attemptTask?.cancel()
        attemptTask = Task { [weak self] in
            try? await Task.sleep(for: Self.connectDeadline)
            guard !Task.isCancelled, let self, self.phase != .ready else { return }
            if self.phase == .connecting {
                self.fail("Couldn't connect to desk")
            } else {
                // Leave the pending connect to the remembered desk outstanding.
                self.reportFailure("Desk not found")
                self.stopScanning()
                self.scheduleRetry()
            }
        }
    }

    private func scheduleRetry() {
        attemptTask?.cancel()
        isBackingOff = true
        attemptTask = Task { [weak self] in
            try? await Task.sleep(for: Self.retryInterval)
            guard !Task.isCancelled, let self else { return }
            self.beginConnection()
        }
    }

    private func stopAttempts() {
        attemptTask?.cancel()
        attemptTask = nil
        isBackingOff = false
    }

    private func stopScanning() {
        fallbackTask?.cancel()
        fallbackTask = nil
        fallback = nil
        if central.state == .poweredOn, central.isScanning { central.stopScan() }
    }

    private func becomeReady() {
        guard let peripheral else { return }
        stopAttempts()
        savedIdentifier = peripheral.identifier
        errorMessage = nil
        phase = .ready
        send(.sync)
        let queued = pending
        pending.removeAll()
        queued.forEach(send)
    }

    /// Reports `message` in the status line and drops queued commands; retrying continues.
    private func reportFailure(_ message: String) {
        pending.removeAll()
        errorMessage = message
    }

    private func fail(_ message: String) {
        reportFailure(message)
        dropLink()
        phase = .searching
        scheduleRetry()
    }

    /// Cancels the connection (or pending connect) and forgets the link. Leaves `phase` alone.
    private func dropLink() {
        sendChain?.cancel()
        sendChain = nil
        stopScanning()
        if let peripheral, central.state == .poweredOn {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        isLinked = false
        writeCharacteristic = nil
        heightIsLive = false
    }

    private func sleep() {
        isAsleep = true
        pending.removeAll()
        stopAttempts()
        dropLink()
        phase = .idle
    }

    private func wake() {
        guard isAsleep else { return }
        isAsleep = false
        if wantsConnection { beginConnection() }
    }

    // MARK: Commands

    /// Sends wake×3 then `opcode`; stop goes out immediately since the desk is awake while moving.
    private func send(_ opcode: Opcode) {
        let previous = sendChain
        let wakes = opcode == .stop ? 0 : 3
        sendChain = Task { [weak self] in
            await previous?.value
            for _ in 0..<wakes {
                guard !Task.isCancelled, let self else { return }
                self.write(.wake)
                try? await Task.sleep(for: Self.wakeInterval)
            }
            guard !Task.isCancelled, let self else { return }
            self.write(opcode)
        }
    }

    private func write(_ opcode: Opcode) {
        guard phase == .ready, let peripheral, let writeCharacteristic else { return }
        let type: CBCharacteristicWriteType =
            writeCharacteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(Data(opcode.frame), for: writeCharacteristic, type: type)
    }

    private static func message(for central: CBCentralManager) -> String {
        switch central.state {
        case .poweredOff: "Bluetooth is off"
        case .unauthorized: "Bluetooth access denied (System Settings › Privacy & Security)"
        case .unsupported: "Bluetooth LE unsupported"
        case .resetting: "Bluetooth is resetting"
        default: "Bluetooth unavailable"
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension DeskController: @MainActor CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard wantsConnection, !isAsleep, phase == .waitingForBluetooth else { return }
            errorMessage = nil
            beginConnection()
        case .unknown:
            break
        default:
            // Powering off or resetting invalidates every peripheral and pending connect.
            pending.removeAll()
            stopAttempts()
            dropLink()
            phase = wantsConnection && !isAsleep ? .waitingForBluetooth : .idle
            errorMessage = central.state == .resetting ? nil : Self.message(for: central)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard phase == .searching else { return }
        let saved = savedIdentifier
        if saved == nil || peripheral.identifier == saved {
            if peripheral === self.peripheral {
                // Already have a pending connect to it from retrievePeripherals.
                stopScanning()
                phase = .connecting
            } else {
                connect(peripheral)
            }
            return
        }
        // Some other desk: use it only if the remembered one doesn't show up soon.
        guard fallback == nil else { return }
        fallback = peripheral
        fallbackTask = Task { [weak self] in
            try? await Task.sleep(for: Self.preferSavedFor)
            guard !Task.isCancelled, let self, self.phase == .searching, let candidate = self.fallback else { return }
            self.connect(candidate)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        // May complete long after the attempt reported failure, when the desk comes back in range.
        isLinked = true
        stopScanning()
        phase = .connecting
        isBackingOff = false
        startDeadline()
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        fail("Couldn't connect: \(error?.localizedDescription ?? "unknown error")")
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        // Disconnects we asked for arrive after dropLink() has cleared `isLinked`.
        guard peripheral === self.peripheral, isLinked else { return }
        isLinked = false
        let message = error.map { "Disconnected: \($0.localizedDescription)" }
        guard phase == .ready else {
            // Dropped during setup: wait before trying again rather than looping.
            fail(message ?? "Desk disconnected during setup")
            return
        }
        pending.removeAll()
        errorMessage = message
        beginConnection()
    }
}

// MARK: - CBPeripheralDelegate

extension DeskController: @MainActor CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            fail("Desk service FE60 not found")
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard peripheral === self.peripheral else { return }
        let characteristics = service.characteristics ?? []
        guard let write = characteristics.first(where: { $0.uuid == Self.writeUUID }),
              let notify = characteristics.first(where: { $0.uuid == Self.notifyUUID })
        else {
            fail("Desk characteristics FE61/FE62 not found")
            return
        }
        writeCharacteristic = write
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === self.peripheral, characteristic.uuid == Self.notifyUUID else { return }
        if let error {
            fail("Couldn't subscribe to desk: \(error.localizedDescription)")
        } else if characteristic.isNotifying, phase != .ready {
            becomeReady()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == Self.notifyUUID,
              let value = characteristic.value
        else { return }
        for notification in parser.feed(value) {
            if case .height(let newHeight) = notification {
                height = newHeight
                heightIsLive = true
            }
        }
    }
}
