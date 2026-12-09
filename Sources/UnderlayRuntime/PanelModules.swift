import Foundation

struct PanelModulePalette {
    let accent: RGBA8
    let secondaryAccent: RGBA8?
    let ink: RGBA8
    let muted: RGBA8
    let ok: RGBA8
    let warn: RGBA8
    let crit: RGBA8
    let sky: RGBA8
    let violet: RGBA8
}

enum PanelModuleLibrary {
    static func defaultTitle(for module: PanelModule) -> String {
        switch module {
        case .agents: return "CODING AGENTS"
        case .aiQuotas: return "AI QUOTAS"
        case .devPorts: return "DEV PORTS"
        case .devPulse: return "DEV PULSE"
        case .egressAtlas: return "EGRESS ATLAS"
        case .route: return "LINK & ROUTE"
        case .cpu: return "CPU"
        case .memoryDisk: return "MEMORY & APFS"
        case .power: return "POWER & THERMAL"
        case .storageIo: return "NVME I/O"
        case .sentinel: return "SENTINEL"
        case .sleepLocks: return "SLEEP LOCKS"
        }
    }

    static func defaultStack(for module: PanelModule, compact: Bool) -> StackAxis {
        (module == .devPulse && compact) ? .h : .v
    }

    static func defaultAccentFallback(for module: PanelModule, paletteTokens: [String: RGBA8]) -> RGBA8 {
        func pick(_ keys: [String], _ hex: String) -> RGBA8 {
            for k in keys { if let c = paletteTokens[k] { return c } }
            return RGBA8(hex: hex)!
        }
        switch module {
        case .agents, .cpu, .power, .sentinel: return pick(["ok", "green", "accent"], "#4ade80ff")
        case .aiQuotas: return pick(["violet", "accent"], "#a78bfaff")
        case .devPorts, .devPulse, .egressAtlas, .route, .storageIo: return pick(["sky", "cyan", "accent"], "#38bdf8ff")
        case .memoryDisk: return pick(["slate", "accent"], "#7aa2f7ff")
        case .sleepLocks: return pick(["warn", "amber", "accent"], "#f59e0bff")
        }
    }

