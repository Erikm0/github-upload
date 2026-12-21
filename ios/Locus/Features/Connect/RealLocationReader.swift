import CoreLocation
import Foundation

enum RealLocationError: LocalizedError {
    case denied
    case busy
    case timedOut
    case onlySimulated

    var errorDescription: String? {
        switch self {
        case .denied:
            return "LocSim needs Location access to save your spot. Allow it in Settings › LocSim › Location."
        case .busy:
            return "Already reading your location."
        case .timedOut:
            return "Couldn't get a GPS fix. Go near a window or outside and try again."
        case .onlySimulated:
            return "The iPhone is still reporting a virtual location. Wait a few seconds and try again."
        }
    }
}

/// One-shot reader for the device's *real* position.
///
/// Fixes that iOS marks as produced by location simulation
/// (`CLLocationSourceInformation.isSimulatedBySoftware`) are ignored, so a saved spot can
/// never accidentally be a spoofed place.
@MainActor
final class RealLocationReader: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?
    private var best: CLLocation?
    private var sawSimulated = false
    private var startedAt = Date()
    private var timeoutTask: Task<Void, Never>?

    /// A fix at least this accurate (metres) ends the search immediately.
    private let goodEnough: CLLocationAccuracy = 35

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func currentRealLocation(timeout: TimeInterval) async throws -> CLLocation {
        guard continuation == nil else { throw RealLocationError.busy }
        switch manager.authorizationStatus {
        case .denied, .restricted:
            throw RealLocationError.denied
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        default:
            break
        }
        best = nil
        sawSimulated = false
        startedAt = Date()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CLLocation, Error>) in
            self.continuation = continuation
            manager.startUpdatingLocation()
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finishOnTimeout()
            }
        }
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.consider(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in
            if denied { self.finish(.failure(RealLocationError.denied)) }
            // Other errors (e.g. locationUnknown) are transient: keep waiting until the timeout.
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if status == .denied || status == .restricted {
                self.finish(.failure(RealLocationError.denied))
            }
        }
    }

    // MARK: Private

    private func consider(_ locations: [CLLocation]) {
        guard continuation != nil else { return }
        for location in locations {
            // Only fresh fixes: cached positions may predate a simulation change.
            guard location.timestamp >= startedAt.addingTimeInterval(-2), location.horizontalAccuracy >= 0 else {
                continue
            }
            if location.sourceInformation?.isSimulatedBySoftware == true {
                sawSimulated = true
                continue
            }
            if best == nil || location.horizontalAccuracy < (best?.horizontalAccuracy ?? .greatestFiniteMagnitude) {
                best = location
            }
            if location.horizontalAccuracy <= goodEnough {
                finish(.success(location))
                return
            }
        }
    }

    private func finishOnTimeout() {
        if let best {
            finish(.success(best))
        } else {
            finish(.failure(sawSimulated ? RealLocationError.onlySimulated : RealLocationError.timedOut))
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        manager.stopUpdatingLocation()
        continuation.resume(with: result)
    }
}
