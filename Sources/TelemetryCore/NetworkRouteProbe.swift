import CoreFoundation
import Darwin
import Foundation
import SystemConfiguration

public enum NetworkLinkState: Int, Equatable, Codable, Sendable {
    case online = 0, degraded = 1, offline = 2, unavailable = 3
    public var label: String {
        switch self {
        case .online: return "Online"
        case .degraded: return "Degraded"
        case .offline: return "Offline"
        case .unavailable: return "Unavailable"
        }
    }
}

public enum NetworkTunnelMode: String, Equatable, Codable, Sendable {
    case direct, tunnel, full, offline, unavailable
    public var label: String {
        switch self {
        case .direct: return "Direct"
        case .tunnel: return "VPN Active"
        case .full: return "Full VPN"
        case .offline: return "Offline"
        case .unavailable: return "Unavailable"
        }
    }
}

public struct RawNetworkInterfaceMeta: Equatable, Codable, Sendable {
    public var name: String
    public var hardwareKind: String
    public var mtu: UInt32
    public var baudrateBitsPerSec: UInt64
    public var rxBytes, txBytes: UInt64
    public var rxErrors, txErrors, rxDrops: UInt64
    public var isUp, isRunning: Bool

    public init(
        name: String, hardwareKind: String = "Unknown", mtu: UInt32 = 0, baudrateBitsPerSec: UInt64 = 0,
        rxBytes: UInt64 = 0, txBytes: UInt64 = 0, rxErrors: UInt64 = 0, txErrors: UInt64 = 0, rxDrops: UInt64 = 0,
        isUp: Bool = true, isRunning: Bool = true
    ) {
        self.name = name; self.hardwareKind = hardwareKind; self.mtu = mtu
        self.baudrateBitsPerSec = baudrateBitsPerSec
        self.rxBytes = rxBytes; self.txBytes = txBytes
        self.rxErrors = rxErrors; self.txErrors = txErrors; self.rxDrops = rxDrops
        self.isUp = isUp; self.isRunning = isRunning
    }
}

public struct RawNetworkTunnel: Equatable, Codable, Sendable {
    public var interfaceName: String
    public var serviceName: String?
    public var hasIPv4: Bool
    public var hasGlobalIPv6: Bool
    public var isPrimary: Bool

    public init(interfaceName: String, serviceName: String? = nil, hasIPv4: Bool = true, hasGlobalIPv6: Bool = false, isPrimary: Bool = false) {
        self.interfaceName = interfaceName; self.serviceName = serviceName
        self.hasIPv4 = hasIPv4; self.hasGlobalIPv6 = hasGlobalIPv6; self.isPrimary = isPrimary
    }
}

public struct RawRTTFeed: Equatable, Codable, Sendable {
    public var generatedAtUnixSeconds: Double
    public var ttlSeconds: Double
    public var target: String
    public var rttMs: Double
    public var jitterMs: Double?
    public var lossFraction: Double?

    public init(
        generatedAtUnixSeconds: Double, ttlSeconds: Double = 60,
        target: String, rttMs: Double, jitterMs: Double? = nil, lossFraction: Double? = nil
    ) {
        self.generatedAtUnixSeconds = generatedAtUnixSeconds; self.ttlSeconds = ttlSeconds
        self.target = target; self.rttMs = rttMs; self.jitterMs = jitterMs; self.lossFraction = lossFraction
    }
}

public enum RawRTTFeedSample: Equatable, Codable, Sendable {
    case loaded(RawRTTFeed)
    case missing
    case permissionDenied(String)
    case invalid(String)
}

public struct RawNetworkRouteStats: Equatable, Codable, Sendable {
    public var primary: RawNetworkInterfaceMeta?
    public var gateway: String?
    public var dnsServers: [String]
    public var hasProxy: Bool
    public var tunnels: [RawNetworkTunnel]
    public var rttFeed: RawRTTFeedSample?

