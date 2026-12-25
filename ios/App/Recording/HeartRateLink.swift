import Foundation
import Observation
import CoreBluetooth
import RecorderCore

enum HeartRateIntent: Equatable {
    case off, browse
    case preview(CaptureSource)
    case record(CaptureSource, generation: UUID)

    var source: CaptureSource? {
        switch self {
        case .preview(let source), .record(let source, _): source
        case .off, .browse: nil
        }
    }
    var generation: UUID? {
        if case .record(_, let generation) = self { generation } else { nil }
    }
}

struct HeartRateEnvelope {
    let id: String
    let packet: Data
    let source: CaptureSource
    let received: TimeMark
    let generation: UUID?
    let attempt: UUID

    var observation: HRObservation { HRObservation(id: id, packet: packet, delivered: received, source: source) }
}

struct HeartRateAttemptContext: Equatable {
    let id: UUID
    let intent: HeartRateIntent
}

/// Why the belt can't be heard.
enum HeartRateProblem {
    case noPermission, bluetoothOff, unsupported, notReady
    /// It is connected, but offers no heart rate.
    case noHeartRate
    case notConnected(cause: String)

    /// Bluetooth says when it is back. Everything else needs another attempt.
    var reconnects: Bool {
        switch self {
        case .noPermission, .bluetoothOff, .unsupported, .notReady: false
        case .noHeartRate, .notConnected: true
        }
    }
}

struct HeartRateLinkSnapshot {
    enum Phase: String {
        case idle = "Heart-rate capture is off"
        case waiting = "Waiting for Bluetooth"
        case browsing = "Choose your heart-rate belt"
        case connecting = "Connecting to the selected belt"
        case discovering = "Finding heart-rate measurement"
        case subscribing = "Enabling heart-rate notifications"
        case listening = "Receiving from the selected belt"
        case unavailable = "Heart-rate link unavailable"
    }
    struct Candidate: Identifiable {
        let source: CaptureSource
        let discovery: String
        var id: String { source.id }
    }
    var phase = Phase.idle
    var candidates: [Candidate] = []
    var source: CaptureSource?
    var latest: HRObservation?
    var packetCount = 0
    var usableReadingCount = 0
    var problem: HeartRateProblem?
}

enum HeartRateLinkEvent {
    case phase(HeartRateLinkSnapshot.Phase)
    case candidate(HeartRateLinkSnapshot.Candidate)
    case packet(HeartRateEnvelope)
    case unavailable(HeartRateProblem)
    case restart
}

@MainActor @Observable
final class HeartRateLink {
    private static let preferredBeltKey = "preferredHeartRateBelt"

    private(set) var snapshot = HeartRateLinkSnapshot()
    private(set) var intent = HeartRateIntent.off
    private(set) var currentContext: HeartRateAttemptContext?
    var onPacket: ((HeartRateEnvelope) -> Void)?
    var onProblem: ((HeartRateProblem, UUID?) -> Void)?
    private let clock: any RecordingClock
    private let nativeEnabled: Bool
    private let preferences: UserDefaults
    private var native: HeartRateNativeAttempt?
    private var retry: Task<Void, Never>?
    private var retryID: UUID?

    init(clock: any RecordingClock, nativeEnabled: Bool = true, preferences: UserDefaults = .standard) {
        self.clock = clock; self.nativeEnabled = nativeEnabled; self.preferences = preferences
    }

    func selectForPreview(_ source: CaptureSource) throws {
        preferences.set(try JSONEncoder().encode(source), forKey: Self.preferredBeltKey)
        setIntent(.preview(source))
    }

    func restorePreview() {
        guard intent == .off, let data = preferences.data(forKey: Self.preferredBeltKey),
              // The runner chooses the belt again if the last one can't be read.
              let source = try? JSONDecoder().decode(CaptureSource.self, from: data),
              source.bluetoothPeripheralID != nil else { return }
        setIntent(.preview(source))
    }

    func forgetBelt() {
        preferences.removeObject(forKey: Self.preferredBeltKey)
        setIntent(.off)
    }

