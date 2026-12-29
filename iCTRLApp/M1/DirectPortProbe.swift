import Foundation
import Network

/// The channel-A question, as a test rather than an opinion: can this app reach the
/// device's own debug service at `127.0.0.1:49152` without a tunnel?
///
/// Scope is deliberately narrow. A TCP connection that completes proves the service is
/// listening and iOS lets an app dial its own loopback — which is the whole point of the
/// hypothesis, because a PacketTunnel entitlement is not available on the free signing
/// chain. It does *not* prove the RSD handshake works: that is a protocol question, and
/// this probe refuses to pretend it answered it. If the port refuses the connection,
/// channel A is dead on this iOS build regardless of what the handshake would do.
@MainActor
final class DirectPortProbe: ObservableObject {

    /// One line per thing actually tried, in order. The console shows them as-is so a
    /// reader can tell "nothing was listening" from "we never tried".
    @Published private(set) var lines: [String] = []
    @Published private(set) var running = false
    @Published private(set) var verdict: Verdict = .untested

    enum Verdict: Equatable {
        case untested
        /// The service answered on loopback: channel A is worth building.
        case listening
        /// Connection completed but nothing was sent within the window.
        case silent
        /// Refused / timed out / Local Network denied: channel A is a dead end here.
        case refused(String)

        var label: String {
            switch self {
            case .untested: return "未测"
            case .listening: return "49152 在听（通道 A 可继续）"
            case .silent: return "连上但无回话（需握手才能定性）"
            case .refused: return "连不上（通道 A 在本机不可行）"
            }
        }
    }

    static let loopbackHost = "127.0.0.1"
    static let tunnelHost = LoopbackAddress.tunnelHost
    static let port: UInt16 = LoopbackAddress.tunnelPort

    /// Test loopback first, then the tunnel address for contrast — same service on a
    /// second path is the control that tells a real refusal apart from a broken probe.
    func run() async {
        guard !running else { return }
        running = true
        lines = []
        verdict = .untested
        defer { running = false }

        let direct = await probe(host: Self.loopbackHost)
        lines.append("\(Self.loopbackHost):\(Self.port) → \(direct.text)")
        verdict = direct.verdict

        let tunnel = await probe(host: Self.tunnelHost)
        lines.append("\(Self.tunnelHost):\(Self.port) → \(tunnel.text)（对照，隧道路径）")

        switch (direct.verdict, tunnel.verdict) {
        case (.refused, .listening):
            lines.append("结论：隧道能到、回环不能到，说明限制在 iOS 的 loopback 权限，不是服务没起。")
        case (.listening, _):
            lines.append("结论：回环直接可达，握手协议留 M2 按 RSD 实现，不再需要隧道做前置。")
        case (.silent, .silent):
            lines.append("结论：两条路都连得上、都不主动开口 —— 端口在听，等客户端先握手。通道 A 待定，M2 按 RSD 做 TLS 握手定性。")
        case (.silent, _):
            lines.append("结论：回环连得上、对方要握手才开口。通道 A 待定，M2 按 RSD 做 TLS 握手定性。")
        default:
            break
        }
    }

    private struct Probe {
        var verdict: Verdict
        var text: String
    }

    /// Connect, then wait for the first byte. The debug service speaks first on a real
    /// RSD session, so a silent socket is informative only in combination with the
    /// connect succeeding — hence a distinct verdict rather than a pass/fail.
    private func probe(host: String) async -> Probe {
        guard let nwPort = NWEndpoint.Port(rawValue: Self.port) else {
            return Probe(verdict: .refused("bad port"), text: "端口号非法")
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "zhangduo.direct.probe.\(host)")

        return await withCheckedContinuation { cont in
            var done = false
            func finish(_ p: Probe) {
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: p)
            }

            // Both budgets are knobs in 调试参数 → 通道探测. The 1.5 s horizon
            // is the whole basis of the .silent verdict, so it cannot stay a
            // literal: a channel that waits longer than that to speak looks
            // identical to a dead one.
            let silentBudget = Double(ZDParamStore.int("chan_silent_ms")) / 1000.0
            let connectBudget = Double(ZDParamStore.int("chan_connect_ms")) / 1000.0
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    // Connected. Ask for one byte; silence for the silent budget means the socket is
                    // open but the peer expects a client handshake first.
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 64) { data, _, isDone, error in
                        if let data, !data.isEmpty {
                            let head = data.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ")
                            finish(Probe(verdict: .listening,
                                         text: "连上并收到 \(data.count) 字节，头部 \(head)"))
                        } else if let error {
                            finish(Probe(verdict: .refused("recv: \(error.localizedDescription)"),
                                         text: "连上但接收失败：\(error.localizedDescription)"))
                        } else if isDone {
                            // Connect succeeded, then the peer sent FIN without
                            // asking us anything. That is a listener waiting for
                            // the client to speak first (RSD waits for the TLS
                            // hello), not a closed port: judged as "silent", to be
                            // settled by a real handshake in M2. Calling this
                            // "refused" read a listening service as a dead end.
                            finish(Probe(verdict: .silent,
                                         text: "连上后对方立即关闭（未握手就 FIN，\(host)）"))
                        } else {
                            finish(Probe(verdict: .silent, text: "连上，\(String(format: "%.1f", silentBudget))s 内没有主动数据"))
                        }
                    }
                    queue.asyncAfter(deadline: .now() + silentBudget) {
                        finish(Probe(verdict: .silent, text: "连上，\(String(format: "%.1f", silentBudget))s 内没有主动数据"))
                    }
                case .waiting(let err), .failed(let err):
                    if #available(iOS 14.2, *), conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        finish(Probe(verdict: .refused("local network denied"),
                                     text: "被本地网络权限拒绝"))
                    } else if case .failed = state {
                        finish(Probe(verdict: .refused(err.localizedDescription),
                                     text: "连接失败：\(err.localizedDescription)"))
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + connectBudget) {
                finish(Probe(verdict: .refused("timeout"), text: "\(String(format: "%.1f", connectBudget))s 内没有连上"))
            }
        }
    }
}
