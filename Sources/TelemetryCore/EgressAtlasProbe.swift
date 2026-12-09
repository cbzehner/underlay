import Darwin
import Foundation

public enum EgressAtlasState: Int, Equatable, Codable, Sendable {
    case clear = 0, nominal = 1, anomaly = 2, partial = 3, unavailable = 4

    public var label: String {
        switch self {
        case .clear: return "Clear"
        case .nominal: return "Nominal"
        case .anomaly: return "Anomaly"
        case .partial: return "Partial"
        case .unavailable: return "Unavailable"
        }
    }
}

public enum EgressTransport: String, Equatable, Codable, Sendable {
    case tcp = "TCP"
    case udp = "UDP"
}

public enum EgressRegion: String, CaseIterable, Equatable, Codable, Sendable {
    case usWest = "US-West"
    case usEast = "US-East"
    case usCentral = "US-Cent"
    case euWest = "EU-West"
    case euCentral = "EU-Cent"
    case apEast = "AP-East"
    case apSouth = "AP-South"
    case saEast = "SA-East"
    case oceania = "Oceania"
    case africa = "Africa"
    case anycast = "Anycast"
    case other = "Other"

    /// Representative geographic coordinates (latitude, longitude) for equirectangular plotting.
    public var coordinates: (lat: Double, lon: Double) {
        switch self {
        case .usWest: return (37.4, -122.1)
        case .usEast: return (39.0, -77.5)
        case .usCentral: return (32.8, -96.8)
        case .euWest: return (53.3, -6.2)
        case .euCentral: return (50.1, 8.7)
        case .apEast: return (35.7, 139.7)
        case .apSouth: return (1.35, 103.8)
        case .saEast: return (-23.5, -46.6)
        case .oceania: return (-33.9, 151.2)
        case .africa: return (-26.2, 28.0)
        case .anycast: return (37.8, -122.4)
        case .other: return (25.0, 45.0)
        }
    }
}

public struct RawEgressFlow: Equatable, Codable, Sendable {
    public var pid: Int32
    public var processName: String
    public var remoteAddress: String
    public var isIPv6: Bool
    public var remotePort: UInt16
    public var transport: EgressTransport
    public var region: EgressRegion

    public init(
        pid: Int32, processName: String, remoteAddress: String, isIPv6: Bool = false,
        remotePort: UInt16, transport: EgressTransport = .tcp, region: EgressRegion
    ) {
        self.pid = pid; self.processName = processName; self.remoteAddress = remoteAddress
        self.isIPv6 = isIPv6; self.remotePort = remotePort; self.transport = transport; self.region = region
    }
}

public struct EgressFlowRow: Equatable, Codable, Sendable {
    public var pid: Int32
    public var processName: String
    public var remoteAddress: String
    public var isIPv6: Bool
    public var remotePort: UInt16
    public var transport: EgressTransport
    public var region: EgressRegion
    public var latitude: Double
    public var longitude: Double
    public var flowCount: Int
    public var isAnomalous: Bool

    public init(
        pid: Int32, processName: String, remoteAddress: String, isIPv6: Bool = false,
        remotePort: UInt16, transport: EgressTransport = .tcp, region: EgressRegion,
        latitude: Double, longitude: Double, flowCount: Int = 1, isAnomalous: Bool = false
    ) {
        self.pid = pid; self.processName = processName; self.remoteAddress = remoteAddress
        self.isIPv6 = isIPv6; self.remotePort = remotePort; self.transport = transport
        self.region = region; self.latitude = latitude; self.longitude = longitude
        self.flowCount = flowCount; self.isAnomalous = isAnomalous
    }
}

public struct EgressRegionSummary: Equatable, Codable, Sendable {
    public var region: EgressRegion
    public var latitude: Double
    public var longitude: Double
    public var flowCount: Int
    public var anomalyCount: Int