    public init(
        primary: RawNetworkInterfaceMeta?,
        gateway: String? = nil,
        dnsServers: [String] = [],
        hasProxy: Bool = false,
        tunnels: [RawNetworkTunnel] = [],
        rttFeed: RawRTTFeedSample? = nil
    ) {
        self.primary = primary; self.gateway = gateway; self.dnsServers = dnsServers
        self.hasProxy = hasProxy; self.tunnels = tunnels; self.rttFeed = rttFeed
    }
}

public struct NetworkRouteSnapshot: Equatable, Codable, Sendable {
    public var linkState: NetworkLinkState
    public var interfaceName: String
    public var hardwareKind: String
    public var mtu: UInt32?
    public var linkSpeedMbps: Double?
    public var gateway: String?
    public var primaryDns: String?
    public var dnsCount: Int
    public var dnsServers: [String]
    public var hasProxy: Bool
    public var tunnelMode: NetworkTunnelMode
    public var vpnInterface: String?
    public var vpnServiceName: String?
    public var vpnCount: Int
    public var errorsPerSec: Double
    public var isErrorBaseline: Bool
    public var sessionRxBytes: UInt64
    public var sessionTxBytes: UInt64
    public var rttMs: Double?
    public var jitterMs: Double?
    public var lossFraction: Double?
    public var rttTarget: String?
    public var rttFreshness: SampleFreshness
    public var rttGeneratedAtUnixSeconds: Double?
    public var status: DomainStatus

    public init(
        linkState: NetworkLinkState = .unavailable,
        interfaceName: String = "none",
        hardwareKind: String = "Unknown",
        mtu: UInt32? = nil,
        linkSpeedMbps: Double? = nil,
        gateway: String? = nil,
        primaryDns: String? = nil,
        dnsCount: Int = 0,
        dnsServers: [String] = [],
        hasProxy: Bool = false,
        tunnelMode: NetworkTunnelMode = .unavailable,
        vpnInterface: String? = nil,
        vpnServiceName: String? = nil,
        vpnCount: Int = 0,
        errorsPerSec: Double = 0,
        isErrorBaseline: Bool = true,
        sessionRxBytes: UInt64 = 0,
        sessionTxBytes: UInt64 = 0,
        rttMs: Double? = nil,
        jitterMs: Double? = nil,
        lossFraction: Double? = nil,
        rttTarget: String? = nil,
        rttFreshness: SampleFreshness = .unavailable,
        rttGeneratedAtUnixSeconds: Double? = nil,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.linkState = linkState; self.interfaceName = interfaceName; self.hardwareKind = hardwareKind
        self.mtu = mtu; self.linkSpeedMbps = linkSpeedMbps; self.gateway = gateway
        self.primaryDns = primaryDns; self.dnsCount = dnsCount; self.dnsServers = dnsServers
        self.hasProxy = hasProxy; self.tunnelMode = tunnelMode
        self.vpnInterface = vpnInterface; self.vpnServiceName = vpnServiceName; self.vpnCount = vpnCount
        self.errorsPerSec = errorsPerSec; self.isErrorBaseline = isErrorBaseline
        self.sessionRxBytes = sessionRxBytes; self.sessionTxBytes = sessionTxBytes
        self.rttMs = rttMs; self.jitterMs = jitterMs; self.lossFraction = lossFraction
        self.rttTarget = rttTarget; self.rttFreshness = rttFreshness
        self.rttGeneratedAtUnixSeconds = rttGeneratedAtUnixSeconds; self.status = status
    }
}

public enum NetworkRouteProbeLogic {
    public static let defaultRTTTTLSeconds = 60.0
    public static let minRTTTTLSeconds = 5.0
    public static let maxRTTTTLSeconds = 86_400.0
    public static let maxFutureSkewSeconds = 300.0

