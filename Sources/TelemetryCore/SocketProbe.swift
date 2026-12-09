import Darwin
import Foundation

public enum DevPortsState: Int, Equatable, Codable, Sendable {
    case clear = 0, local = 1, exposed = 2, unavailable = 3, partial = 4

    public var label: String {
        switch self {
        case .clear: return "Clear"
        case .local: return "Local"
        case .exposed: return "Exposed"
        case .unavailable: return "Unavailable"
        case .partial: return "Partial"
        }
    }
}

public struct RawListeningSocket: Equatable, Codable, Sendable {
    public var pid: Int32
    public var processName: String
    public var port: UInt16
    public var bindAddress: String
    public var isIPv6: Bool
    public var isLanExposed: Bool
    public var clientCount: Int
    public var footprintBytes: UInt64

    public init(
        pid: Int32, processName: String, port: UInt16, bindAddress: String,
        isIPv6: Bool = false, isLanExposed: Bool, clientCount: Int = 0, footprintBytes: UInt64 = 0
    ) {
        self.pid = pid; self.processName = processName; self.port = port; self.bindAddress = bindAddress
        self.isIPv6 = isIPv6; self.isLanExposed = isLanExposed
        self.clientCount = clientCount; self.footprintBytes = footprintBytes
    }
}

public struct RawSocketScan: Equatable, Codable, Sendable {
    public var listeners: [RawListeningSocket]
    public var egressFlows: [RawEgressFlow]
    public var inspectedProcessCount: Int
    public var truncated: Bool

    public init(
        listeners: [RawListeningSocket] = [],
        egressFlows: [RawEgressFlow] = [],
        inspectedProcessCount: Int = 0,
        truncated: Bool = false
    ) {
        self.listeners = listeners
        self.egressFlows = egressFlows
        self.inspectedProcessCount = inspectedProcessCount
        self.truncated = truncated
    }
}

public struct DevPortRow: Equatable, Codable, Sendable {
    public var pid: Int32
    public var processName: String
    public var port: UInt16
    public var bindLabel: String
    public var isLanExposed: Bool
    public var clientCount: Int
    public var footprintBytes: UInt64

    public init(
        pid: Int32, processName: String, port: UInt16, bindLabel: String,
        isLanExposed: Bool, clientCount: Int, footprintBytes: UInt64
    ) {
        self.pid = pid; self.processName = processName; self.port = port; self.bindLabel = bindLabel
        self.isLanExposed = isLanExposed; self.clientCount = clientCount; self.footprintBytes = footprintBytes
    }
}

public struct DevPortsSnapshot: Equatable, Codable, Sendable {
    public var listeners: [DevPortRow]
    public var totalListenerCount: Int
    public var lanExposedCount: Int
    public var totalClientCount: Int
    public var state: DevPortsState
    public var truncated: Bool
    public var status: DomainStatus

    public init(
        listeners: [DevPortRow] = [],
        totalListenerCount: Int? = nil,
        lanExposedCount: Int = 0,
        totalClientCount: Int = 0,
        state: DevPortsState = .unavailable,
        truncated: Bool = false,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.listeners = listeners
        self.totalListenerCount = totalListenerCount ?? listeners.count
        self.lanExposedCount = lanExposedCount
        self.totalClientCount = totalClientCount
        self.state = state
        self.truncated = truncated
        self.status = status
    }
}

public enum SocketProbeLogic {
    public static func sanitize(_ text: String, maxLength: Int = 36) -> String {
        CodingAgentProbeLogic.sanitize(text, maxLength: maxLength)
    }

    public static func classifyIPv4Bind(_ addr: in_addr) -> (address: String, isLanExposed: Bool) {
        let host = UInt32(bigEndian: addr.s_addr)
        let b0 = (host >> 24) & 0xFF
        let b1 = (host >> 16) & 0xFF
        let b2 = (host >> 8) & 0xFF
        let b3 = host & 0xFF
        let str = "\(b0).\(b1).\(b2).\(b3)"
        if host == 0 {
            return ("0.0.0.0", true)
        }
        if b0 == 127 {
            return (str, false)
        }
        return (str, true)
    }