    public init(region: EgressRegion, latitude: Double, longitude: Double, flowCount: Int, anomalyCount: Int) {
        self.region = region; self.latitude = latitude; self.longitude = longitude
        self.flowCount = flowCount; self.anomalyCount = anomalyCount
    }
}

public struct EgressAtlasSnapshot: Equatable, Codable, Sendable {
    public var flows: [EgressFlowRow]
    public var regions: [EgressRegionSummary]
    public var totalFlowCount: Int
    public var uniqueEndpointCount: Int
    public var regionCount: Int
    public var anomalyCount: Int
    public var state: EgressAtlasState
    public var truncated: Bool
    public var status: DomainStatus

    public init(
        flows: [EgressFlowRow] = [],
        regions: [EgressRegionSummary] = [],
        totalFlowCount: Int = 0,
        uniqueEndpointCount: Int = 0,
        regionCount: Int = 0,
        anomalyCount: Int = 0,
        state: EgressAtlasState = .unavailable,
        truncated: Bool = false,
        status: DomainStatus = DomainStatus(freshness: .unavailable)
    ) {
        self.flows = flows
        self.regions = regions
        self.totalFlowCount = totalFlowCount
        self.uniqueEndpointCount = uniqueEndpointCount
        self.regionCount = regionCount
        self.anomalyCount = anomalyCount
        self.state = state
        self.truncated = truncated
        self.status = status
    }
}

/// Offline, zero-TCC, zero-DNS IPv4/IPv6 egress classifier and coarse GeoIP lookup.
public enum EgressAtlasProbeLogic {
    /// Standard outbound TCP ports considered routine for interactive macOS / developer workloads.
    public static let standardTCPPorts: Set<UInt16> = [
        22, 53, 80, 143, 443, 465, 587, 853, 993, 995, 5222, 5223, 5228, 5432, 6379, 6443, 8080, 8443, 9418,
    ]
    /// Standard low-numbered (<1024) outbound UDP ports considered routine.
    /// High-numbered (>=1024) UDP ports (STUN/TURN/WireGuard/Tailscale/WebRTC) are not flagged.
    public static let standardLowUDPPorts: Set<UInt16> = [
        53, 123, 443, 500,
    ]

    public static func isUnusualPort(port: UInt16, transport: EgressTransport) -> Bool {
        guard port > 0 else { return false }
        switch transport {
        case .tcp:
            return !standardTCPPorts.contains(port)
        case .udp:
            return port < 1024 && !standardLowUDPPorts.contains(port)
        }
    }

    /// Returns true if an IPv4 address (host byte order) is globally routable public egress.
    /// Excludes unspecified, loopback, RFC 1918, CGNAT (100.64/10), link-local, documentation, multicast, and reserved blocks.
    public static func isPublicIPv4(_ hostOrder: UInt32) -> Bool {
        let b0 = (hostOrder >> 24) & 0xFF
        let b1 = (hostOrder >> 16) & 0xFF
        let b2 = (hostOrder >> 8) & 0xFF
        if b0 == 0 || b0 == 10 || b0 == 127 { return false }
        if b0 == 100 && (b1 & 0xC0) == 64 { return false }      // 100.64.0.0/10 CGNAT / Tailscale
        if b0 == 169 && b1 == 254 { return false }              // 169.254.0.0/16 link-local
        if b0 == 172 && (b1 >= 16 && b1 <= 31) { return false } // 172.16.0.0/12 RFC1918
        if b0 == 192 && b1 == 0 && b2 == 0 { return false }     // 192.0.0.0/24 IETF protocol
        if b0 == 192 && b1 == 0 && b2 == 2 { return false }     // 192.0.2.0/24 TEST-NET-1
        if b0 == 192 && b1 == 168 { return false }              // 192.168.0.0/16 RFC1918
        if b0 == 198 && (b1 == 18 || b1 == 19) { return false } // 198.18.0.0/15 benchmarking
        if b0 == 198 && b1 == 51 && b2 == 100 { return false }  // 198.51.100.0/24 TEST-NET-2
        if b0 == 203 && b1 == 0 && b2 == 113 { return false }   // 203.0.113.0/24 TEST-NET-3
        if b0 >= 224 { return false }                           // Multicast & reserved
        return true
    }

