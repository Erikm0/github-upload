import CoreLocation
import Foundation

/// What the Connect screen last connected to, used for display and Quick Connect.
struct ConnectTarget: Codable, Equatable {
    enum Kind: String, Codable {
        case country
        /// A named saved place, or a point picked on the map.
        case place
        /// Written by 1.1.x for its single saved spot; still decoded so Quick Connect keeps working.
        case savedSpot
    }

    var kind: Kind
    var countryCode: String?
    var title: String
    var subtitle: String
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// True when `coordinate` is (within a few metres of) the given point.
    func isAt(_ other: CLLocationCoordinate2D?) -> Bool {
        guard let other else { return false }
        return abs(other.latitude - latitude) < 0.00005 && abs(other.longitude - longitude) < 0.00005
    }
}

/// State behind the VPN-style Connect screen: country connects, map-picked points, named saved
/// places and Quick Connect. The actual location override is done by `SpoofSession`, and saved
/// places are `SpoofSession.favorites` (shared with the Map tab).
@MainActor
final class ConnectStore: ObservableObject {
    @Published private(set) var lastTarget: ConnectTarget?
    @Published private(set) var recentCountryCodes: [String] = []
    @Published private(set) var isReadingLocation = false
    @Published private(set) var isConnecting = false
    /// Short message shown as a banner on the Connect screen.
    @Published var notice: String?
    /// Land somewhere random within ~200 m of the city centre instead of exactly on it.
    @Published var varyPosition: Bool {
        didSet { UserDefaults.standard.set(varyPosition, forKey: Keys.varyPosition) }
    }

    private enum Keys {
        static let lastTarget = "locsim.lastTarget"
        static let recents = "locsim.recentCountries"
        static let varyPosition = "locsim.varyPosition"
    }

    private let realLocation = RealLocationReader()

    init() {
        let defaults = UserDefaults.standard
        // The only stored property without a default goes first, so `self` is fully
        // initialised before the other @Published setters run.
        varyPosition = defaults.object(forKey: Keys.varyPosition) as? Bool ?? true
        lastTarget = Self.decode(ConnectTarget.self, key: Keys.lastTarget)
        recentCountryCodes = defaults.stringArray(forKey: Keys.recents) ?? []
    }

    // MARK: - Connecting

    func connect(to country: CatalogCountry, city: CatalogCity? = nil, session: SpoofSession, pairing: PairingStore) {
        let chosen = city ?? country.defaultCity
        let point = varyPosition ? Self.nearby(chosen.coordinate, maxMeters: 200) : chosen.coordinate
        let target = ConnectTarget(
            kind: .country,
            countryCode: country.code,
            title: country.name,
            subtitle: chosen.name,
            latitude: point.latitude,
            longitude: point.longitude
        )
        go(to: target, session: session, pairing: pairing) { [weak self] in
            self?.pushRecent(country.code)
        }
    }

    /// Go exactly to a saved place (no random offset).
    func connect(toSaved place: SavedPlace, session: SpoofSession, pairing: PairingStore) {
        connect(toCoordinate: place.coordinate, title: place.name, session: session, pairing: pairing)
    }

    /// Go exactly to a point (picked on the map, searched, or typed as coordinates).
    func connect(toCoordinate coordinate: CLLocationCoordinate2D, title: String, session: SpoofSession, pairing: PairingStore) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = ConnectTarget(
            kind: .place,
            countryCode: nil,
            title: name.isEmpty ? "Custom location" : name,
            subtitle: CoordinateParser.decimalText(coordinate),
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        go(to: target, session: session, pairing: pairing, then: nil)
    }

    /// Like a VPN's Quick Connect: the last place used here, else the newest saved place,
    /// else a recent country.
    func quickConnect(session: SpoofSession, pairing: PairingStore) {
        if let last = lastTarget {
            if last.kind == .country, let country = CountryCatalog.country(code: last.countryCode),
               let city = country.cities.first(where: { $0.name == last.subtitle }) {
                connect(to: country, city: city, session: session, pairing: pairing)
            } else {
                go(to: last, session: session, pairing: pairing, then: nil)
            }
        } else if let place = session.favorites.first {
            connect(toSaved: place, session: session, pairing: pairing)
        } else if let country = CountryCatalog.country(code: recentCountryCodes.first)
                    ?? CountryCatalog.country(code: "US") ?? CountryCatalog.all.first {
            connect(to: country, session: session, pairing: pairing)
        }
    }