    public static func sanitize(_ text: String, maxLength: Int = 48) -> String {
        let stripped = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? UnicodeScalar(32)! : scalar
        }))
        let collapsed = stripped.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength))
    }

    public static func isTunnelInterfaceName(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("wg")
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else {
            return nil
        }
        return n.doubleValue
    }

    public static func parseRTTFeed(data: Data) -> Result<RawRTTFeed, FeedParseError> {
        guard data.count <= HardenedFeedReader.maxFeedBytes else {
            return .failure(FeedParseError("RTT feed exceeds 64 KiB limit"))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            return .failure(FeedParseError("Malformed RTT feed JSON"))
        }
        guard let root = rawObj as? [String: Any] else {
            return .failure(FeedParseError("RTT feed root must be an object"))
        }
        guard let version = finiteDouble(root["schemaVersion"]), version == 1 else {
            return .failure(FeedParseError("RTT feed schemaVersion must be 1"))
        }
        guard let generatedAt = finiteDouble(root["generatedAt"]), generatedAt > 0, generatedAt < 1e12 else {
            return .failure(FeedParseError("RTT feed generatedAt must be a positive Unix timestamp"))
        }
        let ttlRaw = finiteDouble(root["ttlSeconds"]) ?? defaultRTTTTLSeconds
        let ttl = min(maxRTTTTLSeconds, max(minRTTTTLSeconds, ttlRaw))
        guard let rttMs = finiteDouble(root["rttMs"]), rttMs >= 0, rttMs <= 60_000 else {
            return .failure(FeedParseError("RTT feed rttMs must be in 0..60000"))
        }
        let jitterMs = finiteDouble(root["jitterMs"]).flatMap { ($0 >= 0 && $0 <= 60_000) ? $0 : nil }
        let lossFraction = finiteDouble(root["lossFraction"]).map { min(1.0, max(0.0, $0)) }
        let targetRaw = (root["target"] as? String).map { sanitize($0, maxLength: 64) } ?? ""
        let target = targetRaw.isEmpty ? "target" : targetRaw
        return .success(RawRTTFeed(
            generatedAtUnixSeconds: generatedAt,
            ttlSeconds: ttl,
            target: target,
            rttMs: rttMs,
            jitterMs: jitterMs,
            lossFraction: lossFraction
        ))
    }

    public static func evaluateRTT(
        sample: RawRTTFeedSample?,
        wallUnixSeconds: Double?
    ) -> (rttMs: Double?, jitterMs: Double?, lossFraction: Double?, target: String?, freshness: SampleFreshness) {
        guard let sample else { return (nil, nil, nil, nil, .unavailable) }
        switch sample {
        case .missing, .invalid:
            return (nil, nil, nil, nil, .unavailable)
        case .permissionDenied:
            return (nil, nil, nil, nil, .permissionDenied)
        case .loaded(let feed):
            let isStale: Bool
            if let wall = wallUnixSeconds, wall.isFinite {
                let rawAge = wall - feed.generatedAtUnixSeconds
                isStale = rawAge < -maxFutureSkewSeconds || rawAge > feed.ttlSeconds
            } else {
                isStale = false
            }
            return (feed.rttMs, feed.jitterMs, feed.lossFraction, feed.target, isStale ? .stale : .live)
        }
    }

    public static func classifyTunnel(
        primaryName: String?,
        tunnels: [RawNetworkTunnel]
    ) -> (mode: NetworkTunnelMode, active: RawNetworkTunnel?) {
        guard let primaryName, !primaryName.isEmpty else {
            return (.offline, nil)
        }
        if let primaryTunnel = tunnels.first(where: { $0.isPrimary || $0.interfaceName == primaryName }) {
            return (.full, primaryTunnel)
        }
        if isTunnelInterfaceName(primaryName) {
            return (.full, RawNetworkTunnel(interfaceName: primaryName, isPrimary: true))
        }
        if let active = tunnels.first {
            return (.tunnel, active)
        }
        return (.direct, nil)
    }

    public static func classifyLinkState(
        primary: RawNetworkInterfaceMeta?,
        dnsCount: Int,
        errorsPerSec: Double,
        isErrorBaseline: Bool,
        rttMs: Double?,
        lossFraction: Double?,
        rttFreshness: SampleFreshness
    ) -> NetworkLinkState {
        guard let primary, primary.isUp, primary.isRunning else {
            return .offline
        }
        if dnsCount == 0 {
            return .degraded
        }
        if !isErrorBaseline && errorsPerSec >= 1.0 {
            return .degraded
        }
        if rttFreshness == .live {
            if let rtt = rttMs, rtt >= 150.0 { return .degraded }
            if let loss = lossFraction, loss >= 0.05 { return .degraded }
        }
        return .online
    }
}

