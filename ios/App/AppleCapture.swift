import Foundation
import Observation
import CoreLocation
import HealthKit
import RecorderCore

@MainActor @Observable
final class AppleCapture: NSObject, CaptureDriver, @preconcurrency CLLocationManagerDelegate, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    private let health = HKHealthStore()
    private var location = CLLocationManager()
    private let heartRate: HeartRateLink
    let clock: any RecordingClock
    var recorder: Recorder?
    private(set) var latestFix: CLLocation?
    private(set) var locationStatus = "Location permission has not been requested."
    private(set) var needsLocationSettings = false
    private(set) var workoutStatus = "An optional HealthKit workout starts with recording."
    private(set) var workoutIssue: String?
    private var captureError: String?
    private var locationError: String?
    var platformError: String? { locationError ?? captureError }
    var heartRateSnapshot: HeartRateLinkSnapshot { heartRate.snapshot }
    private var captureRun: RunRecord?
    private var reservedSource: CaptureSource?
    private let deliveries = CaptureDeliveryQueue()
    private var workoutTask: Task<Void, Never>?
    private var workoutRecoveryTask: Task<Void, Never>?
    private var workouts: [ObjectIdentifier: WorkoutContext] = [:]

    private final class WorkoutContext {
        let session: HKWorkoutSession
        let builder: HKLiveWorkoutBuilder
        let generation: UUID
        var collection: Task<Void, Error>?
        var boundary: Date?
        var finalizing = false
        init(session: HKWorkoutSession, generation: UUID) {
            self.session = session; self.builder = session.associatedWorkoutBuilder(); self.generation = generation
        }
    }

    init(clock: any RecordingClock, preferences: UserDefaults) {
        self.clock = clock; self.heartRate = HeartRateLink(clock: clock, preferences: preferences)
        super.init()
        configureLocation()
        heartRate.onPacket = { [weak self] envelope in self?.receive(envelope) }
        heartRate.onAvailability = { [weak self] detail, generation in
            guard let self, let generation else { return }
            Task { await self.recorder?.recordEvent(kind: "bluetoothUnavailable", detail: detail, generation: generation) }
        }
    }

    var usableFix: Bool {
        guard let fix = latestFix else { return false }
        return [.authorizedAlways, .authorizedWhenInUse].contains(location.authorizationStatus)
            && location.accuracyAuthorization == .fullAccuracy
            && fix.horizontalAccuracy >= 0 && fix.horizontalAccuracy <= 50
            && abs(fix.timestamp.timeIntervalSinceNow) <= 10
    }

    var selectedSourceIsFresh: Bool {
        guard let source = heartRate.snapshot.source else { return false }
        return heartRate.previewIsFresh(source: source)
    }

    func prepareLocation() {
        guard captureRun == nil else { return }
        location.delegate = self
        location.requestWhenInUseAuthorization()
        location.startUpdatingLocation()
    }

    func browseHeartRate() throws {
        guard captureRun == nil, reservedSource == nil else { throw RecorderError.invalidState }
        heartRate.setIntent(.browse)
    }

    func restoreHeartRatePreview() {
        guard captureRun == nil, reservedSource == nil else { return }
        heartRate.restorePreview()
    }

    func previewHeartRate(_ source: CaptureSource) throws {
        guard captureRun == nil, reservedSource == nil,
              heartRate.snapshot.candidates.contains(where: { $0.source == source }) else { throw RecorderError.invalidState }
        try heartRate.selectForPreview(source)
    }

    func forgetHeartRateBelt() throws {
        guard captureRun == nil, reservedSource == nil else { throw RecorderError.invalidState }
        heartRate.forgetBelt()
    }

    func reserveSelectedSource() throws -> CaptureSource {
        guard captureRun == nil, let source = heartRate.snapshot.source, heartRate.previewIsFresh(source: source) else {
            throw CaptureError.message("Select your belt and wait for a fresh, valid heart-rate preview.")
        }
        reservedSource = source
        return source
    }

    func releaseSelectedSource() { reservedSource = nil }

    func stopPreviews() {
        guard captureRun == nil else { return }
        heartRate.setIntent(.off)
        location.stopUpdatingLocation()
    }

    func start(run: RunRecord, cursor: Data?) async throws {
        guard captureRun == nil, recorder != nil else { throw RecorderError.invalidState }
        if let source = run.heartRate.source {
            guard source.bluetoothPeripheralID != nil, run.formatVersion >= 2 else {
                throw CaptureError.message("This recording used legacy HealthKit heart rate. Save its recorded portion, then start a new Bluetooth recording.")
            }
            if run.state == .starting, reservedSource != source {
                throw CaptureError.message("Select the belt again before starting a new recording.")
            }
        }
        guard usableFix else { throw CaptureError.message("Enable precise location and wait for a fix within 50 metres and 10 seconds.") }
        captureError = nil
        captureRun = run; reservedSource = nil
        location.stopUpdatingLocation(); location.delegate = nil
        location = CLLocationManager(); configureLocation()
        location.allowsBackgroundLocationUpdates = true
        location.startUpdatingLocation()
        if let source = run.heartRate.source { heartRate.setIntent(.record(source, generation: run.generation)) }
        else { heartRate.setIntent(.off) }
        workoutTask?.cancel()
        workoutTask = Task { [weak self] in await self?.startWorkout(generation: run.generation) }
    }

    func stop(at boundary: Date, generation: UUID) async {
        fenceCapture(at: boundary, generation: generation)
    }

    private func fenceCapture(at boundary: Date, generation: UUID) {
        guard captureRun?.generation == generation else { return }
        captureRun = nil
        heartRate.setIntent(.off)
        location.stopUpdatingLocation(); location.delegate = nil
        location.allowsBackgroundLocationUpdates = false
        workoutTask?.cancel(); workoutTask = nil
        for context in workouts.values where context.generation == generation {
            context.boundary = boundary
            if context.session.state != .ended && context.session.state != .stopped { context.session.stopActivity(with: boundary) }
        }
    }

    func drain(generation: UUID) async throws {
        guard let recorder else { throw CaptureError.message("Recorder is not connected.") }
        try await deliveries.drain(to: recorder, generation: generation, durably: true)
    }

    func retryDelivery() async throws {
        guard let recorder, let generation = await recorder.snapshot().run?.generation else { return }
        try await drain(generation: generation)
        captureError = nil
    }

    private func receive(_ envelope: HeartRateEnvelope) {
        guard let run = captureRun, envelope.generation == run.generation, envelope.source == run.heartRate.source else { return }
        enqueue(heartRates: [envelope.observation], generation: run.generation)
    }

    private func enqueue(locations: [GPSObservation] = [], heartRates: [HRObservation] = [], generation: UUID) {
        guard !locations.isEmpty || !heartRates.isEmpty else { return }
        let crossed = deliveries.enqueue(locations: locations, heartRates: heartRates, generation: generation)
        if crossed {
            fenceCapture(at: clock.now().utc, generation: generation)
            let detail = "Capture stopped at the shared native queue limit of 1,000 observations or 1 MiB of packets. The complete callback is retained. Pause, retry storage, then resume."
            captureError = detail
            Task { await recorder?.captureStopped(detail: detail, generation: generation) }
        }
        Task {
            guard let recorder else { return }
            do { try await deliveries.drain(to: recorder, generation: generation) }
            catch {
                guard captureRun?.generation == generation else { return }
                fenceCapture(at: clock.now().utc, generation: generation)
                let detail = "Capture delivery is retained for retry. \(error.localizedDescription)"
                captureError = detail
                await recorder.captureStopped(detail: detail, generation: generation)
            }
        }
    }

    private func configureLocation() {
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = kCLDistanceFilterNone
        location.pausesLocationUpdatesAutomatically = false
        location.showsBackgroundLocationIndicator = true
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === location else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            needsLocationSettings = manager.accuracyAuthorization != .fullAccuracy
            locationStatus = needsLocationSettings ? "Enable Precise Location in Settings." : "Precise location authorized."
        case .denied, .restricted:
            needsLocationSettings = true
            locationStatus = "Location access is unavailable. Enable it in Settings to start."
        case .notDetermined:
            needsLocationSettings = false
            locationStatus = "Allow location access while using the app."
        @unknown default:
            needsLocationSettings = false
            locationStatus = "Unknown location authorization."
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let received = clock.now()
        guard manager === location else { return }
        latestFix = locations.last
        if usableFix { locationError = nil }
        guard let run = captureRun else { return }
        let values = locations.filter { CLLocationCoordinate2DIsValid($0.coordinate) }.map { value in
            let provenance = value.sourceInformation.map { "simulated=\($0.isSimulatedBySoftware), accessory=\($0.isProducedByAccessory)" }
            let identity = [String(value.timestamp.timeIntervalSince1970.bitPattern), String(value.coordinate.latitude.bitPattern), String(value.coordinate.longitude.bitPattern), String(value.horizontalAccuracy.bitPattern), String(value.verticalAccuracy.bitPattern), String(value.altitude.bitPattern), String(value.speed.bitPattern), String(value.course.bitPattern), provenance ?? "unknown"].joined(separator: "/")
            return GPSObservation(id: "\(run.generation.uuidString)/\(identity)", observedAt: value.timestamp, delivered: received,
                                  latitude: value.coordinate.latitude, longitude: value.coordinate.longitude,
                                  horizontalAccuracy: value.horizontalAccuracy,
                                  verticalAccuracy: value.verticalAccuracy >= 0 ? value.verticalAccuracy : nil,
                                  altitude: value.altitude, speed: value.speed >= 0 ? value.speed : nil,
                                  course: value.course >= 0 ? value.course : nil, source: provenance)
        }
        enqueue(locations: values, generation: run.generation)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        guard manager === location else { return }
        locationError = "GPS: \(error.localizedDescription)"
        guard let generation = captureRun?.generation else { return }
        Task { await recorder?.recordEvent(kind: "gpsError", detail: error.localizedDescription, generation: generation) }
    }

    private func attachWorkout(_ session: HKWorkoutSession, generation: UUID) -> WorkoutContext {
        let context = WorkoutContext(session: session, generation: generation)
        workouts[ObjectIdentifier(session)] = context
        session.delegate = self; context.builder.delegate = self
        let dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: session.workoutConfiguration)
        for type in dataSource.typesToCollect { dataSource.disableCollection(for: type) }
        context.builder.dataSource = dataSource
        return context
    }

    private func startWorkout(generation: UUID) async {
        await workoutRecoveryTask?.value
        guard captureRun?.generation == generation, !Task.isCancelled else { return }
        guard HKHealthStore.isHealthDataAvailable() else { workoutStatus = "HealthKit is unavailable. Local recording continues."; return }
        var context: WorkoutContext?
        do {
            try await health.requestAuthorization(toShare: [.workoutType()], read: [])
            guard captureRun?.generation == generation, !Task.isCancelled else { return }
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .running; configuration.locationType = .outdoor
            let session = try HKWorkoutSession(healthStore: health, configuration: configuration)
            let attached = attachWorkout(session, generation: generation); context = attached
            session.prepare()
            let start = clock.now().utc
            session.startActivity(with: start)
            let collection = Task { try await attached.builder.beginCollection(at: start) }
            attached.collection = collection
            try await collection.value
            guard captureRun?.generation == generation, !Task.isCancelled else { return }
            workoutIssue = nil
            workoutStatus = "HealthKit workout started. Local GPS and Bluetooth capture are independent."
        } catch {
            context?.session.end()
            if let context { workouts.removeValue(forKey: ObjectIdentifier(context.session)) }
            workoutIssue = "HealthKit workout could not start. Local recording continues. \(error.localizedDescription)"
            await recorder?.recordEvent(kind: "workoutStartError", detail: error.localizedDescription, generation: generation)
        }
    }

    func beginWorkoutRecovery(for run: RunRecord?) {
        workoutRecoveryTask = Task { [weak self] in await self?.recoverWorkout(for: run) }
    }

    private func recoverWorkout(for run: RunRecord?) async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let boundary = run.map { $0.endedAt ?? $0.checkpoint.utc }
        do {
            guard let recovered = try await health.recoverActiveWorkoutSession() else { return }
            guard let run, let boundary else { recovered.end(); return }
            let context = attachWorkout(recovered, generation: run.generation)
            context.boundary = boundary
            workoutStatus = "Recovered an earlier HealthKit workout at the local checkpoint."
            await recorder?.recordEvent(kind: "platformRecovery", detail: "Session state=\(recovered.state.rawValue), start=\(String(describing: recovered.startDate)), end=\(String(describing: recovered.endDate)). Local checkpoint is unchanged.", generation: run.generation)
            if recovered.state == .stopped { await finalizeWorkout(context, at: boundary) }
            else if recovered.state == .ended { workouts.removeValue(forKey: ObjectIdentifier(recovered)) }
            else { recovered.stopActivity(with: boundary) }
        } catch { workoutIssue = "Workout recovery failed. Local data remains available. \(error.localizedDescription)" }
    }

    private func finalizeWorkout(_ context: WorkoutContext, at date: Date) async {
        guard !context.finalizing else { return }
        context.finalizing = true
        do {
            try await context.collection?.value
            try await context.builder.endCollection(at: context.boundary ?? date)
            let workout = try await context.builder.finishWorkout()
            await recorder?.recordEvent(kind: "healthKitFinalized", detail: workout?.uuid.uuidString ?? "No workout returned", generation: context.generation)
        } catch {
            workoutIssue = "HealthKit finalization failed. Local saving is independent. \(error.localizedDescription)"
            await recorder?.recordEvent(kind: "healthKitFinalizeError", detail: error.localizedDescription, generation: context.generation)
        }
        context.session.end()
        workouts.removeValue(forKey: ObjectIdentifier(context.session))
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard let context = self.workouts[ObjectIdentifier(workoutSession)] else { return }
            self.workoutStatus = "HealthKit state \(toState.rawValue) at \(date.ISO8601Format())."
            await self.recorder?.recordEvent(kind: "workoutState", detail: "\(fromState.rawValue) to \(toState.rawValue) at \(date.ISO8601Format())", generation: context.generation)
            if toState == .stopped { await self.finalizeWorkout(context, at: date) }
            if toState == .ended { self.workouts.removeValue(forKey: ObjectIdentifier(workoutSession)) }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in
            guard let context = self.workouts[ObjectIdentifier(workoutSession)] else { return }
            self.workoutIssue = "HealthKit workout failed. Local recording continues. \(error.localizedDescription)"
            await self.recorder?.recordEvent(kind: "workoutError", detail: error.localizedDescription, generation: context.generation)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {}
}

enum CaptureError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): text } }
}