    func setIntent(_ intent: HeartRateIntent) {
        guard self.intent != intent else { return }
        closeAttempt()
        self.intent = intent
        snapshot.source = intent.source; snapshot.latest = nil; snapshot.problem = nil
        if intent == .off { snapshot.phase = .idle; return }
        snapshot.packetCount = 0; snapshot.usableReadingCount = 0
        beginAttempt()
    }

    func previewIsFresh(source: CaptureSource) -> Bool {
        guard case .preview(let selected) = intent, selected == source else { return false }
        return snapshot.latest?.isFresh(at: clock.now()) == true
    }

    func receive(_ event: HeartRateLinkEvent, context: HeartRateAttemptContext) {
        guard context == currentContext, context.intent == intent else { return }
        switch event {
        case .phase(let phase):
            snapshot.phase = phase
            if phase == .listening { snapshot.problem = nil }
        case .candidate(let candidate):
            guard intent == .browse, !snapshot.candidates.contains(where: { $0.id == candidate.id }), snapshot.candidates.count < 32 else { return }
            snapshot.candidates.append(candidate)
        case .packet(let envelope):
            guard [.subscribing, .listening].contains(snapshot.phase),
                  envelope.attempt == context.id, envelope.source == intent.source,
                  envelope.generation == intent.generation else { return }
            let observation = envelope.observation
            snapshot.latest = observation
            snapshot.packetCount += 1
            if observation.bpm != nil { snapshot.usableReadingCount += 1 }
            if case .record = intent { onPacket?(envelope) }
        case .unavailable(let problem):
            snapshot.phase = .unavailable; snapshot.problem = problem; snapshot.latest = nil
            onProblem?(problem, intent.generation)
            if problem.reconnects { scheduleReconnect() }
        case .restart:
            closeAttempt()
            beginAttempt()
        }
    }

    private func beginAttempt() {
        guard intent != .off else { return }
        let context = HeartRateAttemptContext(id: UUID(), intent: intent)
        currentContext = context
        snapshot.phase = .waiting; snapshot.latest = nil
        if intent == .browse { snapshot.candidates = [] }
        if nativeEnabled {
            let attempt = HeartRateNativeAttempt(context: context, clock: clock) { [weak self] event, context in
                self?.receive(event, context: context)
            }
            native = attempt
            attempt.start()
        }
    }

    private func closeAttempt() {
        currentContext = nil
        retryID = nil; retry?.cancel(); retry = nil
        native?.close(); native = nil
    }

    private func scheduleReconnect() {
        closeAttempt()
        let id = UUID(); retryID = id
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.retryID == id, self.intent.source != nil else { return }
            self.retry = nil; self.retryID = nil
            self.beginAttempt()
        }
    }
}