/// Zero-TCC native route, interface, DNS, VPN tunnel, and optional local-feed RTT probe.
/// Never calls CoreWLAN, never performs reverse DNS, and never sends outgoing network probes.
public final class DarwinNetworkRouteProbe {
    public static let rttFeedFilename = "net-rtt.json"
    private let dynamicStore: SCDynamicStore?
    private let feedsDirectoryPath: String
    private let lock = NSLock()
    private var hardwareMap: [String: String] = [:]
    private var hardwareMapRefreshedNs: UInt64 = 0
    private var cachedServiceNames: [String: String] = [:]
    private var serviceNamesRefreshedNs: UInt64 = 0
    private var rttFingerprint: FeedFileFingerprint?
    private var rttSample: RawRTTFeedSample?

    public init(feedsDirectoryURL: URL = HardenedFeedReader.defaultFeedsDirectory()) {
        self.dynamicStore = SCDynamicStoreCreate(nil, "com.cbzehner.underlay.route" as CFString, nil, nil)
        self.feedsDirectoryPath = feedsDirectoryURL.path
        self.hardwareMap = Self.loadHardwareMap()
        self.hardwareMapRefreshedNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
    }

    private static func loadHardwareMap() -> [String: String] {
        var map: [String: String] = [:]
        guard let list = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return map }
        for iface in list {
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
            let rawType = (SCNetworkInterfaceGetInterfaceType(iface) as String?) ?? ""
            let label: String
            if rawType == (kSCNetworkInterfaceTypeIEEE80211 as String) {
                label = "Wi-Fi"
            } else if rawType == (kSCNetworkInterfaceTypeEthernet as String) {
                let display = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?) ?? ""
                label = display.localizedCaseInsensitiveContains("Thunderbolt") ? "Thunderbolt" : "Ethernet"
            } else if rawType == "Bridge" || bsd.hasPrefix("bridge") {
                label = "Bridge"
            } else if rawType == (kSCNetworkInterfaceTypePPP as String)
                || rawType == (kSCNetworkInterfaceTypeIPSec as String)
                || rawType == (kSCNetworkInterfaceTypeL2TP as String) {
                label = "VPN"
            } else {
                label = NetworkRouteProbeLogic.isTunnelInterfaceName(bsd) ? "Tunnel" : "Network"
            }
            map[bsd] = label
        }
        return map
    }

    private func hardwareKind(for interfaceName: String, nowNs: UInt64) -> String {
        if NetworkRouteProbeLogic.isTunnelInterfaceName(interfaceName) { return "Tunnel" }
        lock.lock()
        let existing = hardwareMap[interfaceName]
        let lastRefresh = hardwareMapRefreshedNs
        lock.unlock()
        if let existing { return existing }
        if nowNs > lastRefresh && (nowNs - lastRefresh) >= 60_000_000_000 {
            let refreshed = Self.loadHardwareMap()
            lock.lock()
            hardwareMap = refreshed
            hardwareMapRefreshedNs = nowNs
            lock.unlock()
            if let found = refreshed[interfaceName] { return found }
        }
        if interfaceName.hasPrefix("en") { return "Ethernet" }
        if interfaceName.hasPrefix("bridge") { return "Bridge" }
        return "Network"
    }

    public func readRawRoute(includeRTTFeed: Bool) -> RawNetworkRouteStats {
        let nowNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
        var primaryName: String?
        var primaryService: String?
        var gateway: String?
        var dnsServers: [String] = []
        var hasProxy = false

        if let store = dynamicStore {
            let keys = [
                "State:/Network/Global/IPv4",
                "State:/Network/Global/IPv6",
                "State:/Network/Global/DNS",
                "State:/Network/Global/Proxies",
            ] as CFArray
            if let multi = SCDynamicStoreCopyMultiple(store, keys, nil) as? [String: Any] {
                for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
                    if let dict = multi[key] as? [String: Any],
                       let ifaceRaw = dict["PrimaryInterface"] as? String, !ifaceRaw.isEmpty {
                        let iface = NetworkRouteProbeLogic.sanitize(ifaceRaw, maxLength: 24)
                        if primaryName == nil {
                            primaryName = iface
                        }
                        if iface == primaryName {
                            if primaryService == nil, let svc = dict["PrimaryService"] as? String, !svc.isEmpty {
                                primaryService = svc
                            }
                            if gateway == nil, let router = dict["Router"] as? String, !router.isEmpty {
                                gateway = NetworkRouteProbeLogic.sanitize(router, maxLength: 48)
                            }
                        }
                    }
                }
                if let dnsDict = multi["State:/Network/Global/DNS"] as? [String: Any],
                   let rawAddrs = dnsDict["ServerAddresses"] as? [String] {
                    var seen = Set<String>()
                    for addr in rawAddrs {
                        let clean = NetworkRouteProbeLogic.sanitize(addr, maxLength: 48)
                        if !clean.isEmpty, seen.insert(clean).inserted {
                            dnsServers.append(clean)
                            if dnsServers.count >= 8 { break }
                        }
                    }
                }
                if let proxyDict = multi["State:/Network/Global/Proxies"] as? [String: Any] {
                    let proxyKeys = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable"]
                    hasProxy = proxyKeys.contains { ((proxyDict[$0] as? NSNumber)?.intValue ?? 0) != 0 }
                }
            }
        }

        let rawTunnels = readActiveTunnelInterfaces(primaryName: primaryName)
        let serviceNamesByIface = rawTunnels.isEmpty ? [:] : readServiceNamesByInterface(primaryService: primaryService, nowNs: nowNs)
        var tunnels = rawTunnels.map { t in
            RawNetworkTunnel(
                interfaceName: t.interfaceName,
                serviceName: serviceNamesByIface[t.interfaceName],
                hasIPv4: t.hasIPv4,
                hasGlobalIPv6: t.hasGlobalIPv6,
                isPrimary: t.isPrimary
            )
        }
        tunnels.sort { a, b in
            if a.isPrimary != b.isPrimary { return a.isPrimary }
            let aNamed = a.serviceName != nil, bNamed = b.serviceName != nil
            if aNamed != bNamed { return aNamed }
            return a.interfaceName < b.interfaceName
        }

        let primaryMeta = readPrimaryInterfaceMeta(primaryName: primaryName, nowNs: nowNs)
        let rttFeed = includeRTTFeed ? readRTTFeed() : nil

        return RawNetworkRouteStats(
            primary: primaryMeta,
            gateway: gateway,
            dnsServers: dnsServers,
            hasProxy: hasProxy,
            tunnels: tunnels,
            rttFeed: rttFeed
        )
    }

    private func readServiceNamesByInterface(primaryService: String?, nowNs: UInt64) -> [String: String] {
        lock.lock()
        let cached = cachedServiceNames
        let lastRefresh = serviceNamesRefreshedNs
        lock.unlock()
        if lastRefresh > 0 && nowNs >= lastRefresh && (nowNs - lastRefresh) < 15_000_000_000 {
            return cached
        }
        guard let store = dynamicStore else { return [:] }
        var result: [String: String] = [:]
        let patterns = [
            "State:/Network/Service/[^/]+/IPv4",
            "State:/Network/Service/[^/]+/IPv6",
            "Setup:/Network/Service/[^/]+",
        ] as CFArray
        if let multi = SCDynamicStoreCopyMultiple(store, nil, patterns) as? [String: Any] {
            var setupNames: [String: String] = [:]
            for (key, value) in multi where key.hasPrefix("Setup:/Network/Service/") {
                let parts = key.split(separator: "/")
                guard parts.count == 4,
                      let dict = value as? [String: Any],
                      let userDefined = dict["UserDefinedName"] as? String, !userDefined.isEmpty else { continue }
                setupNames[String(parts[3])] = NetworkRouteProbeLogic.sanitize(userDefined, maxLength: 32)
            }
            for (key, value) in multi where key.hasPrefix("State:/Network/Service/") {
                let parts = key.split(separator: "/")
                guard parts.count >= 4,
                      let dict = value as? [String: Any],
                      let iface = dict["InterfaceName"] as? String, !iface.isEmpty else { continue }
                let serviceID = String(parts[3])
                if let friendly = setupNames[serviceID], (result[iface] == nil || serviceID == primaryService) {
                    result[iface] = friendly
                }
            }
        }
        lock.lock()
        cachedServiceNames = result
        serviceNamesRefreshedNs = nowNs
        lock.unlock()
        return result
    }

    private func readActiveTunnelInterfaces(primaryName: String?) -> [RawNetworkTunnel] {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return [] }
        defer { freeifaddrs(first) }

        var byName: [String: (hasIPv4: Bool, hasGlobalIPv6: Bool)] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let namePtr = current.pointee.ifa_name else { continue }
            let name = String(cString: namePtr)
            guard NetworkRouteProbeLogic.isTunnelInterfaceName(name) else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                  (flags & IFF_LOOPBACK) == 0,
                  let sa = current.pointee.ifa_addr else { continue }

            let family = Int32(sa.pointee.sa_family)
            if family == AF_INET {
                let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let hostOrder = UInt32(bigEndian: sin.sin_addr.s_addr)
                let firstOctet = (hostOrder >> 24) & 0xFF
                let secondOctet = (hostOrder >> 16) & 0xFF
                // Exclude loopback (127/8) and IPv4 link-local (169.254/16).
                if firstOctet != 127 && !(firstOctet == 169 && secondOctet == 254) && hostOrder != 0 {
                    var entry = byName[name] ?? (false, false)
                    entry.hasIPv4 = true
                    byName[name] = entry
                }
            } else if family == AF_INET6 {
                let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let b0 = sin6.sin6_addr.__u6_addr.__u6_addr8.0
                let b1 = sin6.sin6_addr.__u6_addr.__u6_addr8.1
                // Exclude link-local fe80::/10, loopback ::1, and unspecified ::.
                let isLinkLocal = (b0 == 0xFE && (b1 & 0xC0) == 0x80)
                let isZero = withUnsafeBytes(of: sin6.sin6_addr) { raw in raw.allSatisfy { $0 == 0 } }
                let isLoopback = withUnsafeBytes(of: sin6.sin6_addr) { raw in
                    raw.prefix(15).allSatisfy { $0 == 0 } && raw[15] == 1
                }
                if !isLinkLocal && !isZero && !isLoopback {
                    var entry = byName[name] ?? (false, false)
                    entry.hasGlobalIPv6 = true
                    byName[name] = entry
                }
            }
        }

        var tunnels: [RawNetworkTunnel] = []
        for name in byName.keys.sorted() {
            guard let info = byName[name], info.hasIPv4 || info.hasGlobalIPv6 else { continue }
            tunnels.append(RawNetworkTunnel(
                interfaceName: NetworkRouteProbeLogic.sanitize(name, maxLength: 24),
                serviceName: nil,
                hasIPv4: info.hasIPv4,
                hasGlobalIPv6: info.hasGlobalIPv6,
                isPrimary: name == primaryName
            ))
        }
        return tunnels
    }

    private func readPrimaryInterfaceMeta(primaryName: String?, nowNs: UInt64) -> RawNetworkInterfaceMeta? {
        // When SystemConfiguration reports no primary routed interface, treat the link as offline
        // rather than promoting an unassociated en* interface that merely has IFF_UP|IFF_RUNNING.
        guard let primaryName, !primaryName.isEmpty else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bufferSize = size + 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        guard sysctl(&mib, u_int(mib.count), &buffer, &bufferSize, nil, 0) == 0 else { return nil }

        var matched: (name: String, header: if_msghdr2, isUp: Bool, isRunning: Bool)?
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + 4 <= bufferSize {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, offset + length <= bufferSize else { break }
                let type = bytes[offset + 3]
                if type == UInt8(RTM_IFINFO2), length >= MemoryLayout<if_msghdr2>.size + 8 {
                    let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let address = offset + MemoryLayout<if_msghdr2>.size
                    let addressLength = Int(bytes[address])
                    let nameLength = Int(bytes[address + 5])
                    let nameStart = address + 8
                    if bytes[address + 1] == UInt8(AF_LINK),
                       addressLength >= 8,
                       address + addressLength <= offset + length,
                       nameStart + nameLength <= address + addressLength,
                       let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8),
                       name == primaryName {
                        let flags = Int32(header.ifm_flags)
                        let isUp = (flags & IFF_UP) != 0
                        let isRunning = (flags & IFF_RUNNING) != 0
                        matched = (name, header, isUp, isRunning)
                        break
                    }
                }
                offset += length
            }
        }
        guard let winner = matched else { return nil }
        return RawNetworkInterfaceMeta(
            name: winner.name,
            hardwareKind: hardwareKind(for: winner.name, nowNs: nowNs),
            mtu: winner.header.ifm_data.ifi_mtu,
            baudrateBitsPerSec: winner.header.ifm_data.ifi_baudrate,
            rxBytes: winner.header.ifm_data.ifi_ibytes,
            txBytes: winner.header.ifm_data.ifi_obytes,
            rxErrors: winner.header.ifm_data.ifi_ierrors,
            txErrors: winner.header.ifm_data.ifi_oerrors,
            rxDrops: winner.header.ifm_data.ifi_iqdrops,
            isUp: winner.isUp,
            isRunning: winner.isRunning
        )
    }

    private func readRTTFeed() -> RawRTTFeedSample {
        lock.lock()
        let prevFp = rttFingerprint
        let prevSample = rttSample
        lock.unlock()

        switch HardenedFeedReader.read(directoryPath: feedsDirectoryPath, filename: Self.rttFeedFilename, previousFingerprint: prevFp) {
        case .unchanged:
            if let prevSample { return prevSample }
            return readRTTFresh()
        case .data(let data, let fp):
            let parsed: RawRTTFeedSample
            switch NetworkRouteProbeLogic.parseRTTFeed(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock()
            rttFingerprint = fp
            rttSample = parsed
            lock.unlock()
            return parsed
        case .missing:
            clearRTTCache()
            return .missing
        case .permissionDenied(let reason):
            clearRTTCache()
            return .permissionDenied(reason)
        case .tooLarge:
            clearRTTCache()
            return .invalid("RTT feed exceeds 64 KiB limit")
        case .ioError(let code):
            clearRTTCache()
            return .invalid("RTT read error (\(code))")
        }
    }

    private func clearRTTCache() {
        lock.lock()
        rttFingerprint = nil
        rttSample = nil
        lock.unlock()
    }

    private func readRTTFresh() -> RawRTTFeedSample {
        clearRTTCache()
        switch HardenedFeedReader.read(directoryPath: feedsDirectoryPath, filename: Self.rttFeedFilename, previousFingerprint: nil) {
        case .data(let data, let fp):
            let parsed: RawRTTFeedSample
            switch NetworkRouteProbeLogic.parseRTTFeed(data: data) {
            case .success(let feed): parsed = .loaded(feed)
            case .failure(let err): parsed = .invalid(err.message)
            }
            lock.lock()
            rttFingerprint = fp
            rttSample = parsed
            lock.unlock()
            return parsed
        case .unchanged, .missing:
            return .missing
        case .permissionDenied(let reason):
            return .permissionDenied(reason)
        case .tooLarge:
            return .invalid("RTT feed exceeds 64 KiB limit")
        case .ioError(let code):
            return .invalid("RTT read error (\(code))")
        }
    }
}
