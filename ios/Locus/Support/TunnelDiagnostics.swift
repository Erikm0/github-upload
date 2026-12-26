import Darwin
import Foundation
import Network

/// One line of the "Check connection" report.
struct TunnelCheck: Identifiable {
    let id: Int
    let title: String
    let ok: Bool
    let detail: String
}

/// Step-by-step check of everything the virtual location needs, so a failure can be pinned
/// to one cause (no pairing file, tunnel app off, mobile data, profile not looping back…).
enum TunnelDiagnostics {
    /// RemotePairing / RSD tunnel port the location engine connects to (see LocationEngine).
    static let developerPort: UInt16 = 49152

    @MainActor
    static func run(hasPairingFile: Bool) async -> [TunnelCheck] {
        let host = TunnelConfig.targetIP
        let onWiFi = await isOnWiFi()
        let tunnelRouted = LoopbackTunnel.isConnected
        let reachable = await canReach(host: host, port: developerPort, timeout: 3)
        let ownIP = wifiIPv4Address()
        let ownReachable: Bool
        if let ownIP {
            ownReachable = await canReach(host: ownIP, port: developerPort, timeout: 3)
        } else {
            ownReachable = false
        }
        let app = LoopbackTunnel.provider.name

        var checks = [
            TunnelCheck(
                id: 1,
                title: "Pairing file",
                ok: hasPairingFile,
                detail: hasPairingFile ? "Present." : "Missing. Gear icon → Pairing (iOS 27: Pair on this iPhone)."
            ),
            TunnelCheck(
                id: 2,
                title: "\(app) installed",
                ok: LoopbackTunnel.isInstalled,
                detail: LoopbackTunnel.isInstalled ? "Yes." : "Install Clash Mi from the App Store (Local tunnel setup, step 1)."
            ),
            TunnelCheck(
                id: 3,
                title: "Tunnel switched on",
                ok: tunnelRouted,
                detail: tunnelRouted
                    ? "Traffic to \(host) goes through a VPN tunnel."
                    : "No VPN tunnel is routing \(host). Turn \(app) on (Start tunnel)."
            ),
            TunnelCheck(
                id: 4,
                title: "Wi‑Fi",
                ok: onWiFi,
                detail: onWiFi
                    ? "Connected."
                    : "You're on mobile data. The iPhone's developer service needs Wi‑Fi for the first connection; after that mobile data is fine."
            ),
            TunnelCheck(
                id: 5,
                title: "Developer service through the tunnel (\(host):\(developerPort))",
                ok: reachable,
                detail: reachable
                    ? "Answers."
                    : unreachableHint(tunnelRouted: tunnelRouted, onWiFi: onWiFi, ownReachable: ownReachable, app: app)
            ),
            TunnelCheck(
                id: 6,
                title: "Developer service on this iPhone's Wi‑Fi address (\(ownIP ?? "no Wi‑Fi address"):\(developerPort))",
                ok: ownReachable,
                detail: ownReachable
                    ? "iOS is offering the developer pairing service."
                    : "Not answering. iOS isn't offering the developer pairing service on this port right now: check Developer Mode is on, then restart the iPhone."
            ),
        ]

        if reachable && ownReachable, let last = LocationEngine.lastFailureDetail {
            checks.append(TunnelCheck(
                id: 7,
                title: "Pairing / handshake",
                ok: false,
                detail: "The connection works, but the last attempt failed later: \(last). Re-pair: Settings → Remove pairing file → Pair on this iPhone, then try again."
            ))
        } else if let last = LocationEngine.lastFailureDetail {
            checks.append(TunnelCheck(id: 7, title: "Last error", ok: false, detail: last))
        }
        return checks
    }

    private static func unreachableHint(tunnelRouted: Bool, onWiFi: Bool, ownReachable: Bool, app: String) -> String {
        if !tunnelRouted { return "Not reachable because the tunnel is off." }
        if !onWiFi { return "Not reachable on mobile data. Connect to Wi‑Fi and run the check again." }
        if ownReachable {
            return "iOS offers the service, but the tunnel doesn't loop \(TunnelConfig.targetIP) back to this iPhone. In \(app), check the loopback profile is selected, switch \(app) off and on, and check again."
        }
        return "Not reachable, and iOS isn't offering the service on its own address either (see next line)."
    }

    /// Plain-text version of a report, for pasting into a chat or e-mail.
    static func reportText(_ checks: [TunnelCheck]) -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let system = "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        let lines = checks.map { "\($0.ok ? "OK  " : "FAIL") \($0.title): \($0.detail)" }
        return (["LocSim \(version) connection check · \(system) · tunnel app: \(LoopbackTunnel.provider.name)"] + lines)
            .joined(separator: "\n")
    }

    /// The iPhone's own IPv4 address on Wi‑Fi (interface en0), if connected.
    static func wifiIPv4Address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let interface = current.pointee
            if let address = interface.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET),
               String(cString: interface.ifa_name) == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: host)
                }
            }
            pointer = interface.ifa_next
        }
        return nil
    }

    /// True when a Wi‑Fi network is currently usable.
    static func isOnWiFi() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce()
            let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied)
            }
            let queue = DispatchQueue(label: "locsim.wifi-check")
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: false)
            }
        }
    }

    /// Opens (and immediately closes) a TCP connection to `host:port`. Sends no data.
    static func canReach(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = ResumeOnce()
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let queue = DispatchQueue(label: "locsim.reach-check")
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    connection.cancel()
                    continuation.resume(returning: true)
                case .failed, .waiting:
                    guard once.claim() else { return }
                    connection.cancel()
                    continuation.resume(returning: false)
                case .cancelled:
                    guard once.claim() else { return }
                    continuation.resume(returning: false)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(returning: false)
            }
        }
    }
}

/// Lets exactly one of several racing callbacks resume a continuation.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Keeps `onWiFi` up to date for the Connect screen.
@MainActor
final class WiFiStatus: ObservableObject {
    @Published private(set) var onWiFi = true

    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in
                self?.onWiFi = available
            }
        }
        monitor.start(queue: DispatchQueue(label: "locsim.wifi-status"))
    }

    deinit {
        monitor.cancel()
    }
}
