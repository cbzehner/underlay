import Foundation

/// Opt-in fixed-width tabular menu-bar telemetry format backed by `TextTemplate`.
/// Every placeholder renders to a deterministic character width so adjacent macOS
/// menu-bar items never shift horizontally between ticks.
public struct MenuBarFormatSpec: Equatable, Hashable, Codable, Sendable {
    public static let maxRawLength = 160
    // Allow one extra character per placeholder for the wider count and duration fields.
    public static let maxRenderedLength = 48 + maxMetricSegments
    public static let maxMetricSegments = 6

    public static let presets: [(label: String, template: String)] = [
        ("CPU & Memory", "CPU {cpu.total:pct0} MEM {memory.usedFraction:pct0}"),
        ("CPU, Memory & Power", "{cpu.total:pct0} · {memory.usedFraction:pct0} · {power.systemWatts:watts}"),
        ("Agents & CPU", "AG {proc.agentCount:count} · CPU {cpu.total:pct0}"),
        ("AI Quota Peak", "AI {ai.maxUsedFraction:pct0}"),
    ]

    public let rawTemplate: String
    public let segments: [TemplateSegment]
    public let requiredGroups: MetricGroup
    public let fixedCharacterCount: Int

    public static func parse(_ raw: String) -> MenuBarFormatSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxRawLength else { return nil }
        let lower = trimmed.lowercased()
        if lower == "off" || lower == "none" || lower == "false" {
            return nil
        }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && $0 != "#" }) else {
            return nil
        }
        guard let template = try? TextTemplate(trimmed) else { return nil }
        var metricCount = 0
        var groups: MetricGroup = []
        var totalChars = 0
        for seg in template.segments {
            switch seg {
            case .literal(let s):
                totalChars += s.count
            case .value(let m, let fmt):
                metricCount += 1
                groups.formUnion(m.group)
                totalChars += Self.fixedWidth(for: fmt)
            }
        }
        guard metricCount >= 1, metricCount <= maxMetricSegments, totalChars <= maxRenderedLength else {
            return nil
        }
        return MenuBarFormatSpec(
            rawTemplate: trimmed,
            segments: template.segments,
            requiredGroups: groups,
            fixedCharacterCount: totalChars
        )
    }

    private init(rawTemplate: String, segments: [TemplateSegment], requiredGroups: MetricGroup, fixedCharacterCount: Int) {
        self.rawTemplate = rawTemplate
        self.segments = segments
        self.requiredGroups = requiredGroups
        self.fixedCharacterCount = fixedCharacterCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self.parse(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid MenuBarFormatSpec '\(raw)'")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawTemplate)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawTemplate)
    }

    public static func == (lhs: MenuBarFormatSpec, rhs: MenuBarFormatSpec) -> Bool {
        lhs.rawTemplate == rhs.rawTemplate
    }

    public static func fixedWidth(for format: ValueFormat) -> Int {
        switch format {
        case .pct0: return 4
        case .pct1: return 6
        case .signedPct0: return 5
        case .gib1: return 6
        case .bytes: return 6
        case .rate: return 9
        case .perSec: return 6
        case .watts: return 6
        case .signedWatts: return 7
        case .duration: return 8
        case .usd: return 7
        case .count: return 6
        case .ms: return 6
        case .mbps: return 6
        case .int: return 4
        case .float1: return 5
        case .float2: return 6
        case .uptime: return 11
        case .state, .str: return 8
        }
    }

    /// Returns a representative width-measurement string that keeps literal characters intact
    /// and fills each value placeholder with `"0"` glyphs of its exact fixed width.
    public func sampleWidthString() -> String {
        var out = ""
        out.reserveCapacity(fixedCharacterCount)
        for seg in segments {
            switch seg {
            case .literal(let text):
                out.append(text)
            case .value(_, let format):
                out.append(String(repeating: "0", count: Self.fixedWidth(for: format)))
            }
        }
        return out
    }

    /// Renders the template with every placeholder padded or clipped to its fixed width,
    /// guaranteeing `result.count == fixedCharacterCount` across every tick.
    public func renderFixedWidth(resolve: (MetricID) -> MetricValue) -> String {
        var out = ""
        out.reserveCapacity(fixedCharacterCount)
        for seg in segments {
            switch seg {
            case .literal(let text):
                out.append(text)
            case .value(let id, let format):
                let width = Self.fixedWidth(for: format)
                let raw = Self.formatSingle(value: resolve(id), format: format)
                let leftAligned = (format == .state || format == .str)
                out.append(Self.fit(raw, width: width, leftAligned: leftAligned))
            }
        }
        return out
    }

    private static func fit(_ text: String, width: Int, leftAligned: Bool) -> String {
        if text.count == width { return text }
        if text.count > width {
            guard width > 1 else { return String(text.prefix(width)) }
            return String(text.prefix(width - 1)) + "~"
        }
        let pad = String(repeating: " ", count: width - text.count)
        return leftAligned ? (text + pad) : (pad + text)
    }

    private static func formatSingle(value: MetricValue, format: ValueFormat) -> String {
        switch value {
        case .string(let s), .state(let s):
            return s
        case .unavailable:
            return "--"
        case .number(let n):
            switch format {
            case .pct0: return formatFixed(n * 100, digits: 0) + "%"
            case .pct1: return formatFixed(n * 100, digits: 1) + "%"
            case .signedPct0: return formatSignedPct0(n)
            case .gib1: return formatFixed(n / 1_073_741_824, digits: 1) + "G"
            case .bytes: return formatBytes(n)
            case .rate: return formatRate(n)
            case .perSec: return formatPerSec(n)
            case .watts: return formatWatts(n)
            case .signedWatts: return formatSignedWatts(n)
            case .duration: return formatDuration(n)
            case .usd: return formatUSD(n)
            case .count: return formatCompactCount(n)
            case .ms: return formatMilliseconds(n)
            case .mbps: return formatMbps(n)
            case .int: return formatFixed(n, digits: 0)
            case .float2: return formatFixed(n, digits: 2)
            case .uptime: return formatUptime(n)
            default: return formatFixed(n, digits: 1)
            }
        }
    }
}
