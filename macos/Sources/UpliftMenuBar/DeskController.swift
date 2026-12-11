import AppKit
import CoreBluetooth
import os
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
    /// Commands not yet written, in order. A command leaves once written, withdrawn, or dropped.
    private var pending: [PendingCommand] = []
    private var nextCommandID = 0
    /// Writes `pending` while the link it started on is up; see `startSending()`.
    private var sender: Task<Void, Never>?
    /// The sender's current wait between wake frames; Stop cancels it so it goes out at once.
    private var wakeDelay: Task<Void, Never>?
    /// The sender's wait on CoreBluetooth: buffer space for a write without response, or the
    /// adapter's acknowledgment of a write with response. Resumed with a failure, or nil.
    private var awaitingTransport: CheckedContinuation<String?, Never>?
    /// Changes whenever the link is dropped, so a sender from an earlier link stops before writing.
    private var linkGeneration = 0
    /// Ids of commands whose caller was cancelled. The cancellation handler runs off the main actor,
    /// so it records the id here at once; the sender checks this set right before each write, and
    /// `withdraw` clears the id once the main actor removes the command.
    nonisolated private let cancelledCommands = OSAllocatedUnfairLock(initialState: Set<Int>())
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
        enqueue(makeCommand(opcode, sent: nil))
    }

    /// Like `perform(_:)`, but returns once Bluetooth accepts the command for sending and throws the
    /// reason when it is dropped instead. The adapter doesn't acknowledge commands, so returning means
    /// sent, not moved. Fails at once while Bluetooth is off or denied. The sender's last check before
    /// the write is the cutoff for cancelling the caller: a cancellation registered before it withdraws
    /// the command and throws `CancellationError`; one registered after it, even before the write, is
    /// too late, and the command is sent and reported as success.
    func performAndWait(_ opcode: Opcode) async throws {
        switch central.state {
        case .poweredOff, .unauthorized, .unsupported:
            throw DeskCommandError(Self.message(for: central))
        default:
            break
        }
        guard wantsConnection else { throw DeskCommandError("Not connected to the desk") }
        nextCommandID += 1
        let id = nextCommandID
        try await withTaskCancellationHandler {
            try await enqueueAndWait(opcode, id: id)
        } onCancel: {
            cancelledCommands.withLock { _ = $0.insert(id) }
            Task { @MainActor in self.withdraw(id) }
        }
    }

    func shutdown() {
        dropForTeardown("Uplift Connect is quitting")
        wantsConnection = false
        sleepObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        sleepObservers.removeAll()
        stopAttempts()
        dropLink()
        phase = .idle
    }

    // MARK: Connection

    private var savedIdentifier: UUID? {
        get { AppVariant.defaults.string(forKey: Self.savedIdentifierKey).flatMap(UUID.init(uuidString:)) }
        set { AppVariant.defaults.set(newValue?.uuidString, forKey: Self.savedIdentifierKey) }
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
        // Sync goes first, ahead of the commands that waited for the connection.
        pending.insert(makeCommand(.sync, sent: nil), at: 0)
        startSending()
    }

    /// Reports `message` in the status line and drops queued commands; retrying continues.
    private func reportFailure(_ message: String) {
        dropForTeardown(message)
        errorMessage = message
    }

    private func fail(_ message: String) {
        reportFailure(message)
        dropLink()
        phase = .searching
        scheduleRetry()
    }

    /// Cancels the connection (or pending connect) and forgets the link. Leaves `phase` alone.
    /// Callers that know why the link dropped call `dropForTeardown` first, so commands report that reason.
    private func dropLink() {
        if phase == .ready { dropPending("The desk disconnected before the command was sent") }
        sender?.cancel()
        sender = nil
        wakeDelay?.cancel()
        wakeDelay = nil
        finishTransport("The desk disconnected before confirming the command")
        linkGeneration += 1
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
        dropForTeardown("The Mac is going to sleep")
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

    /// A command not yet written, and the caller waiting for it to reach the desk.
    private struct PendingCommand {
        let id: Int
        let opcode: Opcode
        let sent: CheckedContinuation<Void, any Error>?
    }

    private func makeCommand(_ opcode: Opcode, sent: CheckedContinuation<Void, any Error>?) -> PendingCommand {
        nextCommandID += 1
        return PendingCommand(id: nextCommandID, opcode: opcode, sent: sent)
    }

    /// Queues `command`. Stop goes to the front and drops every queued command but sync, so a
    /// movement nobody has sent yet can't run after it, and it cuts short the sender's wake delay
    /// so it doesn't wait for the wakes of the move it replaced.
    private func enqueue(_ command: PendingCommand) {
        if command.opcode == .stop {
            dropPending("Stopped before the command was sent", keeping: { $0.opcode == .sync })
            pending.insert(command, at: 0)
            wakeDelay?.cancel()
        } else {
            pending.append(command)
        }
        if phase == .ready {
            startSending()
        } else {
            ensureConnected()
        }
    }

    /// Drops queued commands, including one in its wake delay, except those `keep` selects, and
    /// tells their callers why.
    private func dropPending(_ reason: String, keeping keep: (PendingCommand) -> Bool = { _ in false }) {
        let dropped = pending.filter { !keep($0) }
        pending.removeAll { !keep($0) }
        for command in dropped { command.sent?.resume(throwing: DeskCommandError(reason)) }
    }

    /// The link is going away for `reason`: fails queued commands with it, and a write already sent
    /// but still awaiting the adapter's acknowledgment as unconfirmed.
    private func dropForTeardown(_ reason: String) {
        dropPending(reason)
        finishTransport("The desk didn't confirm the command: \(reason)")
    }

    /// Removes a command whose caller stopped waiting, unless it has already been written.
    private func withdraw(_ id: Int) {
        cancelledCommands.withLock { _ = $0.remove(id) }
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).sent?.resume(throwing: CancellationError())
    }

    private func callerCancelled(_ id: Int) -> Bool {
        cancelledCommands.withLock { $0.contains(id) }
    }

    /// Queues `opcode` and waits until it is written; throws at once if the caller is already cancelled.
    private func enqueueAndWait(_ opcode: Opcode, id: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                enqueue(PendingCommand(id: id, opcode: opcode, sent: continuation))
            }
        }
    }

    /// Writes `pending` in order while the current link stays up: wake×3 then each command, except
    /// stop, which goes out immediately since the desk is awake while moving. A command leaves the
    /// queue when it is written, so a drop before then fails it with the drop's reason, and nothing
    /// queued on one link is written to the next. A sender from a dropped link returns as soon as it
    /// resumes.
    private func startSending() {
        guard sender == nil, phase == .ready else { return }
        let generation = linkGeneration
        sender = Task { [weak self] in
            sending: while let self, self.linkGeneration == generation {
                guard let command = self.pending.first else {
                    self.sender = nil
                    return
                }
                if self.callerCancelled(command.id) {
                    self.withdraw(command.id)
                    continue
                }
                if command.opcode != .stop {
                    var wakes = 0
                    while wakes < 3, self.pending.first?.id == command.id {
                        // Skip the wake if Stop or a withdrawal replaced the command while it waited
                        // for CoreBluetooth, so Stop gets the next write.
                        let woke = await self.transmit(.wake) { self.pending.first?.id == command.id }
                        guard self.linkGeneration == generation else { return }
                        if case .failed(let reason) = woke {
                            // The adapter rejected the wake. Fail the moves waiting on wakes now rather
                            // than leave callers waiting or retry them later; a queued Stop still goes.
                            self.dropPending(reason, keeping: { $0.opcode == .stop })
                            continue sending
                        }
                        // Stop or a withdrawal replaced the command while the wake waited for CoreBluetooth.
                        guard self.pending.first?.id == command.id else { break }
                        let delay = Task { _ = try? await Task.sleep(for: Self.wakeInterval) }
                        self.wakeDelay = delay
                        await delay.value
                        guard self.linkGeneration == generation else { return }
                        wakes += 1
                    }
                    // Withdrawn, dropped, or replaced during the wakes: move on to whatever is first now.
                    guard self.pending.first?.id == command.id else { continue }
                }
                var claimed = false
                let result = await self.transmit(command.opcode) {
                    // The cancellation cutoff: a cancellation registered after this check, even before
                    // the write, is too late, and the command is sent. Nothing suspends between the two.
                    guard self.pending.first?.id == command.id, !self.callerCancelled(command.id) else { return false }
                    self.pending.removeFirst()
                    claimed = true
                    return true
                }
                switch result {
                case .accepted:
                    command.sent?.resume()
                case .failed(let reason) where claimed:
                    command.sent?.resume(throwing: DeskCommandError(reason))
                case .failed(let reason):
                    // Not written. A dropped link already failed it; otherwise fail the queue with the
                    // reason, so no caller waits on a command that will be retried later.
                    guard self.linkGeneration == generation else { return }
                    self.dropPending(reason)
                case .declined:
                    // Withdrawn, cancelled, or replaced while waiting for CoreBluetooth; the next pass
                    // handles whatever is first.
                    break
                }
            }
        }
    }

    private enum TransmitResult {
        case accepted
        case declined
        case failed(String)
    }

    /// Writes `opcode` once CoreBluetooth can take it. A write without response waits for buffer
    /// space and counts as accepted once written into it; a write with response counts once the
    /// adapter acknowledges it. `claim` runs right before the write with no suspension in between,
    /// and returning false skips the write. Accepted means sent: the adapter never confirms that the
    /// desk acted on a command.
    private func transmit(_ opcode: Opcode, claim: () -> Bool = { true }) async -> TransmitResult {
        guard let peripheral, let characteristic = writeCharacteristic else {
            return .failed("The desk disconnected before the command was sent")
        }
        let withoutResponse = characteristic.properties.contains(.writeWithoutResponse)
        while withoutResponse, !peripheral.canSendWriteWithoutResponse {
            if let failure = await awaitTransport() { return .failed(failure) }
            guard self.peripheral === peripheral, phase == .ready else {
                return .failed("The desk disconnected before the command was sent")
            }
        }
        guard claim() else { return .declined }
        peripheral.writeValue(Data(opcode.frame), for: characteristic, type: withoutResponse ? .withoutResponse : .withResponse)
        guard !withoutResponse else { return .accepted }
        if let failure = await awaitTransport() { return .failed(failure) }
        return .accepted
    }

    /// Waits until a delegate callback or `dropLink` calls `finishTransport`; returns its failure, or nil.
    private func awaitTransport() async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            awaitingTransport = continuation
        }
    }

    private func finishTransport(_ failure: String?) {
        let waiting = awaitingTransport
        awaitingTransport = nil
        waiting?.resume(returning: failure)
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

/// Why a command didn't reach the desk; Siri and Shortcuts show the message.
struct DeskCommandError: LocalizedError, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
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
            dropForTeardown(Self.message(for: central))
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
        dropForTeardown(message ?? "The desk disconnected")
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

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        finishTransport(nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == Self.writeUUID else { return }
        finishTransport(error.map { "The desk rejected the command: \($0.localizedDescription)" })
    }
}
