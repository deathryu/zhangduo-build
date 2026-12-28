import Foundation
import Network
import UIKit

// MARK: - Probe type

/// Result of a TCP probe of this device's own debug service.
///
/// The shape lives on `LocalDevVPN` for historical reasons (it was the only
/// provider when it was written) and is shared by every provider — the question
/// "is the service reachable, denied, or absent" is the same whoever publishes
/// the tunnel.
typealias LoopbackProbe = LocalDevVPN.TunnelProbe

// MARK: - Providers

/// Which local-loopback provider makes this device's `remoted` service routable.
///
/// All three speak the same contract: a Network Extension in loopback mode
/// publishes the device's own debug port at `10.7.0.1:49152`, and this app is
/// just an ordinary network client of it. Only the UI — how the tunnel is
/// started and where the app comes from — differs.
enum LoopbackKind: String, CaseIterable, Identifiable {
    case localDevVPN
    case clashMi
    case stosVPN

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .localDevVPN: return "LocalDevVPN"
        case .clashMi: return "Clash Mi"
        case .stosVPN: return "StosVPN"
        }
    }

    /// Scheme the app registers, used only as a `canOpenURL:` probe.
    ///
    /// Every one of these has to appear in `LSApplicationQueriesSchemes`; iOS
    /// answers `false` for anything else no matter what is installed, which
    /// would silently report "not installed" for an installed app.
    var scheme: String {
        switch self {
        case .localDevVPN: return "localdevvpn"
        case .clashMi: return "clashmi"
        case .stosVPN: return "stosvpn"
        }
    }

    /// LocalDevVPN was pulled from the App Store (the old `id6755608044` link
    /// now dead-ends). Anyone who already has it can keep using it, so it stays
    /// selectable — it just can't be offered as a download any more.
    var isDelistedFromAppStore: Bool { self == .localDevVPN }

    /// Where to get it. A search link rather than an id, so a rename or a
    /// re-listing doesn't turn this into another dead link.
    var storeURL: URL? {
        switch self {
        case .localDevVPN:
            return nil
        case .clashMi:
            return URL(string: "https://apps.apple.com/cn/search?term=Clash%20Mi")
        case .stosVPN:
            return URL(string: "https://apps.apple.com/cn/search?term=StosVPN")
        }
    }

    /// One tap that starts the tunnel and hands control back to this app.
    var enableURL: URL? {
        switch self {
        case .localDevVPN:
            return URL(string: "localdevvpn://enable?scheme=zhangduo-app")
        case .clashMi, .stosVPN:
            // Neither takes a "connect and come back" URL; the user starts the
            // tunnel in the app. `openApp` below is the best we can do.
            return nil
        }
    }

    /// Clash Mi can import a whole config from a URL, which is what makes the
    /// replacement as cheap as the original: the nine-line loopback profile is
    /// hosted by BariStore (the same one BariStore and StikDebug ship).
    var installConfigURL: URL? {
        guard self == .clashMi else { return nil }
        return URL(string: "clashmi://install-config?url=https%3A%2F%2Fbarismd.github.io%2FBariStore%2Floopback.yaml&name=zhangduo-loopback")
    }

    var setupHint: String {
        switch self {
        case .localDevVPN:
            return "已从 App Store 下架。已安装的可以继续用；新装机请改用 Clash Mi。"
        case .clashMi:
            return "点「一键导入回环配置」，导入后回 Clash Mi 打开开关，再回来挂载。"
        case .stosVPN:
            return "在 StosVPN 里手动连上回环隧道，再回来挂载。"
        }
    }
}

// MARK: - Settings

/// Addresses, defaults and the experimental switch — deliberately free of any
/// UI dependency.
///
/// The DDI mount runs on its own thread, off the main actor, and reads the
/// address there; that is why this is a separate type from `LoopbackSettings`
/// rather than the same one. Anything that touches UIKit stays out of here.
enum LoopbackAddress {