    public static func classifyPublicIPv4(_ addr: in_addr) -> (address: String, region: EgressRegion)? {
        let host = UInt32(bigEndian: addr.s_addr)
        guard isPublicIPv4(host) else { return nil }
        let b0 = (host >> 24) & 0xFF
        let b1 = (host >> 16) & 0xFF
        let b2 = (host >> 8) & 0xFF
        let b3 = host & 0xFF
        return ("\(b0).\(b1).\(b2).\(b3)", lookupIPv4Region(host))
    }

    public static func classifyPublicIPv6(_ addr: in6_addr) -> (address: String, isIPv6: Bool, region: EgressRegion)? {
        let bytes = withUnsafeBytes(of: addr) { Array($0) }
        guard bytes.count == 16 else { return nil }
        // Unspecified :: or loopback ::1
        if bytes.prefix(15).allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) {
            return nil
        }
        // IPv4-mapped ::ffff:a.b.c.d or NAT64 well-known prefix 64:ff9b::/96 -> delegate to IPv4 classifier
        let isMappedV4 = bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
        let isNAT64 = bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B && bytes[4..<12].allSatisfy({ $0 == 0 })
        if isMappedV4 || isNAT64 {
            let host = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            guard isPublicIPv4(host) else { return nil }
            let str = "\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"
            return (str, false, lookupIPv4Region(host))
        }
        // Only global unicast (2000::/3 -> first byte 0x20..0x3F); excludes ULA fc00::/7, link-local fe80::/10, multicast ff00::/8
        guard (bytes[0] & 0xE0) == 0x20 else { return nil }
        // Exclude 2001:db8::/32 documentation
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return nil }

        var copy = addr
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &copy, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        let formatted = SocketProbeLogic.sanitize(String(cString: buf), maxLength: 48)
        return (formatted, true, lookupIPv6Region(bytes))
    }

    // MARK: - Compact Offline CIDR GeoIP Table (Zero disk I/O, zero DNS)

    private struct IPv4Prefix {
        let start: UInt32
        let end: UInt32
        let region: EgressRegion

        init(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32, _ prefixLen: UInt32, _ region: EgressRegion) {
            let base = (a << 24) | (b << 16) | (c << 8) | d
            let mask: UInt32 = prefixLen == 0 ? 0 : (~UInt32(0) << (32 - prefixLen))
            self.start = base & mask
            self.end = self.start | ~mask
            self.region = region
        }
    }

    /// Sorted, non-overlapping high-signal cloud/CDN/provider IPv4 prefixes checked before RIR /8 fallback.
    private static let specificIPv4Prefixes: [IPv4Prefix] = [
        IPv4Prefix(1, 0, 0, 0, 24, .anycast),        // Cloudflare DNS
        IPv4Prefix(1, 1, 1, 0, 24, .anycast),        // Cloudflare DNS
        IPv4Prefix(3, 0, 0, 0, 15, .apSouth),        // AWS ap-southeast-1
        IPv4Prefix(3, 64, 0, 0, 12, .euCentral),     // AWS eu-central-1
        IPv4Prefix(3, 80, 0, 0, 12, .usEast),        // AWS us-east-1
        IPv4Prefix(3, 208, 0, 0, 12, .usEast),       // AWS us-east-1
        IPv4Prefix(8, 8, 4, 0, 24, .anycast),        // Google DNS
        IPv4Prefix(8, 8, 8, 0, 24, .anycast),        // Google DNS
        IPv4Prefix(9, 9, 9, 0, 24, .anycast),        // Quad9 DNS
        IPv4Prefix(13, 32, 0, 0, 15, .anycast),      // AWS CloudFront
        IPv4Prefix(13, 52, 0, 0, 14, .usWest),       // AWS us-west-1/2
        IPv4Prefix(13, 56, 0, 0, 14, .usWest),       // AWS us-west-1
        IPv4Prefix(13, 64, 0, 0, 11, .usEast),       // Azure
        IPv4Prefix(13, 107, 0, 0, 16, .anycast),     // Microsoft Edge
        IPv4Prefix(13, 224, 0, 0, 14, .anycast),     // AWS CloudFront
        IPv4Prefix(17, 0, 0, 0, 8, .usWest),         // Apple Inc.
        IPv4Prefix(18, 130, 0, 0, 15, .euWest),      // AWS eu-west-2
        IPv4Prefix(18, 184, 0, 0, 15, .euCentral),   // AWS eu-central-1
        IPv4Prefix(18, 204, 0, 0, 14, .usEast),      // AWS us-east-1
        IPv4Prefix(18, 232, 0, 0, 14, .usEast),      // AWS us-east-1
        IPv4Prefix(20, 0, 0, 0, 10, .usEast),        // Microsoft Azure
        IPv4Prefix(23, 0, 0, 0, 12, .anycast),       // Akamai Edge
        IPv4Prefix(23, 32, 0, 0, 11, .anycast),      // Akamai Edge
        IPv4Prefix(23, 192, 0, 0, 11, .anycast),     // Akamai Edge
        IPv4Prefix(34, 64, 0, 0, 10, .usCentral),    // Google Cloud
        IPv4Prefix(34, 128, 0, 0, 10, .usWest),      // Google Cloud
        IPv4Prefix(34, 192, 0, 0, 10, .usEast),      // AWS us-east-1
        IPv4Prefix(35, 160, 0, 0, 13, .usWest),      // AWS us-west-2
        IPv4Prefix(35, 184, 0, 0, 13, .usCentral),   // Google Cloud
        IPv4Prefix(35, 192, 0, 0, 12, .usCentral),   // Google Cloud
        IPv4Prefix(35, 224, 0, 0, 12, .usCentral),   // Google Cloud
        IPv4Prefix(44, 192, 0, 0, 11, .usEast),      // AWS us-east-1
        IPv4Prefix(44, 224, 0, 0, 11, .usWest),      // AWS us-west-2
        IPv4Prefix(51, 36, 0, 0, 14, .euCentral),    // OVH Europe
        IPv4Prefix(52, 0, 0, 0, 11, .usEast),        // AWS us-east
        IPv4Prefix(52, 32, 0, 0, 13, .usWest),       // AWS us-west-2
        IPv4Prefix(52, 40, 0, 0, 13, .usWest),       // AWS us-west-2
        IPv4Prefix(52, 48, 0, 0, 14, .euWest),       // AWS eu-west-1
        IPv4Prefix(52, 84, 0, 0, 14, .anycast),      // AWS CloudFront
        IPv4Prefix(52, 192, 0, 0, 14, .apEast),      // AWS ap-northeast-1
        IPv4Prefix(54, 64, 0, 0, 14, .apEast),       // AWS ap-northeast-1
        IPv4Prefix(54, 68, 0, 0, 14, .usWest),       // AWS us-west-2
        IPv4Prefix(54, 72, 0, 0, 13, .euWest),       // AWS eu-west-1
        IPv4Prefix(54, 80, 0, 0, 12, .usEast),       // AWS us-east-1
        IPv4Prefix(54, 144, 0, 0, 12, .usEast),      // AWS us-east-1
        IPv4Prefix(54, 184, 0, 0, 13, .usWest),      // AWS us-west-2
        IPv4Prefix(54, 208, 0, 0, 13, .usEast),      // AWS us-east-1
        IPv4Prefix(54, 230, 0, 0, 16, .anycast),     // AWS CloudFront
        IPv4Prefix(64, 233, 160, 0, 19, .usWest),    // Google
        IPv4Prefix(66, 249, 64, 0, 19, .usWest),     // Google
        IPv4Prefix(74, 125, 0, 0, 16, .usWest),      // Google
        IPv4Prefix(76, 76, 21, 0, 24, .anycast),     // Vercel Edge
        IPv4Prefix(99, 84, 0, 0, 16, .anycast),      // AWS CloudFront
        IPv4Prefix(104, 16, 0, 0, 12, .anycast),     // Cloudflare
        IPv4Prefix(108, 177, 0, 0, 17, .usWest),     // Google
        IPv4Prefix(136, 144, 0, 0, 16, .usWest),     // Equinix/Cloud
        IPv4Prefix(138, 197, 0, 0, 16, .usEast),     // DigitalOcean
        IPv4Prefix(140, 82, 112, 0, 20, .usEast),    // GitHub
        IPv4Prefix(142, 250, 0, 0, 15, .usWest),     // Google
        IPv4Prefix(143, 204, 0, 0, 16, .anycast),    // AWS CloudFront
        IPv4Prefix(151, 101, 0, 0, 16, .anycast),    // Fastly CDN
        IPv4Prefix(157, 240, 0, 0, 16, .usWest),     // Meta
        IPv4Prefix(160, 79, 104, 0, 21, .usEast),    // Anthropic API
        IPv4Prefix(162, 158, 0, 0, 15, .anycast),    // Cloudflare
        IPv4Prefix(172, 64, 0, 0, 13, .anycast),     // Cloudflare
        IPv4Prefix(172, 217, 0, 0, 16, .usWest),     // Google
        IPv4Prefix(172, 253, 0, 0, 16, .usWest),     // Google
        IPv4Prefix(185, 199, 108, 0, 22, .anycast),  // GitHub Pages / Fastly
        IPv4Prefix(188, 114, 96, 0, 20, .anycast),   // Cloudflare
        IPv4Prefix(192, 30, 252, 0, 22, .usEast),    // GitHub
        IPv4Prefix(199, 232, 0, 0, 16, .anycast),    // Fastly CDN
        IPv4Prefix(208, 67, 220, 0, 22, .anycast),   // OpenDNS
        IPv4Prefix(216, 58, 192, 0, 19, .usWest),    // Google
        IPv4Prefix(216, 239, 32, 0, 19, .usWest),    // Google
    ]

    public static var isPrefixTableSortedAndDisjoint: Bool {
        guard !specificIPv4Prefixes.isEmpty else { return false }
        for i in 0..<specificIPv4Prefixes.count {
            let cur = specificIPv4Prefixes[i]
            if cur.start > cur.end { return false }
            if i > 0 && specificIPv4Prefixes[i - 1].end >= cur.start { return false }
        }
        return true
    }

    public static func lookupIPv4Region(_ hostOrder: UInt32) -> EgressRegion {
        // Tier 1: O(log N) binary search over curated cloud/CDN prefixes
        var lo = 0
        var hi = specificIPv4Prefixes.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let entry = specificIPv4Prefixes[mid]
            if hostOrder < entry.start {
                hi = mid - 1
            } else if hostOrder > entry.end {
                lo = mid + 1
            } else {
                return entry.region
            }
        }
        // Tier 2: Coarse IANA RIR /8 allocation fallback
        let firstOctet = Int((hostOrder >> 24) & 0xFF)
        switch firstOctet {
        // APNIC (Asia-Pacific / Oceania)
        case 1, 14, 27, 36, 39, 42, 43, 49, 58, 59, 60, 61, 101, 103, 106,
             110...126, 133, 150, 153, 163, 175, 180, 182, 183, 202, 203,
             210, 211, 218...223:
            return (firstOctet == 1 || firstOctet == 101 || firstOctet == 203) ? .oceania : .apEast
        // RIPE NCC (Europe / Middle East)
        case 2, 5, 31, 37, 46, 51, 57, 62, 77...95, 109, 141, 145, 151, 176,
             178, 185, 188, 193, 194, 195, 212, 213, 217:
            return (firstOctet == 2 || firstOctet == 51 || firstOctet == 80 || firstOctet == 81 || firstOctet == 82 || firstOctet == 86 || firstOctet == 90)
                ? .euWest : .euCentral
        // LACNIC (Latin America & Caribbean)
        case 177, 179, 181, 186, 187, 189, 190, 191, 200, 201:
            return .saEast
        // AFRINIC (Africa)
        case 41, 102, 105, 154, 196, 197:
            return .africa
        // ARIN / North America legacy & regional allocations
        case 3, 4, 6...9, 11...13, 15...26, 28...30, 32...35, 38, 40, 44, 45,
             47, 48, 50, 52...56, 63...76, 96...100, 104, 107, 108, 128...132,
             134...140, 142...144, 146...149, 152, 155...162, 164...174, 184,
             192, 198, 199, 204...209, 214...216:
            return (firstOctet == 64 || firstOctet == 66 || firstOctet == 74 || firstOctet == 104 || firstOctet == 142 || firstOctet == 172 || firstOctet == 216)
                ? .usWest : .usEast
        default:
            return .other
        }
    }

    public static func lookupIPv6Region(_ bytes: [UInt8]) -> EgressRegion {
        guard bytes.count == 16 else { return .other }
        let p0 = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let p1 = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
        // Well-known cloud / CDN / provider IPv6 prefixes
        if p0 == 0x2606 && p1 == 0x4700 { return .anycast }           // Cloudflare 2606:4700::/32
        if p0 == 0x2A04 && (p1 & 0xFFF8) == 0x4E40 { return .anycast } // Fastly 2a04:4e40::/29
        if p0 == 0x2001 && p1 == 0x4860 { return .usWest }            // Google 2001:4860::/32
        if p0 == 0x2607 && p1 == 0xF8B0 { return .usWest }            // Google 2607:f8b0::/32
        if p0 == 0x2A00 && p1 == 0x1450 { return .euCentral }         // Google EU 2a00:1450::/32
        if p0 == 0x2A03 && p1 == 0x2880 { return .euWest }            // Meta EU 2a03:2880::/32
        if p0 == 0x2620 && p1 == 0x0149 { return .usWest }            // Apple 2620:149::/32
        if p0 == 0x2600 && (p1 & 0xFF00) == 0x1F00 { return .usEast } // AWS 2600:1f00::/24
        if p0 == 0x2A05 && p1 == 0xD014 { return .euCentral }         // AWS EU 2a05:d014::/32
        // IANA RIR /12 blocks
        switch p0 & 0xFFF0 {
        case 0x2400: return .apEast     // APNIC 2400::/12
        case 0x2600, 0x2610, 0x2620, 0x2630: return .usEast // ARIN 2600::/12..2630::/12
        case 0x2800: return .saEast     // LACNIC 2800::/12
        case 0x2A00, 0x2A10: return .euCentral // RIPE NCC 2a00::/12
        case 0x2C00: return .africa     // AFRINIC 2c00::/12
        default:
            if p0 == 0x2001 {
                if p1 >= 0x0200 && p1 <= 0x03FF { return .apEast }
                if p1 >= 0x0400 && p1 <= 0x05FF { return .usEast }
                if p1 >= 0x0600 && p1 <= 0x0BFF { return .euCentral }
                if p1 >= 0x1200 && p1 <= 0x13FF { return .saEast }
                if p1 >= 0x4200 && p1 <= 0x43FF { return .africa }
            }
            return .other
        }
    }

    public static func buildSnapshot(
        raw: RawSocketScan?,
        displayLimit: Int = 16,
        monotonicNs: UInt64
    ) -> EgressAtlasSnapshot {
        guard let raw else {
            return EgressAtlasSnapshot(
                state: .unavailable,
                status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
            )
        }

        // Deduplicate active flows by (sanitized processName, remoteAddress, remotePort, transport)
        struct FlowKey: Hashable {
            let processName: String
            let remoteAddress: String
            let remotePort: UInt16
            let transport: EgressTransport
        }
        struct Accum {
            var pid: Int32
            var isIPv6: Bool
            var region: EgressRegion
            var count: Int
        }

        var grouped: [FlowKey: Accum] = [:]
        var uniqueIPs = Set<String>()
        var uniqueRegions = Set<EgressRegion>()
        var totalFlows = 0

        for item in raw.egressFlows where item.remotePort > 0 && !item.remoteAddress.isEmpty {
            let cleanName = SocketProbeLogic.sanitize(item.processName.isEmpty ? String(item.pid) : item.processName, maxLength: 28)
            let cleanAddr = SocketProbeLogic.sanitize(item.remoteAddress, maxLength: 48)
            let key = FlowKey(processName: cleanName, remoteAddress: cleanAddr, remotePort: item.remotePort, transport: item.transport)
            if var prev = grouped[key] {
                prev.count += 1
                prev.pid = min(prev.pid, item.pid)
                grouped[key] = prev
            } else {
                grouped[key] = Accum(pid: item.pid, isIPv6: item.isIPv6, region: item.region, count: 1)
            }
            uniqueIPs.insert(cleanAddr)
            uniqueRegions.insert(item.region)
            totalFlows += 1
        }

        var rows: [EgressFlowRow] = grouped.map { key, val in
            let coords = val.region.coordinates
            let unusual = isUnusualPort(port: key.remotePort, transport: key.transport)
            return EgressFlowRow(
                pid: val.pid,
                processName: key.processName,
                remoteAddress: key.remoteAddress,
                isIPv6: val.isIPv6,
                remotePort: key.remotePort,
                transport: key.transport,
                region: val.region,
                latitude: coords.lat,
                longitude: coords.lon,
                flowCount: val.count,
                isAnomalous: unusual
            )
        }

        rows.sort { a, b in
            if a.isAnomalous != b.isAnomalous { return a.isAnomalous }
            if a.flowCount != b.flowCount { return a.flowCount > b.flowCount }
            if a.processName != b.processName { return a.processName.localizedCaseInsensitiveCompare(b.processName) == .orderedAscending }
            if a.remoteAddress != b.remoteAddress { return a.remoteAddress < b.remoteAddress }
            if a.remotePort != b.remotePort { return a.remotePort < b.remotePort }
            return a.transport.rawValue < b.transport.rawValue
        }

        let anomalyCount = rows.filter(\.isAnomalous).count
        // Pre-aggregate per-region summaries over ALL active flows before slicing to displayLimit,
        // so the atlas map always renders every region counted in regionCount.
        var regionAccum: [EgressRegion: (flows: Int, anomalies: Int)] = [:]
        for row in rows {
            var entry = regionAccum[row.region] ?? (0, 0)
            entry.flows += row.flowCount
            if row.isAnomalous { entry.anomalies += 1 }
            regionAccum[row.region] = entry
        }
        let regionSummaries: [EgressRegionSummary] = regionAccum.map { reg, stats in
            let coords = reg.coordinates
            return EgressRegionSummary(
                region: reg, latitude: coords.lat, longitude: coords.lon,
                flowCount: stats.flows, anomalyCount: stats.anomalies
            )
        }.sorted { $0.region.rawValue < $1.region.rawValue }

        let state: EgressAtlasState
        if anomalyCount > 0 {
            state = .anomaly
        } else if raw.truncated {
            state = .partial
        } else if !rows.isEmpty {
            state = .nominal
        } else {
            state = .clear
        }

        return EgressAtlasSnapshot(
            flows: Array(rows.prefix(max(0, displayLimit))),
            regions: regionSummaries,
            totalFlowCount: totalFlows,
            uniqueEndpointCount: uniqueIPs.count,
            regionCount: uniqueRegions.count,
            anomalyCount: anomalyCount,
            state: state,
            truncated: raw.truncated,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: monotonicNs)
        )
    }
}