@MainActor
private final class HeartRateNativeAttempt: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private let context: HeartRateAttemptContext
    private let clock: any RecordingClock
    private let emit: (HeartRateLinkEvent, HeartRateAttemptContext) -> Void
    private let serviceID = CBUUID(string: "180D")
    private let measurementID = CBUUID(string: "2A37")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var service: CBService?
    private var measurement: CBCharacteristic?
    private var phase = HeartRateLinkSnapshot.Phase.waiting
    private var active = true
    private var operated = false

    init(context: HeartRateAttemptContext, clock: any RecordingClock,
         emit: @escaping (HeartRateLinkEvent, HeartRateAttemptContext) -> Void) {
        self.context = context; self.clock = clock; self.emit = emit
    }

    func start() { central = CBCentralManager(delegate: self, queue: .main) }

    func close() {
        active = false
        if central?.state == .poweredOn { central?.stopScan() }
        peripheral?.delegate = nil
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.delegate = nil
        peripheral = nil; service = nil; measurement = nil; central = nil
    }

    private func setPhase(_ phase: HeartRateLinkSnapshot.Phase) {
        self.phase = phase
        emit(.phase(phase), context)
    }

    private func unavailable(_ problem: HeartRateProblem) {
        phase = .unavailable
        emit(.unavailable(problem), context)
    }

    private func notConnected(_ step: String, _ error: (any Error)?) {
        unavailable(.notConnected(cause: step + (error.map { ": \($0)" } ?? "")))
    }

    private func connect(_ peripheral: CBPeripheral, central: CBCentralManager) {
        guard peripheral.identifier == context.intent.source?.bluetoothPeripheralID else { return }
        central.stopScan()
        self.peripheral = peripheral; peripheral.delegate = self
        setPhase(.connecting)
        central.connect(peripheral)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard active, central === self.central else { return }
        guard central.state == .poweredOn else {
            peripheral?.delegate = nil
            peripheral = nil; service = nil; measurement = nil
            switch central.state {
            case .unauthorized: unavailable(.noPermission)
            case .poweredOff: unavailable(.bluetoothOff)
            case .unsupported: unavailable(.unsupported)
            case .resetting, .unknown: unavailable(.notReady)
            case .poweredOn: break
            @unknown default: unavailable(.notReady)
            }
            return
        }
        if operated { emit(.restart, context); return }
        operated = true
        if context.intent == .browse {
            setPhase(.browsing)
            for peripheral in central.retrieveConnectedPeripherals(withServices: [serviceID]) {
                emit(.candidate(.init(source: .bluetooth(peripheral: peripheral.identifier, name: peripheral.name ?? "Unnamed heart-rate belt"), discovery: "Already connected to iPhone")), context)
            }
            central.scanForPeripherals(withServices: [serviceID])
        } else if let peer = context.intent.source?.bluetoothPeripheralID {
            let known = central.retrievePeripherals(withIdentifiers: [peer])
                + central.retrieveConnectedPeripherals(withServices: [serviceID])
            if let peripheral = known.first(where: { $0.identifier == peer }) { connect(peripheral, central: central) }
            else {
                setPhase(.connecting)
                central.scanForPeripherals(withServices: [serviceID])
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard active, central === self.central else { return }
        if context.intent == .browse, phase == .browsing {
            let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Unnamed heart-rate belt"
            emit(.candidate(.init(source: .bluetooth(peripheral: peripheral.identifier, name: name), discovery: "Advertised heart-rate service")), context)
        } else if phase == .connecting, self.peripheral == nil {
            connect(peripheral, central: central)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard active, central === self.central, peripheral === self.peripheral, phase == .connecting else { return }
        setPhase(.discovering)
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard active, central === self.central, peripheral === self.peripheral else { return }
        notConnected("connecting", error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard active, central === self.central, peripheral === self.peripheral else { return }
        notConnected("disconnected", error)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard active, peripheral === self.peripheral, phase == .discovering else { return }
        if let error { notConnected("finding the heart-rate service", error); return }
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            unavailable(.noHeartRate); return
        }
        self.service = service
        peripheral.discoverCharacteristics([measurementID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        guard active, peripheral === self.peripheral, service === self.service, phase == .discovering else { return }
        if let error { notConnected("finding the measurement", error); return }
        guard let measurement = service.characteristics?.first(where: { $0.uuid == measurementID }), measurement.properties.contains(.notify) else {
            unavailable(.noHeartRate); return
        }
        self.measurement = measurement
        setPhase(.subscribing)
        peripheral.setNotifyValue(true, for: measurement)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard active, peripheral === self.peripheral, characteristic === measurement,
              [.subscribing, .listening].contains(phase) else { return }
        if let error { notConnected("subscribing", error); return }
        guard characteristic.isNotifying else { notConnected("notifications stopped", nil); return }
        setPhase(.listening)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let received = clock.now()
        let observationID = UUID().uuidString
        let callbackContext = context
        guard active, central?.state == .poweredOn, peripheral === self.peripheral,
              peripheral.identifier == callbackContext.intent.source?.bluetoothPeripheralID,
              characteristic === measurement, characteristic.service === service,
              service?.uuid == serviceID, characteristic.uuid == measurementID,
              [.subscribing, .listening].contains(phase) else { return }
        if let error { notConnected("receiving", error); return }
        guard let source = callbackContext.intent.source else { return }
        let envelope = HeartRateEnvelope(id: observationID, packet: characteristic.value ?? Data(), source: source,
                                         received: received, generation: callbackContext.intent.generation, attempt: callbackContext.id)
        emit(.packet(envelope), callbackContext)
    }
}