    func disconnect(session: SpoofSession, pairing: PairingStore) {
        session.stop(pairing: pairing)
        if !session.isSpoofing {
            notice = "Virtual location off. Your iPhone is using its real location again."
        }
    }

    /// The target that matches what the phone is simulating right now, if it came from this screen.
    func currentTarget(simulated: CLLocationCoordinate2D?) -> ConnectTarget? {
        guard let lastTarget, lastTarget.isAt(simulated) else { return nil }
        return lastTarget
    }

    private func go(
        to target: ConnectTarget,
        session: SpoofSession,
        pairing: PairingStore,
        then onSuccess: (@MainActor () -> Void)?
    ) {
        guard !isConnecting else { return }
        guard pairing.hasPairingFile else {
            notice = "Finish setup first: add a pairing file (gear icon → Pairing)."
            return
        }
        isConnecting = true
        // SpoofSession.teleport blocks while the tunnel opens; yield one frame so the
        // "Connecting…" state is drawn first.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            session.teleport(to: target.coordinate, pairing: pairing)
            isConnecting = false
            guard session.isSpoofing, target.isAt(session.simulated) else { return }
            lastTarget = target
            Self.encode(target, key: Keys.lastTarget)
            // Give the Map tab's recents a readable name instead of bare coordinates.
            session.pushNamedRecent(name: target.kind == .country ? "\(target.title) · \(target.subtitle)" : target.title,
                                    coordinate: target.coordinate)
            onSuccess?()
        }
    }

    private func pushRecent(_ code: String) {
        recentCountryCodes.removeAll { $0 == code }
        recentCountryCodes.insert(code, at: 0)
        if recentCountryCodes.count > 8 {
            recentCountryCodes = Array(recentCountryCodes.prefix(8))
        }
        UserDefaults.standard.set(recentCountryCodes, forKey: Keys.recents)
    }

    // MARK: - Real location

    /// Reads the real GPS position (for "Save my location").
    ///
    /// While a virtual location is on, iOS hands every app the simulated position, so the
    /// simulation is paused, a real fix is taken (fixes flagged `isSimulatedBySoftware` are
    /// rejected), and the previous virtual location is restored afterwards.
    func readRealLocation(session: SpoofSession, pairing: PairingStore) async -> CLLocation? {
        guard !isReadingLocation, !isConnecting else { return nil }
        isReadingLocation = true
        defer { isReadingLocation = false }

        let resumeTarget = session.isSpoofing ? currentTarget(simulated: session.simulated) : nil
        let resumeCoordinate = session.isSpoofing ? session.simulated : nil
        if session.isSpoofing {
            session.stop(pairing: pairing)
            if session.isSpoofing {
                notice = "Couldn't pause the virtual location to read your real position. Try again."
                return nil
            }
            // Give locationd a moment to fall back to the real GPS.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }

        var fix: CLLocation?
        do {
            fix = try await realLocation.currentRealLocation(timeout: 25)
        } catch {
            notice = error.localizedDescription
        }

        // Put the virtual location back where it was before reading.
        if let resumeTarget {
            go(to: resumeTarget, session: session, pairing: pairing, then: nil)
        } else if let resumeCoordinate {
            session.teleport(to: resumeCoordinate, pairing: pairing)
        }
        return fix
    }

    /// A short, human name for a coordinate ("Kossuth Lajos tér 1, Budapest"), or nil offline.
    static func suggestedName(for coordinate: CLLocationCoordinate2D) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
        var parts: [String] = []
        for part in [placemark.name, placemark.locality, placemark.country] {
            if let part, !part.isEmpty, !parts.contains(part) { parts.append(part) }
        }
        return parts.isEmpty ? nil : parts.prefix(2).joined(separator: ", ")
    }

    // MARK: - Helpers

    /// A random point between 30 m and `maxMeters` from `center`.
    static func nearby(_ center: CLLocationCoordinate2D, maxMeters: Double) -> CLLocationCoordinate2D {
        let distance = Double.random(in: 30...max(30, maxMeters))
        let bearing = Double.random(in: 0..<(2 * Double.pi))
        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLon = max(1_000.0, metersPerDegreeLat * cos(center.latitude * Double.pi / 180))
        return CLLocationCoordinate2D(
            latitude: center.latitude + distance * cos(bearing) / metersPerDegreeLat,
            longitude: center.longitude + distance * sin(bearing) / metersPerDegreeLon
        )
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