    public static func classifyIPv6Bind(_ addr: in6_addr) -> (address: String, isLanExposed: Bool) {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return ("::", true) }
        // Unspecified :: -> wildcard LAN exposed
        if bytes.allSatisfy({ $0 == 0 }) {
            return ("::", true)
        }
        // Loopback ::1
        if bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
            return ("::1", false)
        }
        // IPv4-mapped ::ffff:a.b.c.d
        if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let b0 = bytes[12], b1 = bytes[13], b2 = bytes[14], b3 = bytes[15]
            let v4Str = "\(b0).\(b1).\(b2).\(b3)"
            if b0 == 0 && b1 == 0 && b2 == 0 && b3 == 0 { return ("0.0.0.0", true) }
            return (v4Str, b0 != 127)
        }
        var copy = addr
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if inet_ntop(AF_INET6, &copy, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
            let s = String(cString: buf)
            return (sanitize(s, maxLength: 48), true)
        }
        return ("::", true)
    }

    public static func formatBindLabel(address: String, isLanExposed: Bool) -> String {
        if isLanExposed {
            if address == "0.0.0.0" { return "0.0.0.0 LAN" }
            if address == "::" { return ":: LAN" }
            return "\(address) LAN"
        }
        return address
    }

    public static func buildSnapshot(
        raw: RawSocketScan?,
        displayLimit: Int = 16,
        monotonicNs: UInt64
    ) -> DevPortsSnapshot {
        guard let raw else {
            return DevPortsSnapshot(
                state: .unavailable,
                status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
            )
        }

        // Deduplicate dual-stack listeners by (pid, port); LAN exposure wins, client counts use max because per-process established count is already summed across families.
        struct Key: Hashable { let pid: Int32; let port: UInt16 }
        var merged: [Key: RawListeningSocket] = [:]
        for item in raw.listeners where item.port > 0 {
            let key = Key(pid: item.pid, port: item.port)
            if var prev = merged[key] {
                if item.isLanExposed && !prev.isLanExposed {
                    prev.isLanExposed = true
                    prev.bindAddress = item.bindAddress
                    prev.isIPv6 = item.isIPv6
                } else if item.isLanExposed == prev.isLanExposed && prev.isIPv6 && !item.isIPv6 {
                    // Prefer concise IPv4 label when dual-stack exposure matches.
                    prev.bindAddress = item.bindAddress
                    prev.isIPv6 = false
                }
                prev.clientCount = max(prev.clientCount, item.clientCount)
                prev.footprintBytes = max(prev.footprintBytes, item.footprintBytes)
                merged[key] = prev
            } else {
                merged[key] = item
            }
        }

        var rows = merged.values.map { item in
            DevPortRow(
                pid: item.pid,
                processName: sanitize(item.processName.isEmpty ? String(item.pid) : item.processName, maxLength: 32),
                port: item.port,
                bindLabel: formatBindLabel(address: item.bindAddress, isLanExposed: item.isLanExposed),
                isLanExposed: item.isLanExposed,
                clientCount: max(0, item.clientCount),
                footprintBytes: item.footprintBytes
            )
        }
        rows.sort { a, b in
            if a.isLanExposed != b.isLanExposed { return a.isLanExposed }
            // Keep well-known/registered dev ports (<49152) ahead of macOS ephemeral IPC ports.
            let aEphemeral = a.port >= 49_152
            let bEphemeral = b.port >= 49_152
            if aEphemeral != bEphemeral { return !aEphemeral }
            if a.port != b.port { return a.port < b.port }
            return a.pid < b.pid
        }

        let lanCount = rows.filter(\.isLanExposed).count
        let clientSum = rows.reduce(0) { $0 + $1.clientCount }
        let state: DevPortsState
        if lanCount > 0 {
            state = .exposed
        } else if raw.truncated {
            state = .partial
        } else if !rows.isEmpty {
            state = .local
        } else {
            state = .clear
        }

        return DevPortsSnapshot(
            listeners: Array(rows.prefix(max(0, displayLimit))),
            totalListenerCount: rows.count,
            lanExposedCount: lanCount,
            totalClientCount: clientSum,
            state: state,
            truncated: raw.truncated,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: monotonicNs)
        )
    }
    /// Filters out established TCP connections accepted on a process's own listening ports so
    /// inbound public clients (which have ephemeral remote ports) are not misclassified as outbound egress.
    public static func filterAcceptedInboundTCP(
        candidates: [(localPort: UInt16, flow: RawEgressFlow)],
        listeningPorts: Set<UInt16>
    ) -> [RawEgressFlow] {
        candidates.compactMap { cand in
            if cand.flow.transport == .tcp && listeningPorts.contains(cand.localPort) {
                return nil
            }
            return cand.flow
        }
    }
}

