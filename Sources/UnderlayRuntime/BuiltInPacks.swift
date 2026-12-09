import Foundation

public enum BuiltInPacks {
    public struct Source: Equatable, Sendable {
        public var id: String
        public var name: String
        public var description: String
        public var json5: String
    }

    public static let curatedCockpitIDs: Set<String> = ["workstation", "netwatch", "vitals"]

    public static func source(id: String) -> Source? {
        all.first { $0.id == id }
    }

    public static let all: [Source] = [
        Source(
            id: "workstation",
            name: "Workstation",
            description: "Dense 3-column Dev & AI cockpit: agents, auto-collapsing quotas, ports, egress atlas, link, CPU, memory & APFS, sentinel, and build pulse",
            json5: """
            {
              // Workstation: flagship 3-column daily driver built from composable telemetry modules
              schemaVersion: 1,
              id: 'workstation',
              name: 'Workstation',
              description: 'Dense 3-column Dev & AI cockpit: agents, auto-collapsing quotas, ports, egress atlas, link, CPU, memory & APFS, sentinel, and build pulse',
              tokens: {
                bg: '#0b0d12cc',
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
                egressAtlas: { module: 'egressAtlas', rows: 6, accent: '$sky' },
                route: { module: 'route', accent: '$sky', secondaryAccent: '$violet' },
                cpu: { module: 'cpu', compact: true, accent: '$ok' },
                memDisk: { module: 'memoryDisk', compact: true, accent: '$slate', secondaryAccent: '$sky' },
                sentinel: { module: 'sentinel', rows: 5, accent: '$ok' },
                devPulse: { module: 'devPulse', compact: true, inset: 10, gap: 12, accent: '$sky' },
                strip: {
                  chrome: 'box', scrim: '#0b0d12dc', border: '$hairline', accent: '$ok',
                  cornerRadius: 8, inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ok', fontSize: 12, size: '74pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$slate', fontSize: 12, size: '74pt' },
                    { kind: 'text', text: 'AGENTS {proc.agentCount:int} ({proc.agentActiveCount:int}A)', color: '$ok', fontSize: 11.5, size: '126pt' },
                    { kind: 'text', text: 'AI {ai.maxUsedFraction:pct0}', color: '$violet', fontSize: 11.5, size: '68pt' },
                    { kind: 'text', text: 'PORTS {net.listenerCount:int} · {net.egressRegionCount:int} REG', color: '$sky', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1.05fr', '1.12fr', '0.95fr'], rows: ['1.05fr', '1.05fr', '0.95fr', '42pt'],
                    cells: [
                      { panel: 'agents', cell: [0, 0, 1, 1] },
                      { panel: 'aiQuotas', cell: [0, 1, 1, 1] },
                      { panel: 'devPorts', cell: [0, 2, 1, 1] },
                      { panel: 'egressAtlas', cell: [1, 0, 1, 2] },
                      { panel: 'route', cell: [1, 2, 1, 1] },
                      { panel: 'cpu', cell: [2, 0, 1, 1] },
                      { panel: 'memDisk', cell: [2, 1, 1, 1] },
                      { panel: 'sentinel', cell: [2, 2, 1, 1] },
                      { panel: 'devPulse', cell: [0, 3, 3, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1fr', '1fr'], rows: ['1.05fr', '1.05fr', '0.95fr', '0.90fr', '42pt'],
                    cells: [
                      { panel: 'egressAtlas', cell: [0, 0, 2, 1] },
                      { panel: 'agents', cell: [0, 1, 1, 1] },
                      { panel: 'aiQuotas', cell: [1, 1, 1, 1] },
                      { panel: 'devPorts', cell: [0, 2, 1, 1] },
                      { panel: 'route', cell: [1, 2, 1, 1] },
                      { panel: 'cpu', cell: [0, 3, 1, 1] },
                      { panel: 'sentinel', cell: [1, 3, 1, 1] },
                      { panel: 'devPulse', cell: [0, 4, 2, 1] },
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
            description: "Hero Egress Geo Atlas paired with Link/VPN/DNS route telemetry, Local Dev Ports, and Runaway Sentinel",
            json5: """
            {
              // NetWatch: full-height Egress Geo Atlas + Link/VPN/DNS + Dev Ports + Sentinel
              schemaVersion: 1,
              id: 'netwatch',
              name: 'NetWatch',
              description: 'Hero Egress Geo Atlas paired with Link/VPN/DNS route telemetry, Local Dev Ports, and Runaway Sentinel',
              tokens: {
                bg: '#0b0d12cc',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                ok: '#4ade80ff',
                sky: '#38bdf8ff',
                violet: '#a78bfaff',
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
                  chrome: 'box', scrim: '#0b0d12dc', border: '$hairline', accent: '$sky',
                  cornerRadius: 8, inset: 8, gap: 12, stack: 'h',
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
            description: "Dense hardware & energy cockpit: CPU + cores, Memory & APFS space, signed Watts & thermal, NVMe I/O, Runaway Sentinel, and Sleep Locks",
            json5: """
            {
              // System Vitals: hardware, energy, storage & safety cockpit
              schemaVersion: 1,
              id: 'vitals',
              name: 'System Vitals',
              description: 'Dense hardware & energy cockpit: CPU + cores, Memory & APFS space, signed Watts & thermal, NVMe I/O, Runaway Sentinel, and Sleep Locks',
              tokens: {
                bg: '#0b0d12cc',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                ok: '#4ade80ff',
                sky: '#38bdf8ff',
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
                  chrome: 'box', scrim: '#0b0d12dc', border: '$hairline', accent: '$ok',
                  cornerRadius: 8, inset: 8, gap: 12, stack: 'h',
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
            id: "ricer",
            name: "Ricer TUI",
            description: "Calm instrument-grade 4-pane desktop telemetry + compact strip",
            json5: """
            {
              // Ricer TUI: quiet neutral chrome, crisp waveforms, labeled cores & ledger processes
              schemaVersion: 1,
              id: 'ricer',
              name: 'Ricer TUI',
              description: 'Calm instrument-grade 4-pane desktop telemetry + compact strip',
              tokens: {
                bg: '#0b0d12c6',
                ink: '#f2f4f8ff',
                muted: '#9aa4b5ff',
                green: '#4ade80ff',
                sky: '#38bdf8ff',
                violet: '#a78bfaff',
                slate: '#7aa2f7ff',
                amber: '#f59e0bff',
                coral: '#fb7185ff',
                hairline: '#ffffff1e',
              },
              panels: {
                cpu: {
                  title: 'CPU', chrome: 'box', scrim: '$bg', border: '$hairline', accent: '$green',
                  cornerRadius: 6, inset: 14, gap: 10, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}\\t{cpu.busyCores:float1} of {cpu.coreCount:int} cores · USR {cpu.user:pct0} · SYS {cpu.system:pct0} · LOAD {host.load1m:float2}', color: '$ink', fontSize: 16, size: '24pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'braille', columns: 120, rows: 48, color: '$green', secondaryColor: '$amber', size: '3fr' },
                    { kind: 'matrix', bind: 'cpu.cores', columns: 8, rows: 2, color: '$green', secondaryColor: '$coral', size: '48pt' },
                  ],
                },
                mem: {
                  title: 'MEM', chrome: 'box', scrim: '$bg', border: '$hairline', accent: '$slate',
                  cornerRadius: 6, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'MEMORY {memory.usedFraction:pct0}\\t{memory.pressure:state}', color: '$ink', fontSize: 15, size: '22pt' },
                    { kind: 'text', text: 'APP {memory.appBytes:gib1} · WIR {memory.wiredBytes:gib1} · CMP {memory.compressedBytes:gib1} · SWP {memory.swapUsedBytes:gib1}', color: '$muted', fontSize: 10.5, size: '16pt' },
                    { kind: 'segments', bind: 'memory.segments', columns: 28, color: '$slate', secondaryColor: '$sky', size: '12pt' },
                    { kind: 'trace', bind: 'memory.history', style: 'line', columns: 120, rows: 32, color: '$slate', size: '2fr' },
                  ],
                },
                net: {
                  title: 'NET', chrome: 'box', scrim: '$bg', border: '$hairline', accent: '$sky',
                  cornerRadius: 6, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'NETWORK {network.interface:str}\\tDN {network.rxRate:rate} · UP {network.txRate:rate}', color: '$ink', fontSize: 14, size: '22pt' },
                    { kind: 'dotPlot', bind: ['network.rxHistory', 'network.txHistory'], style: 'mirror', columns: 120, rows: 40, color: '$sky', secondaryColor: '$violet', size: '1fr' },
                  ],
                },
                proc: {
                  title: 'PROC', chrome: 'box', scrim: '$bg', border: '$hairline', accent: '$ink',
                  cornerRadius: 6, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'PROCESSES\\t{cpu.coreCount:int} CORES', color: '$ink', fontSize: 14, size: '22pt' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 10, color: '$ink', secondaryColor: '$amber', fontSize: 11.5, size: '1fr' },
                  ],
                },
                strip: {
                  chrome: 'box', scrim: '#0b0d12dc', border: '$hairline', accent: '$green',
                  cornerRadius: 8, inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$green', fontSize: 12, size: '78pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'braille', columns: 64, rows: 16, color: '$green', secondaryColor: '$amber', size: '84pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0} {memory.pressure:state}', color: '$slate', fontSize: 12, size: '126pt' },
                    { kind: 'text', text: '{network.interface:str} DN {network.rxRate:rate} UP {network.txRate:rate}', color: '$sky', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['0.95fr', '0.95fr', '1.35fr'], rows: ['1.15fr', '1fr'],
                    cells: [
                      { panel: 'cpu', cell: [0, 0, 3, 1] },
                      { panel: 'mem', cell: [0, 1, 1, 1] },
                      { panel: 'net', cell: [1, 1, 1, 1] },
                      { panel: 'proc', cell: [2, 1, 1, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1fr'], rows: ['1.3fr', '1fr', '0.9fr', '1.2fr'],
                    cells: [
                      { panel: 'cpu', cell: [0, 0, 1, 1] },
                      { panel: 'mem', cell: [0, 1, 1, 1] },
                      { panel: 'net', cell: [0, 2, 1, 1] },
                      { panel: 'proc', cell: [0, 3, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 600, height: 64,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'strip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'cpu', metric: 'cpu.total', op: 'gt', value: 0.80, clearValue: 0.70, set: { border: '$coral', accent: '$coral' } },
                { scope: 'mem', metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$coral', accent: '$coral' } },
                { scope: 'proc', metric: 'proc.runawayCount', op: 'gt', value: 0, holdTicks: 0, set: { border: '$coral', accent: '$coral' } },
              ],
            }
            """
        ),
        Source(
            id: "visor",
            name: "Spartan Visor",
            description: "Perimeter tactical HUD with top shield gauge & chamfered flanks",
            json5: """
            {
              // Spartan Visor: perimeter HUD keeping center wallpaper open
              schemaVersion: 1,
              id: 'visor',
              name: 'Spartan Visor',
              description: 'Perimeter tactical HUD with top shield gauge & chamfered flanks',
              tokens: {
                scrim: '#061624b8',
                cyan: '#64d8ffff',
                ice: '#d6f6ffff',
                amber: '#ffb84dff',
                crimson: '#ff5c4dff',
                edge: '#64d8ff88',
              },
              panels: {
                shield: {
                  title: 'SHIELD // MEM', chrome: 'chamfer', scrim: '$scrim', border: '$edge', accent: '$cyan',
                  cornerRadius: 4, inset: 10, gap: 5, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'SYS.INTEGRITY   MEM {memory.usedFraction:pct0}   {memory.pressure:state}', color: '$ice', fontSize: 11, align: 'center', size: '16pt' },
                    { kind: 'segments', bind: 'memory.usedFraction', columns: 24, color: '$cyan', secondaryColor: '$amber', size: '14pt' },
                  ],
                },
                leftFlank: {
                  title: 'REACTOR // CPU', chrome: 'chamfer', scrim: '$scrim', border: '$edge', accent: '$cyan',
                  cornerRadius: 4, inset: 12, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ice', fontSize: 22, size: '28pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'braille', columns: 120, rows: 32, color: '$cyan', secondaryColor: '$amber', size: '2fr' },
                    { kind: 'matrix', bind: 'cpu.cores', columns: 6, rows: 2, color: '$cyan', secondaryColor: '$crimson', size: '1fr' },
                    { kind: 'text', text: '{network.interface:str} DN {network.rxRate:rate}  UP {network.txRate:rate}', color: '$cyan', fontSize: 10.5, size: '16pt' },
                  ],
                },
                rightFlank: {
                  title: 'SIGNATURES', chrome: 'chamfer', scrim: '$scrim', border: '$edge', accent: '$cyan',
                  cornerRadius: 4, inset: 12, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'APP {memory.appBytes:gib1}  WIR {memory.wiredBytes:gib1}  SWP {memory.swapUsedBytes:gib1}', color: '$ice', fontSize: 10.5, size: '18pt' },
                    { kind: 'dotPlot', bind: ['network.rxHistory', 'network.txHistory'], style: 'mirror', columns: 100, rows: 28, color: '$cyan', secondaryColor: '$ice', size: '1fr' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 8, color: '$ice', secondaryColor: '$amber', fontSize: 10.5, size: '2fr' },
                  ],
                },
                compactBar: {
                  chrome: 'chamfer', scrim: '#061624d8', border: '$edge', accent: '$cyan',
                  cornerRadius: 4, inset: 8, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ice', fontSize: 13, size: '80pt' },
                    { kind: 'segments', bind: 'memory.usedFraction', columns: 16, color: '$cyan', size: '1fr' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0} {memory.pressure:state}', color: '$cyan', fontSize: 11.5, size: '130pt' },
                  ],
                },
              },
              layouts: {
                full: {
                  maxAspect: 2.2,
                  regions: [
                    { anchor: 'top', inset: 10, gap: 0, width: '46%', height: 84, cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'shield', cell: [0, 0, 1, 1] }] },
                    { anchor: 'left', inset: 14, gap: 0, width: '28%', height: '66%', cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'leftFlank', cell: [0, 0, 1, 1] }] },
                    { anchor: 'right', inset: 14, gap: 0, width: '28%', height: '66%', cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'rightFlank', cell: [0, 0, 1, 1] }] },
                  ],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10, cols: ['1fr'], rows: ['84pt', '1fr', '1fr'],
                    cells: [
                      { panel: 'shield', cell: [0, 0, 1, 1] },
                      { panel: 'leftFlank', cell: [0, 1, 1, 1] },
                      { panel: 'rightFlank', cell: [0, 2, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'top', inset: 10, gap: 0, width: 480, height: 60,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'compactBar', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { metric: 'memory.pressure', op: 'eq', value: 'warning', holdTicks: 2, set: { border: '$amber', accent: '$amber' } },
                { metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$crimson', accent: '$crimson' } },
              ],
            }
            """
        ),
        Source(
            id: "arena",
            name: "Arena Console",
            description: "Quake-inspired bold counters, lagometer & ~ console feed",
            json5: """
            {
              // Arena Console: bold counters, cg_lagometer, LED cores & console table
              schemaVersion: 1,
              id: 'arena',
              name: 'Arena Console',
              description: 'Quake-inspired bold counters, lagometer & ~ console feed',
              tokens: {
                bg: '#16100cc8',
                amber: '#ffb14aff',
                gold: '#ffd584ff',
                green: '#78df6cff',
                hot: '#ff5238ff',
                edge: '#ff942a88',
              },
              panels: {
                vitals: {
                  chrome: 'brackets', scrim: '$bg', border: '$edge', accent: '$amber',
                  cornerRadius: 2, inset: 12, gap: 16, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$gold', fontSize: 28, size: '1fr' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$amber', fontSize: 28, size: '1fr' },
                    { kind: 'text', text: '{memory.pressure:state}  SWP {memory.swapUsedBytes:gib1}  DN {network.rxRate:rate}', color: '$green', fontSize: 12, align: 'trailing', size: '1.3fr' },
                  ],
                },
                lagometer: {
                  title: 'CG_LAGOMETER', chrome: 'brackets', scrim: '$bg', border: '$edge', accent: '$amber',
                  cornerRadius: 2, inset: 12, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'LAGOMETER // CPU + NET  USR {cpu.user:pct0} SYS {cpu.system:pct0}', color: '$amber', fontSize: 11, size: '18pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'lagometer', columns: 180, rows: 44, color: '$green', secondaryColor: '$hot', size: '2fr' },
                    { kind: 'dotPlot', bind: 'network.rxHistory', style: 'lagometer', columns: 120, rows: 24, color: '$amber', secondaryColor: '$hot', size: '1fr' },
                  ],
                },
                cores: {
                  title: 'CORE ARRAY', chrome: 'brackets', scrim: '$bg', border: '$edge', accent: '$amber',
                  cornerRadius: 2, inset: 12, gap: 6, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'SILICON CORE ARRAY', color: '$amber', fontSize: 11, size: '18pt' },
                    { kind: 'matrix', bind: 'cpu.cores', columns: 4, rows: 3, color: '$green', secondaryColor: '$hot', size: '1fr' },
                  ],
                },
                console: {
                  title: '~ CONSOLE', chrome: 'box', scrim: '#120b08d6', border: '$edge', accent: '$amber',
                  cornerRadius: 2, inset: 12, gap: 4, stack: 'v',
                  widgets: [
                    { kind: 'text', text: '~ UNDERLAY CONSOLE // LIVE PROCESSES', color: '$amber', fontSize: 11, size: '16pt' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 6, prefix: '] ', color: '$gold', secondaryColor: '$hot', fontSize: 11, size: '1fr' },
                  ],
                },
                compactHud: {
                  chrome: 'brackets', scrim: '#16100ce0', border: '$edge', accent: '$amber',
                  cornerRadius: 2, inset: 8, gap: 14, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$gold', fontSize: 18, size: '100pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$amber', fontSize: 18, size: '100pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'lagometer', columns: 64, rows: 22, color: '$green', secondaryColor: '$hot', size: '96pt' },
                  ],
                },
              },
              layouts: {
                full: {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1.5fr', '1fr'], rows: ['64pt', '1.4fr', '1fr'],
                    cells: [
                      { panel: 'vitals', cell: [0, 0, 2, 1] },
                      { panel: 'lagometer', cell: [0, 1, 1, 1] },
                      { panel: 'cores', cell: [1, 1, 1, 1] },
                      { panel: 'console', cell: [0, 2, 2, 1] },
                    ],
                  }],
                },
                'full@portrait': {
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 10,
                    cols: ['1fr'], rows: ['64pt', '1.2fr', '0.9fr', '1.1fr'],
                    cells: [
                      { panel: 'vitals', cell: [0, 0, 1, 1] },
                      { panel: 'lagometer', cell: [0, 1, 1, 1] },
                      { panel: 'cores', cell: [0, 2, 1, 1] },
                      { panel: 'console', cell: [0, 3, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottom', inset: 12, gap: 0, width: 390, height: 66,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'compactHud', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'vitals', metric: 'cpu.total', op: 'gt', value: 0.78, clearValue: 0.68, set: { border: '$hot', accent: '$hot' } },
              ],
            }
            """
        ),
        Source(
            id: "reactor",
            name: "Arc Reactor",
            description: "Concentric radial arc gauges & technical perimeter callouts",
            json5: """
            {
              // Arc Reactor: concentric radial gauges using z-stack + bounded CAShapeLayer arcs
              schemaVersion: 1,
              id: 'reactor',
              name: 'Arc Reactor',
              description: 'Concentric radial arc gauges & technical perimeter callouts',
              tokens: {
                scrim: '#07131db0',
                arcBlue: '#5ce6ffff',
                arcGold: '#ffcc5cff',
                ink: '#e8f9ffff',
                alert: '#ff5a3cff',
                ringBorder: '#5ce6ff55',
              },
              panels: {
                cpuRing: {
                  chrome: 'brackets', scrim: '$scrim', border: '$ringBorder', accent: '$arcBlue',
                  cornerRadius: 8, inset: 12, gap: 0, stack: 'z',
                  widgets: [
                    { kind: 'arc', bind: 'cpu.total', color: '$arcBlue', secondaryColor: '#5ce6ff33', sweep: [135, 405], lineWidth: 8, radiusScale: 0.92, aspect: 1.0 },
                    { kind: 'arc', bind: 'memory.usedFraction', color: '$arcGold', secondaryColor: '#ffcc5c33', sweep: [135, 405], lineWidth: 5, dash: [8, 4], radiusScale: 0.70, aspect: 1.0 },
                    { kind: 'text', text: '{cpu.total:pct0}', color: '$ink', fontSize: 26, align: 'center' },
                  ],
                },
                netRing: {
                  chrome: 'brackets', scrim: '$scrim', border: '$ringBorder', accent: '$arcGold',
                  cornerRadius: 8, inset: 12, gap: 0, stack: 'z',
                  widgets: [
                    { kind: 'arc', bind: 'memory.usedFraction', color: '$arcGold', secondaryColor: '#ffcc5c33', sweep: [135, 405], lineWidth: 8, radiusScale: 0.92, aspect: 1.0 },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$ink', fontSize: 16, align: 'center' },
                  ],
                },
                callout: {
                  chrome: 'chamfer', scrim: '$scrim', border: '$ringBorder', accent: '$arcBlue',
                  cornerRadius: 4, inset: 10, gap: 6, stack: 'v',
                  widgets: [
                    { kind: 'text', text: '{network.interface:str} DN {network.rxRate:rate}  UP {network.txRate:rate}', color: '$arcBlue', fontSize: 11, size: '18pt' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 6, color: '$ink', secondaryColor: '$arcGold', fontSize: 10.5, size: '1fr' },
                  ],
                },
                compactRing: {
                  chrome: 'brackets', scrim: '#07131dd8', border: '$ringBorder', accent: '$arcBlue',
                  cornerRadius: 8, inset: 8, gap: 10, stack: 'h',
                  widgets: [
                    { kind: 'arc', bind: 'cpu.total', color: '$arcBlue', sweep: [135, 405], lineWidth: 5, radiusScale: 0.9, aspect: 1.0, size: '44pt' },
                    { kind: 'text', text: 'CPU {cpu.total:pct0}  MEM {memory.usedFraction:pct0}', color: '$ink', fontSize: 12, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  maxAspect: 2.2,
                  regions: [
                    { anchor: 'left', inset: 18, gap: 12, width: '24vmin', height: '54vmin', cols: ['1fr'], rows: ['1fr', '1fr'], cells: [{ panel: 'cpuRing', cell: [0, 0, 1, 1] }, { panel: 'netRing', cell: [0, 1, 1, 1] }] },
                    { anchor: 'right', inset: 18, gap: 0, width: 320, height: 220, cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'callout', cell: [0, 0, 1, 1] }] },
                  ],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomRight', inset: 12, gap: 0, width: 310, height: 76,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'compactRing', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { metric: 'cpu.total', op: 'gt', value: 0.85, clearValue: 0.72, set: { border: '$alert', accent: '$alert' } },
              ],
            }
            """
        ),
        Source(
            id: "noir",
            name: "Noir CRT",
            description: "High-contrast amber & teal brutalist telemetry wall",
            json5: """
            {
              // Noir CRT: dystopian amber/teal brutalist telemetry
              schemaVersion: 1,
              id: 'noir',
              name: 'Noir CRT',
              description: 'High-contrast amber & teal brutalist telemetry wall',
              tokens: {
                bg: '#0c0b09cc',
                amber: '#ffaa33ff',
                teal: '#38d9c0ff',
                bone: '#f2e8d5ff',
                rust: '#e84d35ff',
                line: '#ffaa3366',
              },
              panels: {
                topCpu: {
                  title: 'UNIT 01 // CPU', chrome: 'chamfer', scrim: '$bg', border: '$line', accent: '$amber',
                  cornerRadius: 2, inset: 12, gap: 6, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'BASELINE // CPU {cpu.total:pct0}   LOAD {host.load1m:float2}   UP {host.uptimeSec:uptime}', color: '$amber', fontSize: 12, size: '20pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'braille', columns: 220, rows: 44, color: '$amber', secondaryColor: '$rust', size: '1fr' },
                  ],
                },
                memPane: {
                  title: 'MEMORY BANK', chrome: 'box', scrim: '$bg', border: '$line', accent: '$teal',
                  cornerRadius: 2, inset: 12, gap: 6, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}  {memory.pressure:state}', color: '$bone', fontSize: 13, size: '20pt' },
                    { kind: 'segments', bind: 'memory.segments', columns: 24, color: '$teal', secondaryColor: '$amber', size: '16pt' },
                    { kind: 'dotPlot', bind: 'memory.history', style: 'braille', columns: 120, rows: 32, color: '$teal', secondaryColor: '$amber', size: '1fr' },
                  ],
                },
                procPane: {
                  title: 'SIGNAL LOG', chrome: 'box', scrim: '$bg', border: '$line', accent: '$amber',
                  cornerRadius: 2, inset: 12, gap: 6, stack: 'v',
                  widgets: [
                    { kind: 'text', text: '{network.interface:str} DN {network.rxRate:rate}  UP {network.txRate:rate}', color: '$teal', fontSize: 11, size: '18pt' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 9, color: '$bone', secondaryColor: '$amber', fontSize: 11, size: '1fr' },
                  ],
                },
                strip: {
                  chrome: 'chamfer', scrim: '#0c0b09e0', border: '$line', accent: '$amber',
                  cornerRadius: 2, inset: 10, gap: 14, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$amber', fontSize: 12.5, size: '84pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$teal', fontSize: 12.5, size: '84pt' },
                    { kind: 'text', text: 'DN {network.rxRate:rate} UP {network.txRate:rate}', color: '$bone', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  portrait: 'transpose',
                  regions: [{
                    anchor: 'fill', inset: 16, gap: 12,
                    cols: ['1fr', '1.15fr'], rows: ['1fr', '1.1fr'],
                    cells: [
                      { panel: 'topCpu', cell: [0, 0, 2, 1] },
                      { panel: 'memPane', cell: [0, 1, 1, 1] },
                      { panel: 'procPane', cell: [1, 1, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 490, height: 64,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'strip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$rust', accent: '$rust' } },
              ],
            }
            """
        ),
        Source(
            id: "deck",
            name: "Block Deck",
            description: "Rounded solid color-block rail console with bold gauge bars",
            json5: """
            {
              // Block Deck: rounded color-block instrument rail + dark telemetry bay
              schemaVersion: 1,
              id: 'deck',
              name: 'Block Deck',
              description: 'Rounded solid color-block rail console with bold gauge bars',
              tokens: {
                bay: '#0d0e14cc',
                tangerine: '#ff9944ff',
                lavender: '#c58af9ff',
                sky: '#66b2ffff',
                cream: '#fff2dcff',
                alert: '#ff4d4dff',
              },
              panels: {
                rail: {
                  chrome: 'elbow', scrim: '#1b1420cc', border: '$tangerine', accent: '$tangerine',
                  cornerRadius: 16, inset: 12, gap: 10, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$tangerine', fontSize: 15, size: '24pt' },
                    { kind: 'segments', bind: 'cpu.total', columns: 12, color: '$tangerine', size: '16pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$lavender', fontSize: 15, size: '24pt' },
                    { kind: 'segments', bind: 'memory.usedFraction', columns: 12, color: '$lavender', size: '16pt' },
                    { kind: 'text', text: '{memory.pressure:state}', color: '$sky', fontSize: 13, size: '22pt' },
                    { kind: 'matrix', bind: 'cpu.cores', columns: 4, rows: 3, color: '$sky', secondaryColor: '$tangerine', size: '1fr' },
                  ],
                },
                mainBay: {
                  chrome: 'block', scrim: '$bay', border: '$lavender', accent: '$sky',
                  cornerRadius: 14, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'TELEMETRY BAY // {network.interface:str}  DN {network.rxRate:rate}  UP {network.txRate:rate}', color: '$cream', fontSize: 12, size: '20pt' },
                    { kind: 'dotPlot', bind: 'cpu.history', style: 'braille', columns: 200, rows: 42, color: '$tangerine', secondaryColor: '$lavender', size: '1.2fr' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 9, color: '$cream', secondaryColor: '$tangerine', fontSize: 11.5, size: '1fr' },
                  ],
                },
                compactDeck: {
                  chrome: 'block', scrim: '#14111ce0', border: '$tangerine', accent: '$tangerine',
                  cornerRadius: 14, inset: 9, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$tangerine', fontSize: 12.5, size: '80pt' },
                    { kind: 'segments', bind: 'cpu.total', columns: 10, color: '$tangerine', size: '70pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}', color: '$lavender', fontSize: 12.5, size: '80pt' },
                    { kind: 'text', text: 'DN {network.rxRate:rate}', color: '$sky', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  portrait: 'transpose',
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 12,
                    cols: ['200pt', '1fr'], rows: ['1fr'],
                    cells: [
                      { panel: 'rail', cell: [0, 0, 1, 1] },
                      { panel: 'mainBay', cell: [1, 0, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 470, height: 64,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'compactDeck', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'rail', metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { border: '$alert', accent: '$alert' } },
              ],
            }
            """
        ),
        Source(
            id: "flight",
            name: "Flight Deck",
            description: "Dual-trace oscilloscopes, core matrix & threshold hazard alerts",
            json5: """
            {
              // Flight Deck: NERV / EFIS oscilloscopes + reactive hazard chrome
              schemaVersion: 1,
              id: 'flight',
              name: 'Flight Deck',
              description: 'Dual-trace oscilloscopes, core matrix & threshold hazard alerts',
              tokens: {
                bg: '#0b0c0fc8',
                orange: '#ff6a2bff',
                emerald: '#34d399ff',
                ivory: '#f4f1eaff',
                edge: '#ff6a2b88',
                alert: '#ff3b2fff',
              },
              panels: {
                scopeCpu: {
                  title: 'CH.01 // CPU', chrome: 'box', scrim: '$bg', border: '$edge', accent: '$orange',
                  cornerRadius: 2, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'CH.01 // CPU {cpu.total:pct0}\\t{cpu.busyCores:float1} of {cpu.coreCount:int} cores · USR {cpu.user:pct0} · SYS {cpu.system:pct0}', color: '$ivory', fontSize: 13, size: '22pt' },
                    { kind: 'trace', bind: 'cpu.history', style: 'line', columns: 160, rows: 48, color: '$orange', lineWidth: 2, size: '1fr' },
                  ],
                },
                coreBank: {
                  title: 'CORE MATRIX', chrome: 'box', scrim: '$bg', border: '$edge', accent: '$emerald',
                  cornerRadius: 2, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'CORE MATRIX\\t{memory.pressure:state}', color: '$emerald', fontSize: 12.5, size: '20pt' },
                    { kind: 'matrix', bind: 'cpu.cores', columns: 4, rows: 4, color: '$emerald', secondaryColor: '$orange', size: '1fr' },
                  ],
                },
                scopeNet: {
                  title: 'CH.02 // MEM & BUS', chrome: 'box', scrim: '$bg', border: '$edge', accent: '$emerald',
                  cornerRadius: 2, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0}\\tAPP {memory.appBytes:gib1} · WIR {memory.wiredBytes:gib1}', color: '$ivory', fontSize: 12.5, size: '20pt' },
                    { kind: 'trace', bind: 'network.rxHistory', style: 'line', columns: 140, rows: 40, color: '$emerald', lineWidth: 2, size: '1fr' },
                    { kind: 'text', text: '{network.interface:str}\\tRX {network.rxRate:rate} · TX {network.txRate:rate}', color: '$emerald', fontSize: 11, size: '18pt' },
                  ],
                },
                dossier: {
                  title: 'DOSSIER // PROC', chrome: 'box', scrim: '$bg', border: '$edge', accent: '$orange',
                  cornerRadius: 2, inset: 14, gap: 8, stack: 'v',
                  widgets: [
                    { kind: 'text', text: 'ACTIVE PROCESSES\\t{cpu.coreCount:int} CORES', color: '$orange', fontSize: 12.5, size: '20pt' },
                    { kind: 'table', bind: 'proc.topCpu', rows: 8, color: '$ivory', secondaryColor: '$orange', fontSize: 11, size: '1fr' },
                  ],
                },
                pfdStrip: {
                  chrome: 'box', scrim: '#0b0c0fe0', border: '$edge', accent: '$orange',
                  cornerRadius: 2, inset: 9, gap: 12, stack: 'h',
                  widgets: [
                    { kind: 'text', text: 'CPU {cpu.total:pct0}', color: '$ivory', fontSize: 12.5, size: '82pt' },
                    { kind: 'text', text: 'MEM {memory.usedFraction:pct0} {memory.pressure:state}', color: '$emerald', fontSize: 12, size: '130pt' },
                    { kind: 'text', text: '{network.interface:str} RX {network.rxRate:rate}', color: '$orange', fontSize: 11.5, size: '1fr' },
                  ],
                },
              },
              layouts: {
                full: {
                  portrait: 'transpose',
                  regions: [{
                    anchor: 'fill', inset: 14, gap: 8,
                    cols: ['1.35fr', '1fr'], rows: ['1.05fr', '1fr'],
                    cells: [
                      { panel: 'scopeCpu', cell: [0, 0, 1, 1] },
                      { panel: 'coreBank', cell: [1, 0, 1, 1] },
                      { panel: 'scopeNet', cell: [0, 1, 1, 1] },
                      { panel: 'dossier', cell: [1, 1, 1, 1] },
                    ],
                  }],
                },
                compact: {
                  regions: [{
                    anchor: 'bottomLeft', inset: 12, gap: 0, width: 480, height: 62,
                    cols: ['1fr'], rows: ['1fr'],
                    cells: [{ panel: 'pfdStrip', cell: [0, 0, 1, 1] }],
                  }],
                },
              },
              rules: [
                { scope: 'coreBank', metric: 'memory.pressure', op: 'eq', value: 'critical', holdTicks: 2, set: { chrome: 'hazard', border: '$alert', accent: '$alert' } },
                { scope: 'scopeCpu', metric: 'cpu.total', op: 'gt', value: 0.85, clearValue: 0.75, set: { chrome: 'hazard', border: '$alert', accent: '$alert' } },
                { scope: 'dossier', metric: 'proc.runawayCount', op: 'gt', value: 0, holdTicks: 0, set: { border: '$alert', accent: '$alert' } },
              ],
            }
            """
        ),
    ]
}