    /// Where a tunnel provider publishes the debug service. Not configurable in
    /// any of the three apps.
    static let tunnelHost = "10.7.0.1"
    /// `remoted` — the RemotePairing service the tunnel exposes.
    static let tunnelPort: UInt16 = 49152
    /// The direct hypothesis: iOS may let the app reach its own `remoted`
    /// without any tunnel at all.
    static let directHost = "127.0.0.1"

    static let directProbeKey = "directLoopbackProbe"

    /// Hidden switch: skip the tunnel app entirely and dial 127.0.0.1:49152.
    static var directProbeEnabled: Bool {
        UserDefaults.standard.bool(forKey: directProbeKey)
    }

    static var host: String { directProbeEnabled ? directHost : tunnelHost }
    static var addressText: String { "\(host):\(tunnelPort)" }

    /// Which provider the user picked. Read here too, so error strings that are
    /// raised off the main actor can name the app without hopping.
    static var provider: LoopbackKind {
        let raw = UserDefaults.standard.string(forKey: LoopbackSettings.providerKey) ?? ""
        return LoopbackKind(rawValue: raw) ?? .localDevVPN
    }
}

// MARK: - Settings (UI)

/// The same settings the screens bind to, plus the one UIKit probe.
enum LoopbackSettings {

    static let providerKey = "loopbackProvider"
    static let directProbeKey = LoopbackAddress.directProbeKey

    static let tunnelHost = LoopbackAddress.tunnelHost
    static let tunnelPort: UInt16 = LoopbackAddress.tunnelPort
    static let directHost = LoopbackAddress.directHost

    static var provider: LoopbackKind {
        get { LoopbackAddress.provider }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    static var directProbe: Bool {
        get { LoopbackAddress.directProbeEnabled }
        set { UserDefaults.standard.set(newValue, forKey: directProbeKey) }
    }

    static var host: String { LoopbackAddress.host }
    static var port: UInt16 { LoopbackAddress.tunnelPort }
    static var addressText: String { LoopbackAddress.addressText }

    /// Whether the selected tunnel app answers its scheme probe.
    ///
    /// Requires the scheme in `LSApplicationQueriesSchemes` — without it iOS
    /// answers `false` no matter what is installed.
    @MainActor
    static var isTunnelAppInstalled: Bool {
        guard let url = URL(string: provider.scheme + "://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Dial whatever the current setting says the debug service lives at.
    ///
    /// With the direct switch on there is no tunnel to be "down": a failure
    /// means the hypothesis is wrong on this iOS build, which the UI says in
    /// those words rather than blaming a VPN.
    static func probe(timeout: TimeInterval = 1.5) async -> LoopbackProbe {
        await LoopbackProbeKit.probe(host: LoopbackAddress.host,
                                     port: LoopbackAddress.tunnelPort,
                                     timeout: timeout)
    }
}

// MARK: - Probing

/// The one place that knows how to ask "is anything listening there".
enum LoopbackProbeKit {

    /// A TCP connection to the service the mount talks to — not an interface
    /// inspection. Another VPN can use the same address range, and a tunnel
    /// interface is not always listed, so a connection is the only honest test.
    /// It also tells a Local Network denial apart from "nothing there".
    static func probe(host: String, port: UInt16, timeout: TimeInterval = 1.5) async -> LoopbackProbe {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .unreachable("bad port") }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "zhangduo.loopback.probe")

        let result: LoopbackProbe = await withCheckedContinuation { cont in
            var done = false
            func finish(_ r: LoopbackProbe) {
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: r)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.reachable)
                case .waiting(let err), .failed(let err):
                    if #available(iOS 14.2, *), conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        finish(.localNetworkDenied)
                    } else if case .waiting = state {
                        // A refused connect retries until the timeout.
                        _ = err
                    } else {
                        finish(.unreachable(err.localizedDescription))
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if #available(iOS 14.2, *), conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    finish(.localNetworkDenied)
                } else {
                    finish(.unreachable("no answer in \(timeout)s"))
                }
            }
        }
        ictrlLog("Loopback probe \(host):\(port) → \(result); interfaces: \(LocalDevVPN.interfaceSummary())")
        return result
    }
}
