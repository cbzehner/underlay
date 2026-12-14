import Foundation

public enum BuiltInPacks {
    public struct Source: Equatable, Sendable {
        public var id: String
        public var name: String
        public var description: String
        public var json5: String
    }

    public static let defaultID = "workstation"

    public static func source(id: String) -> Source? {
        all.first { $0.id == id }
    }

    public static let all: [Source] = [
        Source(
            id: "workstation",
            name: "Workstation",
            description: "Dev & AI cockpit: coding agents, auto-collapsing AI quotas, dev ports, egress atlas, link, CPU, memory & APFS, sentinel, and build pulse",
            json5: """
            {
              // Workstation: 3-column Dev & AI cockpit built from composable telemetry modules
              schemaVersion: 1,
              id: 'workstation',
              name: 'Workstation',
              description: 'Dev & AI cockpit: coding agents, auto-collapsing AI quotas, dev ports, egress atlas, link, CPU, memory & APFS, sentinel, and build pulse',
              tokens: {
                bg: '#0b0d12cc',
                stripBg: '#0b0d12dc',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                ok: '#4ade80ff',
                sky: '#38bdf8ff',
                violet: '#a78bfaff',
                slate: '#7aa2f7ff',
                warn: '#f59e0bff',
                crit: '#fb7185ff',
                hairline: '#ffffff20',
              },
              panels: {
                agents: { module: 'agents', rows: 7, accent: '$ok' },
                aiQuotas: { module: 'aiQuotas', rows: 9, accent: '$violet', collapseWhenUnavailable: 'ai.quotaState' },
                devPorts: { module: 'devPorts', rows: 6, accent: '$sky' },
                egressAtlas: { module: 'egressAtlas', rows: 4, accent: '$sky' },
                route: { module: 'route', accent: '$sky', secondaryAccent: '$violet' },
                cpu: { module: 'cpu', compact: true, accent: '$ok' },
                memDisk: { module: 'memoryDisk', compact: true, accent: '$slate', secondaryAccent: '$sky' },
                sentinel: { module: 'sentinel', rows: 5, accent: '$ok' },
                devPulse: { module: 'devPulse', rows: 3, accent: '$sky' },
                strip: {
                  scrim: '$stripBg', border: '$hairline', accent: '$ok',
                  inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ok', fontSize: 12, size: '74pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$slate', fontSize: 12, size: '74pt' },
                    { kind: 'text', text: 'AGENTS {proc.agentCount:int} · {proc.agentState:state}', color: '$ok', fontSize: 11.5, size: '168pt' },
                    { kind: 'text', text: 'AI {ai.maxUsedFraction:pct0}', color: '$violet', fontSize: 11.5, size: '68pt' },
                    { kind: 'text', text: 'PORTS {net.listenerCount:int} · {net.egressRegionCount:int} REG', color: '$sky', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1.1fr', '1.0fr', '1.0fr'], rows: ['0.84fr', '0.17fr', '0.95fr', '1.04fr'],
                    cells: [
                      { panel: 'agents', cell: [0, 0, 1, 2] },
                      { panel: 'aiQuotas', cell: [0, 2, 1, 1] },
                      { panel: 'devPorts', cell: [0, 3, 1, 1] },
                      { panel: 'devPulse', cell: [1, 0, 1, 1] },
                      { panel: 'route', cell: [1, 1, 1, 2] },
                      { panel: 'egressAtlas', cell: [1, 3, 1, 1] },
                      { panel: 'cpu', cell: [2, 0, 1, 2] },
                      { panel: 'memDisk', cell: [2, 2, 1, 1] },
                      { panel: 'sentinel', cell: [2, 3, 1, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1fr', '1fr'], rows: ['0.9fr', '1fr', '1fr', '1fr', '1fr'],
                    cells: [
                      { panel: 'agents', cell: [0, 0, 2, 1] },
                      { panel: 'aiQuotas', cell: [0, 1, 1, 1] },
                      { panel: 'devPulse', cell: [1, 1, 1, 1] },
                      { panel: 'devPorts', cell: [0, 2, 1, 1] },
                      { panel: 'sentinel', cell: [1, 2, 1, 1] },
                      { panel: 'cpu', cell: [0, 3, 1, 1] },
                      { panel: 'memDisk', cell: [1, 3, 1, 1] },
                      { panel: 'route', cell: [0, 4, 1, 1] },
                      { panel: 'egressAtlas', cell: [1, 4, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 640, height: 62,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'strip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'agents', metric: 'proc.agentState', op: 'eq', value: 'stalled', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'agents', metric: 'proc.agentState', op: 'eq', value: 'approval', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'agents', metric: 'proc.agentState', op: 'eq', value: 'error', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'aiQuotas', metric: 'ai.quotaState', op: 'eq', value: 'hot', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'aiQuotas', metric: 'ai.quotaState', op: 'eq', value: 'critical', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'devPorts', metric: 'net.listenerState', op: 'eq', value: 'exposed', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'egressAtlas', metric: 'net.egressState', op: 'eq', value: 'anomaly', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'route', metric: 'net.linkState', op: 'eq', value: 'degraded', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'route', metric: 'net.linkState', op: 'eq', value: 'offline', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'cpu', metric: 'cpu.total', op: 'gt', value: 0.80, clearValue: 0.70, set: { border: '$crit', accent: '$crit' } },
                { scope: 'memDisk', metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$crit', accent: '$crit' } },
                { scope: 'memDisk', metric: 'disk.headroomState', op: 'eq', value: 'critical', holdTicks: 0, set: { border: '$crit', accent: '$crit' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'wakeups', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'runaway', holdTicks: 0, set: { border: '$crit', accent: '$crit' } },
                { scope: 'devPulse', metric: 'dev.buildState', op: 'eq', value: 'hot', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
              ],
            }
            """
        ),
        Source(
            id: "netwatch",
            name: "NetWatch",
            description: "Network & security view: full-height Egress Geo Atlas, Link/VPN/DNS route telemetry, Local Dev Ports, and Runaway Sentinel",
            json5: """
            {
              // NetWatch: full-height Egress Geo Atlas + Link/VPN/DNS + Dev Ports + Sentinel
              schemaVersion: 1,
              id: 'netwatch',
              name: 'NetWatch',
              description: 'Network & security view: full-height Egress Geo Atlas, Link/VPN/DNS route telemetry, Local Dev Ports, and Runaway Sentinel',
              tokens: {
                bg: '#0b0d12cc',
                stripBg: '#0b0d12dc',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                ok: '#4ade80ff',
                sky: '#38bdf8ff',
                violet: '#a78bfaff',
                slate: '#7aa2f7ff',
                warn: '#f59e0bff',
                crit: '#fb7185ff',
                hairline: '#ffffff20',
              },
              panels: {
                egressAtlas: { module: 'egressAtlas', rows: 12, accent: '$sky' },
                route: { module: 'route', accent: '$sky', secondaryAccent: '$violet' },
                devPorts: { module: 'devPorts', rows: 8, accent: '$sky' },
                sentinel: { module: 'sentinel', rows: 6, accent: '$ok' },
                strip: {
                  scrim: '$stripBg', border: '$hairline', accent: '$sky',
                  inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'EGRESS {net.egressState:state}', color: '$sky', fontSize: 12, size: '124pt' },
                    { kind: 'text', text: '{net.egressFlowCount:int} FLOW · {net.egressRegionCount:int} REG', color: '$ink', fontSize: 11.5, size: '142pt' },
                    { kind: 'text', text: 'PORTS {net.listenerCount:int} ({net.lanExposedCount:int} LAN)', color: '$warn', fontSize: 11.5, size: '132pt' },
                    { kind: 'text', text: 'DN {network.rxRate:rate} UP {network.txRate:rate}', color: '$muted', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1.35fr', '1fr'], rows: ['0.95fr', '1.1fr', '0.9fr'],
                    cells: [
                      { panel: 'egressAtlas', cell: [0, 0, 1, 3] },
                      { panel: 'route', cell: [1, 0, 1, 1] },
                      { panel: 'devPorts', cell: [1, 1, 1, 1] },
                      { panel: 'sentinel', cell: [1, 2, 1, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1fr'], rows: ['1.6fr', '0.85fr', '1fr', '0.85fr'],
                    cells: [
                      { panel: 'egressAtlas', cell: [0, 0, 1, 1] },
                      { panel: 'route', cell: [0, 1, 1, 1] },
                      { panel: 'devPorts', cell: [0, 2, 1, 1] },
                      { panel: 'sentinel', cell: [0, 3, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 600, height: 62,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'strip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'egressAtlas', metric: 'net.egressState', op: 'eq', value: 'anomaly', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'route', metric: 'net.linkState', op: 'eq', value: 'degraded', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'route', metric: 'net.linkState', op: 'eq', value: 'offline', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'devPorts', metric: 'net.listenerState', op: 'eq', value: 'exposed', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'wakeups', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'runaway', holdTicks: 0, set: { border: '$crit', accent: '$crit' } },
              ],
            }
            """
        ),
        Source(
            id: "vitals",
            name: "System Vitals",
            description: "Hardware & energy view: CPU + cores, Memory & APFS space, signed Watts & thermal, NVMe I/O, Runaway Sentinel, and Sleep Locks",
            json5: """
            {
              // System Vitals: hardware, energy, storage & safety cockpit
              schemaVersion: 1,
              id: 'vitals',
              name: 'System Vitals',
              description: 'Hardware & energy view: CPU + cores, Memory & APFS space, signed Watts & thermal, NVMe I/O, Runaway Sentinel, and Sleep Locks',
              tokens: {
                bg: '#0b0d12cc',
                stripBg: '#0b0d12dc',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                ok: '#4ade80ff',
                sky: '#38bdf8ff',
                violet: '#a78bfaff',
                slate: '#7aa2f7ff',
                warn: '#f59e0bff',
                crit: '#fb7185ff',
                hairline: '#ffffff20',
              },
              panels: {
                cpu: { module: 'cpu', accent: '$ok' },
                memDisk: { module: 'memoryDisk', accent: '$slate', secondaryAccent: '$sky' },
                power: { module: 'power', accent: '$ok', secondaryAccent: '$crit' },
                storageIo: { module: 'storageIo', accent: '$sky', secondaryAccent: '$warn' },
                sentinel: { module: 'sentinel', rows: 7, accent: '$ok' },
                sleepLocks: { module: 'sleepLocks', rows: 6, accent: '$warn' },
                strip: {
                  scrim: '$stripBg', border: '$hairline', accent: '$ok',
                  inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ok', fontSize: 12, size: '74pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$slate', fontSize: 12, size: '74pt' },
                    { kind: 'text', text: 'PWR {power.watts:signedWatts} {power.batteryFraction:pct0}', color: '$ok', fontSize: 11.5, size: '140pt' },
                    { kind: 'text', text: 'FREE {disk.freeBytes:bytes} · RD {disk.readRate:rate}', color: '$sky', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1.1fr', '1fr'], rows: ['1fr', '0.92fr', '1.05fr'],
                    cells: [
                      { panel: 'cpu', cell: [0, 0, 1, 1] },
                      { panel: 'memDisk', cell: [1, 0, 1, 1] },
                      { panel: 'power', cell: [0, 1, 1, 1] },
                      { panel: 'storageIo', cell: [1, 1, 1, 1] },
                      { panel: 'sentinel', cell: [0, 2, 1, 1] },
                      { panel: 'sleepLocks', cell: [1, 2, 1, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1fr'], rows: ['1fr', '0.95fr', '0.9fr', '0.85fr', '1fr', '0.85fr'],
                    cells: [
                      { panel: 'cpu', cell: [0, 0, 1, 1] },
                      { panel: 'memDisk', cell: [0, 1, 1, 1] },
                      { panel: 'power', cell: [0, 2, 1, 1] },
                      { panel: 'storageIo', cell: [0, 3, 1, 1] },
                      { panel: 'sentinel', cell: [0, 4, 1, 1] },
                      { panel: 'sleepLocks', cell: [0, 5, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 600, height: 62,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'strip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'cpu', metric: 'cpu.total', op: 'gt', value: 0.80, clearValue: 0.70, set: { border: '$crit', accent: '$crit' } },
                { scope: 'memDisk', metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$crit', accent: '$crit' } },
                { scope: 'memDisk', metric: 'disk.headroomState', op: 'eq', value: 'low', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'memDisk', metric: 'disk.headroomState', op: 'eq', value: 'critical', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'power', metric: 'power.thermalState', op: 'eq', value: 'serious', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'power', metric: 'power.thermalState', op: 'eq', value: 'critical', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'wakeups', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'runaway', holdTicks: 0, set: { border: '$crit', accent: '$crit' } },
                { scope: 'sleepLocks', metric: 'power.sleepLockCount', op: 'gt', value: 0, holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
              ],
            }
            """
        ),
        Source(
            id: "overview",
            name: "Overview",
            description: "Minimalist 4-panel desktop essentials: CPU + cores, Memory & APFS, Link & Network I/O, and Runaway Sentinel",
            json5: """
            {
              // Overview: clean 4-panel desktop essentials
              schemaVersion: 1,
              id: 'overview',
              name: 'Overview',
              description: 'Minimalist 4-panel desktop essentials: CPU + cores, Memory & APFS, Link & Network I/O, and Runaway Sentinel',
              tokens: {
                bg: '#0b0d12cc',
                stripBg: '#0b0d12dc',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                ok: '#4ade80ff',
                sky: '#38bdf8ff',
                violet: '#a78bfaff',
                slate: '#7aa2f7ff',
                warn: '#f59e0bff',
                crit: '#fb7185ff',
                hairline: '#ffffff20',
              },
              panels: {
                cpu: { module: 'cpu', accent: '$ok' },
                memDisk: { module: 'memoryDisk', accent: '$slate', secondaryAccent: '$sky' },
                route: { module: 'route', accent: '$sky', secondaryAccent: '$violet' },
                sentinel: { module: 'sentinel', rows: 9, accent: '$ok' },
                strip: {
                  scrim: '$stripBg', border: '$hairline', accent: '$ok',
                  inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ok', fontSize: 12, size: '78pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$slate', fontSize: 12, size: '78pt' },
                    { kind: 'text', text: 'DN {network.rxRate:rate} UP {network.txRate:rate}', color: '$sky', fontSize: 11.5, size: '180pt' },
                    { kind: 'text', text: 'LOAD {host.load1m:float2} · {host.uptimeSec:uptime}', color: '$muted', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 16, gap: 12,
                    cols: ['1.15fr', '1fr'], rows: ['1.15fr', '1fr'],
                    cells: [
                      { panel: 'cpu', cell: [0, 0, 1, 1] },
                      { panel: 'memDisk', cell: [1, 0, 1, 1] },
                      { panel: 'route', cell: [0, 1, 1, 1] },
                      { panel: 'sentinel', cell: [1, 1, 1, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 16, gap: 12,
                    cols: ['1fr'], rows: ['1.1fr', '0.95fr', '0.95fr', '1.1fr'],
                    cells: [
                      { panel: 'cpu', cell: [0, 0, 1, 1] },
                      { panel: 'memDisk', cell: [0, 1, 1, 1] },
                      { panel: 'route', cell: [0, 2, 1, 1] },
                      { panel: 'sentinel', cell: [0, 3, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 560, height: 60,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'strip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'cpu', metric: 'cpu.total', op: 'gt', value: 0.80, clearValue: 0.70, set: { border: '$crit', accent: '$crit' } },
                { scope: 'memDisk', metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$crit', accent: '$crit' } },
                { scope: 'route', metric: 'net.linkState', op: 'eq', value: 'degraded', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'route', metric: 'net.linkState', op: 'eq', value: 'offline', holdTicks: 0, set: { border: '$crit', accent: '$crit', chrome: 'hazard' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'wakeups', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
                { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'runaway', holdTicks: 0, set: { border: '$crit', accent: '$crit' } },
              ],
            }
            """
        ),
    ]
}