/// Zero-TCC user-UID socket scanner via `PROC_PIDLISTFDS` + `PROC_PIDFDSOCKETINFO`.
/// Inspects only processes owned by `geteuid()`, collects local TCP listeners and public IPv4/IPv6
/// TCP/UDP egress flows in a single pass, never performs reverse DNS, and bounds FD/socket counts.
public final class DarwinSocketProbe {
    public static let maxFDsPerProcess = 4096
    public static let maxSocketsPerProcess = 256
    public static let maxTotalSocketsPerScan = 4096

    private let processProbe = DarwinProcessProbe()
    private let uid: uid_t

    public init(uid: uid_t = geteuid()) {
        self.uid = uid
    }

    public func readListeningSockets() -> RawSocketScan {
        readSockets(includeListeners: true, includeEgress: false)
    }

    public func readSockets(includeListeners: Bool, includeEgress: Bool) -> RawSocketScan {
        guard includeListeners || includeEgress else {
            return RawSocketScan()
        }
        // Scan descending PID order so recently started dev servers and active apps are inspected first under cap.
        let pids = Set(processProbe.listPIDs()).sorted(by: >)
        var listeners: [RawListeningSocket] = []
        // Track only non-loopback (LAN/wildcard) listening ports across PIDs so loopback-only ephemeral IPC listeners
        // never suppress unrelated outbound public TCP connections that happen to share an ephemeral local port.
        var allPublicListeningPorts = Set<UInt16>()
        var pendingEgress: [(localPort: UInt16, flow: RawEgressFlow)] = []
        var inspectedProcesses = 0
        var totalSocketsChecked = 0
        var truncated = false
        let fdSize = Int32(MemoryLayout<proc_fdinfo>.stride)
        let sockInfoSize = Int32(MemoryLayout<socket_fdinfo>.size)

        for pid in pids where pid > 1 {
            guard processProbe.ownerUID(pid: pid) == uid else { continue }
            if totalSocketsChecked >= Self.maxTotalSocketsPerScan {
                truncated = true
                break
            }
            inspectedProcesses += 1

            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            let fdCount = min(Int(needed) / Int(fdSize), Self.maxFDsPerProcess)
            if Int(needed) / Int(fdSize) > Self.maxFDsPerProcess { truncated = true }
            guard fdCount > 0 else { continue }

            var fdBuf = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
            let actualBytes = fdBuf.withUnsafeMutableBytes { raw in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
            }
            guard actualBytes > 0 else { continue }
            let actualCount = min(fdCount, Int(actualBytes) / Int(fdSize))

            var procListeners: [(port: UInt16, bind: String, isIPv6: Bool, isLan: Bool)] = []
            var procListeningPorts = Set<UInt16>()
            var procEgress: [(localPort: UInt16, addr: String, isIPv6: Bool, port: UInt16, transport: EgressTransport, region: EgressRegion)] = []
            var establishedByLocalPort: [UInt16: Int] = [:]
            var procSocketsChecked = 0

            for i in 0..<actualCount {
                let fd = fdBuf[i]
                guard fd.proc_fdtype == PROX_FDTYPE_SOCKET else { continue }
                if procSocketsChecked >= Self.maxSocketsPerProcess || totalSocketsChecked >= Self.maxTotalSocketsPerScan {
                    truncated = true
                    break
                }
                procSocketsChecked += 1
                totalSocketsChecked += 1

                var si = socket_fdinfo()
                let rc = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, sockInfoSize)
                guard rc == sockInfoSize else { continue }
                let family = si.psi.soi_family
                guard family == AF_INET || family == AF_INET6 else { continue }

                if si.psi.soi_kind == SOCKINFO_TCP {
                    let tcp = si.psi.soi_proto.pri_tcp
                    if tcp.tcpsi_state == TSI_S_LISTEN {
                        let lport = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
                        guard lport > 0 else { continue }
                        let vflag = tcp.tcpsi_ini.insi_vflag
                        let isIPv4 = (family == AF_INET) || ((vflag & UInt8(INI_IPV4)) != 0 && (vflag & UInt8(INI_IPV6)) == 0)
                        let info: (address: String, isLanExposed: Bool)
                        if isIPv4 {
                            info = SocketProbeLogic.classifyIPv4Bind(tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4)
                        } else {
                            info = SocketProbeLogic.classifyIPv6Bind(tcp.tcpsi_ini.insi_laddr.ina_6)
                        }
                        if info.isLanExposed {
                            procListeningPorts.insert(lport)
                            allPublicListeningPorts.insert(lport)
                        }
                        if includeListeners {
                            procListeners.append((lport, info.address, !isIPv4, info.isLanExposed))
                        }
                    } else if tcp.tcpsi_state == TSI_S_ESTABLISHED {
                        let lport = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
                        if includeListeners && lport > 0 {
                            establishedByLocalPort[lport, default: 0] += 1
                        }
                        if includeEgress {
                            let fport = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_fport))
                            guard fport > 0 else { continue }
                            let vflag = tcp.tcpsi_ini.insi_vflag
                            let isIPv4 = (family == AF_INET) || ((vflag & UInt8(INI_IPV4)) != 0 && (vflag & UInt8(INI_IPV6)) == 0)
                            if isIPv4 {
                                if let info = EgressAtlasProbeLogic.classifyPublicIPv4(tcp.tcpsi_ini.insi_faddr.ina_46.i46a_addr4) {
                                    procEgress.append((lport, info.address, false, fport, .tcp, info.region))
                                }
                            } else {
                                if let info = EgressAtlasProbeLogic.classifyPublicIPv6(tcp.tcpsi_ini.insi_faddr.ina_6) {
                                    procEgress.append((lport, info.address, info.isIPv6, fport, .tcp, info.region))
                                }
                            }
                        }
                    }
                } else if includeEgress && si.psi.soi_kind == SOCKINFO_IN && si.psi.soi_protocol == IPPROTO_UDP {
                    let inSock = si.psi.soi_proto.pri_in
                    let fport = UInt16(bigEndian: UInt16(truncatingIfNeeded: inSock.insi_fport))
                    guard fport > 0 else { continue }
                    let vflag = inSock.insi_vflag
                    let isIPv4 = (family == AF_INET) || ((vflag & UInt8(INI_IPV4)) != 0 && (vflag & UInt8(INI_IPV6)) == 0)
                    if isIPv4 {
                        if let info = EgressAtlasProbeLogic.classifyPublicIPv4(inSock.insi_faddr.ina_46.i46a_addr4) {
                            procEgress.append((0, info.address, false, fport, .udp, info.region))
                        }
                    } else {
                        if let info = EgressAtlasProbeLogic.classifyPublicIPv6(inSock.insi_faddr.ina_6) {
                            procEgress.append((0, info.address, info.isIPv6, fport, .udp, info.region))
                        }
                    }
                }
            }

            let hasCandidateEgress = procEgress.contains { $0.transport != .tcp || !procListeningPorts.contains($0.localPort) }
            if !procListeners.isEmpty || hasCandidateEgress {
                let name = processProbe.name(pid: pid) ?? String(pid)
                if !procListeners.isEmpty {
                    let footprint: UInt64
                    if case .usage(let u) = processProbe.readUsage(pid: pid) {
                        footprint = u.footprintBytes
                    } else {
                        footprint = 0
                    }
                    for item in procListeners {
                        listeners.append(RawListeningSocket(
                            pid: pid,
                            processName: name,
                            port: item.port,
                            bindAddress: item.bind,
                            isIPv6: item.isIPv6,
                            isLanExposed: item.isLan,
                            clientCount: establishedByLocalPort[item.port] ?? 0,
                            footprintBytes: footprint
                        ))
                    }
                }
                if hasCandidateEgress {
                    for item in procEgress where item.transport != .tcp || !procListeningPorts.contains(item.localPort) {
                        pendingEgress.append((
                            localPort: item.localPort,
                            flow: RawEgressFlow(
                                pid: pid,
                                processName: name,
                                remoteAddress: item.addr,
                                isIPv6: item.isIPv6,
                                remotePort: item.port,
                                transport: item.transport,
                                region: item.region
                            )
                        ))
                    }
                }
            }
        }

        // Filter accepted inbound TCP sockets against ALL scanned non-loopback user-UID listening ports
        // so parent-listener / child-worker socket handoffs are excluded cleanly without colliding with loopback IPC ports.
        let egressFlows = SocketProbeLogic.filterAcceptedInboundTCP(
            candidates: pendingEgress,
            listeningPorts: allPublicListeningPorts
        )

        return RawSocketScan(
            listeners: listeners,
            egressFlows: egressFlows,
            inspectedProcessCount: inspectedProcesses,
            truncated: truncated
        )
    }
}
