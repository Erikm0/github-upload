import Darwin
import Foundation
import UIKit

/// Upstream code still refers to `LocalDevVPN`; it now means "whichever loopback tunnel app is used".
typealias LocalDevVPN = LoopbackTunnel

/// The local "loopback" tunnel that lets this app reach iOS's own developer services at 10.7.0.1.
///
/// LocalDevVPN was removed from the App Store in December 2026. The replacement used by the
/// iOS sideloading community (StikDebug 3.4) is **Clash Mi** (free, App Store) with a tiny
/// profile whose `tun.loopback-address` routes 10.7.0.1 back into the iPhone. Nothing is proxied
/// to the internet by that profile (single DIRECT rule). If LocalDevVPN is still installed on a
/// phone, it is preferred because it needs no profile.
enum LoopbackTunnel {
    enum Provider {
        case localDevVPN
        case clashMi

        var name: String {
            switch self {
            case .localDevVPN: return "LocalDevVPN"
            case .clashMi: return "Clash Mi"
            }
        }
    }

    // LocalDevVPN (legacy, no longer on the App Store)
    private static let localDevVPNDetectURL = URL(string: "localdevvpn://")!
    private static let localDevVPNEnableURL = URL(string: "localdevvpn://enable?scheme=locus")!

    // Clash Mi (https://clashmi.app). URL schemes from its Info.plist / FAQ.
    static let clashMiAppStoreURL = URL(string: "https://apps.apple.com/app/clash-mi/id6744321968")!
    private static let clashMiDetectURL = URL(string: "clashmi://")!
    private static let clashMiConnectURL = URL(string: "clash://connect?background=true")!

    /// Public copy of the loopback profile (the one StikDebug's setup imports). Clash Mi adds
    /// profiles by link: Profiles → + → add config link → paste this.
    static let profileLink = "https://raw.githubusercontent.com/StikDebug/StikDebug/main/loopback.yaml"

    /// The same profile, shown in-app so it can be checked or hosted elsewhere.
    static var profileYAML: String {
        """
        mode: rule
        tun:
          enable: true
          loopback-address:
            - \(TunnelConfig.targetIP)
        proxies:
          - name: Local Direct
            type: direct
        rules:
          - MATCH,DIRECT
          - MATCH,Local Direct
        """
    }

    static var hasLocalDevVPN: Bool { UIApplication.shared.canOpenURL(localDevVPNDetectURL) }
    static var hasClashMi: Bool { UIApplication.shared.canOpenURL(clashMiDetectURL) }

    /// The tunnel app that will be used: LocalDevVPN if present, otherwise Clash Mi.
    static var provider: Provider { hasLocalDevVPN ? .localDevVPN : .clashMi }

    static var isInstalled: Bool { hasLocalDevVPN || hasClashMi }

    static var appStoreURL: URL { clashMiAppStoreURL }

    /// True when traffic to the tunnel peer (usually `10.7.0.1`) leaves through a VPN interface.
    ///
    /// Current LocalDevVPN puts `10.7.1.1/32` on the utun and only *routes* `10.7.0.1`.
    /// Looking for `10.7.0.x` on an interface misses that, so the status chip stayed on
    /// “Connect” while teleport still worked.
    static var isConnected: Bool {
        let target = TunnelConfig.targetIP
        if let source = udpRouteSourceAddress(for: target),
           let name = interfaceName(owning: source),
           isTunnelInterface(name) {
            return true
        }
        // Older builds assigned `10.7.0.0/24` directly to the utun.
        return tunnelInterfaceAddresses().contains { address in
            address == target || sharesPrivatePrefix(address, target)
        }
    }

    /// Switch the tunnel on (LocalDevVPN returns to this app by itself; Clash Mi connects in the background).
    static func openInstalled() {
        switch provider {
        case .localDevVPN:
            UIApplication.shared.open(localDevVPNEnableURL)
        case .clashMi:
            UIApplication.shared.open(clashMiConnectURL)
        }
    }

    /// Open Clash Mi itself, e.g. to add or select the loopback profile.
    static func openTunnelApp() {
        UIApplication.shared.open(provider == .localDevVPN ? localDevVPNDetectURL : clashMiDetectURL)
    }

    static func openAppStore() {
        UIApplication.shared.open(appStoreURL)
    }

    /// Connect if a tunnel app is installed; otherwise open Clash Mi in the App Store.
    static func openOrInstall() {
        if isInstalled {
            openInstalled()
        } else {
            openAppStore()
        }
    }

    static func copyProfileLink() {
        UIPasteboard.general.string = profileLink
    }

    static func copyProfileYAML() {
        UIPasteboard.general.string = profileYAML
    }

    /// UDP `connect` sends nothing. The kernel only picks the source address for the route.
    private static func udpRouteSourceAddress(for host: String) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = in_port_t(9).bigEndian
        guard inet_pton(AF_INET, host, &remote.sin_addr) == 1 else { return nil }

        let connected = withUnsafePointer(to: &remote) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                connect(fd, address, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                getsockname(fd, address, &length)
            }
        }
        guard named == 0 else { return nil }

        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &local.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        let address = String(cString: buffer)
        return address == "0.0.0.0" ? nil : address
    }

    private static func interfaceName(owning address: String) -> String? {
        enumerateIPv4 { name, host in
            host == address ? name : nil
        }
    }

    private static func tunnelInterfaceAddresses() -> [String] {
        var found: [String] = []
        enumerateIPv4 { name, host in
            if isTunnelInterface(name) { found.append(host) }
            return nil as String?
        }
        return found
    }

    private static func isTunnelInterface(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
    }

    private static func sharesPrivatePrefix(_ address: String, _ target: String) -> Bool {
        let addressParts = address.split(separator: ".")
        let targetParts = target.split(separator: ".")
        guard addressParts.count == 4, targetParts.count == 4 else { return false }
        return addressParts[0] == targetParts[0]
            && addressParts[1] == targetParts[1]
            && addressParts[2] == targetParts[2]
    }

    @discardableResult
    private static func enumerateIPv4<T>(_ body: (String, String) -> T?) -> T? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let interface = current.pointee
            if let address = interface.ifa_addr,
               address.pointee.sa_family == UInt8(AF_INET),
               let namePtr = interface.ifa_name {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    address,
                    socklen_t(MemoryLayout<sockaddr_in>.size),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    if let match = body(String(cString: namePtr), String(cString: host)) {
                        return match
                    }
                }
            }
            pointer = interface.ifa_next
        }
        return nil
    }
}