    static func expand(
        module: PanelModule,
        rows: Int?,
        compact: Bool,
        palette: PanelModulePalette
    ) throws -> [CompiledWidget] {
        func text(
            _ template: String,
            color: RGBA8,
            fontSize: Double,
            size: TrackSpec,
            align: TextAlign = .leading,
            role: WidgetRole = .standard
        ) throws -> CompiledWidget {
            CompiledWidget(
                kind: .text, role: role, bind: [], template: try TextTemplate(template),
                color: color, secondaryColor: nil, fontSize: fontSize, align: align,
                style: nil, columns: 12, tableColumns: nil, rows: 1,
                size: size, aspect: nil, prefix: nil, sweep: nil,
                lineWidth: 5, dash: nil, radiusScale: 0.9
            )
        }

        func table(
            bind metric: MetricID,
            defaultRows: Int,
            secondary: RGBA8,
            size: TrackSpec = .fr(1)
        ) -> CompiledWidget {
            CompiledWidget(
                kind: .table, bind: [metric], template: nil,
                color: palette.ink, secondaryColor: secondary,
                fontSize: compact ? 10.5 : 11.0, align: .leading,
                style: nil, columns: 12, tableColumns: nil, rows: rows ?? defaultRows,
                size: size, aspect: nil, prefix: nil, sweep: nil,
                lineWidth: 5, dash: nil, radiusScale: 0.9
            )
        }

        let headerSize: Double = compact ? 12.5 : 13.5
        let headerTrack: TrackSpec = compact ? .pt(18) : .pt(20)
        let subSize: Double = compact ? 9.5 : 10.0
        let subTrack: TrackSpec = compact ? .pt(13) : .pt(15)

        switch module {
        case .agents:
            return [
                try text(
                    "CODING AGENTS · {proc.agentState:state}\t{proc.agentCount:int} AGENTS · {proc.agentActiveCount:int} ACT · {proc.agentMemBytes:bytes}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                table(bind: .procAgents, defaultRows: 7, secondary: palette.secondaryAccent ?? palette.accent),
            ]

        case .aiQuotas:
            return [
                try text(
                    "AI QUOTAS · {ai.quotaState:state}\tPEAK {ai.maxUsedFraction:pct0} · {ai.todayCostUsd:usd} · {ai.todayTokens:count}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                table(bind: .aiQuotas, defaultRows: 5, secondary: palette.secondaryAccent ?? palette.accent),
            ]

        case .devPorts:
            return [
                try text(
                    "DEV PORTS · {net.listenerState:state}\t{net.listenerCount:int} PORT · {net.lanExposedCount:int} LAN · {net.listenerClients:int} CLI",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                table(bind: .netListeners, defaultRows: 7, secondary: palette.secondaryAccent ?? palette.warn),
            ]

        case .devPulse:
            if compact {
                return [
                    try text("DEV PULSE · {dev.buildState:state}", color: palette.ink, fontSize: 12, size: .pt(170)),
                    try text("BUILDS {dev.buildCount:int} · {dev.buildBusyCores:float1}c", color: palette.accent, fontSize: 11, size: .fr(0.9)),
                    try text("CONTAINERS {dev.containerRuntime:str} {dev.containerCount:int} ({dev.containerMemBytes:bytes})", color: palette.muted, fontSize: 11, size: .fr(1.5)),
                    try text("WORKTREES {dev.worktreeCount:int} · {dev.dirtyWorktreeCount:int} DIRTY", color: palette.muted, fontSize: 11, size: .fr(1.1), align: .trailing),
                ]
            }
            return [
                try text(
                    "DEV PULSE · {dev.buildState:state}\t{dev.buildCount:int} JOBS · {dev.buildBusyCores:float1}c",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                try text(
                    "CONTAINERS {dev.containerRuntime:str} {dev.containerCount:int} ({dev.containerMemBytes:bytes}) · WORKTREES {dev.worktreeCount:int} ({dev.dirtyWorktreeCount:int} DIRTY)",
                    color: palette.muted, fontSize: subSize, size: subTrack
                ),
                table(bind: .devBuilds, defaultRows: 5, secondary: palette.secondaryAccent ?? palette.warn),
            ]

        case .egressAtlas:
            return [
                try text(
                    "EGRESS ATLAS · {net.egressState:state}\t{net.egressFlowCount:int} FLOW · {net.egressEndpointCount:int} IP · {net.egressRegionCount:int} REG",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                CompiledWidget(
                    kind: .atlas, bind: [.netEgressFlows], template: nil,
                    color: palette.accent, secondaryColor: palette.secondaryAccent ?? palette.crit,
                    fontSize: 12, align: .leading, style: nil,
                    columns: 12, tableColumns: nil, rows: 1,
                    size: compact ? .fr(1.1) : .fr(1.3),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
                table(bind: .netEgressFlows, defaultRows: 6, secondary: palette.secondaryAccent ?? palette.crit),
            ]

        case .route:
            return [
                try text(
                    "{network.interface:str} {net.hardwareKind:str} · {net.linkState:state}\tVPN {net.tunnelMode:state} ({net.vpnInterface:str})",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                try text(
                    "DNS {net.dnsPrimary:str} · DN {network.rxRate:rate} · UP {network.txRate:rate} · RTT {net.rttMs:ms}",
                    color: palette.muted, fontSize: subSize, size: subTrack
                ),
                CompiledWidget(
                    kind: .dotPlot, bind: [.networkRxHistory, .networkTxHistory], template: nil,
                    color: palette.accent, secondaryColor: palette.secondaryAccent ?? palette.violet,
                    fontSize: 12, align: .leading, style: .mirror,
                    columns: 110, tableColumns: nil, rows: 32, size: .fr(1),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
            ]

        case .cpu:
            return [
                try text(
                    "CPU {cpu.total:pct0}\t{cpu.busyCores:float1} of {cpu.coreCount:int}c · LOAD {host.load1m:float2}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                CompiledWidget(
                    kind: .dotPlot, bind: [.cpuHistory], template: nil,
                    color: palette.accent, secondaryColor: palette.secondaryAccent ?? palette.warn,
                    fontSize: 12, align: .leading, style: .braille,
                    columns: 110, tableColumns: nil, rows: 36, size: .fr(1.6),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
                CompiledWidget(
                    kind: .matrix, bind: [.cpuCores], template: nil,
                    color: palette.accent, secondaryColor: palette.crit,
                    fontSize: 12, align: .leading, style: nil,
                    columns: 8, tableColumns: nil, rows: 2, size: compact ? .pt(40) : .pt(48),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
            ]

        case .memoryDisk:
            return [
                try text(
                    "MEMORY {memory.usedFraction:pct0}\t{memory.pressure:state} · SWP {memory.swapUsedBytes:gib1}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                try text(
                    "APP {memory.appBytes:gib1} · WIR {memory.wiredBytes:gib1} · CMP {memory.compressedBytes:gib1}",
                    color: palette.muted, fontSize: subSize, size: subTrack
                ),
                CompiledWidget(
                    kind: .segments, bind: [.memorySegments], template: nil,
                    color: palette.accent, secondaryColor: palette.sky,
                    fontSize: 12, align: .leading, style: nil,
                    columns: 24, tableColumns: nil, rows: 1, size: .pt(12),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
                CompiledWidget(
                    kind: .trace, bind: [.memoryHistory], template: nil,
                    color: palette.accent, secondaryColor: nil,
                    fontSize: 12, align: .leading, style: .line,
                    columns: 100, tableColumns: nil, rows: 24, size: .fr(1),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
                try text(
                    "APFS {disk.volumeName:str} {disk.usedFraction:pct0}\tFREE {disk.freeBytes:bytes} · {disk.headroomState:state}",
                    color: palette.ink, fontSize: compact ? 11.5 : 12.0, size: .pt(18)
                ),
                CompiledWidget(
                    kind: .segments, bind: [.diskSegments], template: nil,
                    color: palette.secondaryAccent ?? palette.sky, secondaryColor: palette.warn,
                    fontSize: 12, align: .leading, style: nil,
                    columns: 24, tableColumns: nil, rows: 1, size: .pt(12),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
            ]

        case .power:
            return [
                try text(
                    "POWER {power.watts:signedWatts} · {power.batteryFraction:pct0}\t{power.chargeState:state} · {power.timeRemainingSec:duration}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                try text(
                    "SYS {power.systemWatts:watts} · THERM {power.thermalState:state} · {power.sleepLockCount:int} LOCKS · {power.batteryHealth:pct0} HLTH",
                    color: palette.muted, fontSize: subSize, size: subTrack
                ),
                CompiledWidget(
                    kind: .trace, bind: [.powerWattsHistory], template: nil,
                    color: palette.accent, secondaryColor: palette.secondaryAccent ?? palette.crit,
                    fontSize: 12, align: .leading, style: .mirror,
                    columns: 110, tableColumns: nil, rows: 32, size: .fr(1),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
            ]

        case .storageIo:
            return [
                try text(
                    "NVME I/O\tRD {disk.readRate:rate} · WR {disk.writeRate:rate} · {disk.iops:perSec}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                CompiledWidget(
                    kind: .dotPlot, bind: [.diskReadHistory, .diskWriteHistory], template: nil,
                    color: palette.accent, secondaryColor: palette.secondaryAccent ?? palette.warn,
                    fontSize: 12, align: .leading, style: .mirror,
                    columns: 110, tableColumns: nil, rows: 32, size: .fr(1),
                    aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
                ),
            ]

        case .sentinel:
            return [
                try text(
                    "SENTINEL · {proc.sentinelState:state}\tWKUP {proc.wakeupsTotal:perSec} · FLAGGED {proc.runawayCount:int}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                table(bind: .procSentinel, defaultRows: 6, secondary: palette.secondaryAccent ?? palette.warn),
            ]

        case .sleepLocks:
            return [
                try text(
                    "SLEEP LOCKS · {power.sleepLockCount:int}\tTHERM {power.thermalState:state} · LPM {power.lowPowerMode:state}",
                    color: palette.ink, fontSize: headerSize, size: headerTrack, role: .header
                ),
                table(bind: .powerSleepAssertions, defaultRows: 6, secondary: palette.secondaryAccent ?? palette.warn),
            ]
        }
    }
}
