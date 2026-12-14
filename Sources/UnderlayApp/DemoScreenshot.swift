import AppKit
import Foundation
import TelemetryCore
import UnderlayRuntime

enum DemoScreenshot {
    static func render(
        packID: String,
        theme: PackTheme,
        mode: PackMode,
        aiQuotasDisplay: AIQuotasDisplayMode,
        replayTraceURL: URL? = nil,
        to outputURL: URL
    ) throws {
        guard let source = BuiltInPacks.source(id: packID) else {
            throw PackValidationError("Unknown built-in view '\(packID)'")
        }
        let pack = try PackCompiler.compile(data: Data(source.json5.utf8), theme: theme).get()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw PackValidationError("No display available for screenshot rendering")
        }
        let size = PackSize(width: 1440, height: 900)
        let visRect = PackRect(x: 0, y: 0, width: 1440, height: 900)
        var hiddenPanels = Set<String>()
        let snapshots: [TelemetrySnapshot]?
        if let replayTraceURL {
            let loaded = try TelemetryTraceCodec.loadNDJSON(from: replayTraceURL)
            // Resolve final collapsible panels across the trace without retaining all frames.
            let probePlan = try PackCompiler.resolveLayout(
                pack: pack, mode: mode,
                displaySize: size, visibleRect: visRect, backingScale: 2.0
            )
            var probeReplayer = TelemetryTraceReplayer(historyCapacity: 256)
            for snap in loaded {
                let frame = probeReplayer.ingest(snap, aiQuotasDisplay: aiQuotasDisplay)
                hiddenPanels = frame.hiddenPanels(
                    for: pack,
                    among: probePlan.collapsiblePanelIDs,
                    preserving: hiddenPanels
                )
            }
            snapshots = loaded
        } else {
            snapshots = nil
        }

        let plan = try PackCompiler.resolveLayout(
            pack: pack, mode: mode,
            displaySize: size, visibleRect: visRect, backingScale: 2.0,
            hiddenPanels: hiddenPanels
        )
        guard let ctrl = DisplaySurfaceController(
            screen: screen, pack: pack, mode: mode,
            hideInScreenCapture: false, plan: plan, hiddenPanels: hiddenPanels
        ) else {
            throw NSError(domain: "UnderlayScreenshot", code: 10)
        }
        ctrl.window?.orderOut(nil)
        if let snapshots {
            var replayer = TelemetryTraceReplayer(historyCapacity: 256)
            var finalFrame: RenderFrame?
            for (idx, snap) in snapshots.enumerated() {
                let frame = replayer.ingest(snap, aiQuotasDisplay: aiQuotasDisplay)
                if idx + 1 < snapshots.count {
                    ctrl.advanceRules(for: frame)
                } else {
                    finalFrame = frame
                }
            }
            guard let finalFrame else {
                throw TelemetryTraceError("Trace contains no frames")
            }
            _ = ctrl.render(frame: finalFrame, force: true)
        } else {
            let frame = makeSyntheticFrame(aiQuotasDisplay: aiQuotasDisplay)
            _ = ctrl.render(frame: frame, force: true)
        }
        try ctrl.exportPNG(to: outputURL)
        ctrl.teardown()
    }

    static func makeSyntheticFrame(aiQuotasDisplay: AIQuotasDisplayMode) -> RenderFrame {
        let nowNs: UInt64 = 12_000_000_000
        let giB: UInt64 = 1_073_741_824
        let status = DomainStatus(freshness: .live, updatedMonotonicNs: nowNs)

        let perCore: [Double] = [
            0.34, 0.28, 0.19, 0.42, 0.16, 0.22, 0.51, 0.38,
            0.29, 0.14, 0.11, 0.08, 0.06, 0.09, 0.12, 0.07,
        ]
        let cpu = CPUSnapshot(
            totalBusy: 0.22, user: 0.17, system: 0.05, idle: 0.78,
            perCoreBusy: perCore, perfLevels: []
        )
        let mem = MemorySnapshot(
            pressure: .normal,
            totalBytes: 64 * giB,
            usedBytes: 41 * giB,
            appBytes: 24 * giB,
            wiredBytes: 9 * giB,
            compressedBytes: 8 * giB,
            cachedFilesBytes: 18 * giB,
            swapUsedBytes: 1 * giB,
            swapTotalBytes: 2 * giB,
            pageSize: 16_384,
            usedFraction: 0.64
        )
        let net = NetworkSnapshot(
            interfaceName: "en0",
            rxBytesPerSec: 1_840_000,
            txBytesPerSec: 420_000,
            isBaseline: false
        )
        let quant = QuantizedTelemetry(
            cpuPercent: 22, memoryPercent: 64, memoryPressure: .normal,
            networkInterface: "en0", rxKBPerSec: 1796, txKBPerSec: 410
        )
        let host = HostSnapshot(load1m: 3.12, uptimeSeconds: 418_200)

        let procRows: [ProcessRow] = [
            ProcessRow(key: ProcessKey(pid: 4120, startAbstime: 1), name: "swift-frontend", cpuPercent: 86.0, footprintBytes: 1_420_000_000, flag: .none, pkgWakeupsPerSec: 42),
            ProcessRow(key: ProcessKey(pid: 2814, startAbstime: 2), name: "node", cpuPercent: 18.4, footprintBytes: 640_000_000, flag: .none, pkgWakeupsPerSec: 36),
            ProcessRow(key: ProcessKey(pid: 1902, startAbstime: 3), name: "WindowServer", cpuPercent: 12.1, footprintBytes: 380_000_000, flag: .none, pkgWakeupsPerSec: 28),
            ProcessRow(key: ProcessKey(pid: 5510, startAbstime: 4), name: "claude", cpuPercent: 6.4, footprintBytes: 340_000_000, flag: .none, pkgWakeupsPerSec: 19),
            ProcessRow(key: ProcessKey(pid: 6012, startAbstime: 5), name: "OrbStack Helper", cpuPercent: 3.2, footprintBytes: 890_000_000, flag: .none, pkgWakeupsPerSec: 15),
        ]
        let procs = ProcessSnapshot(
            topCpu: procRows, topMem: procRows, deniedCount: 42,
            otherCpuPercent: 4.5, isBaseline: false,
            runaways: [], topWakeups: procRows, totalPkgWakeupsPerSec: 140,
            observedCount: 168, status: status
        )

        let power = PowerSnapshot(
            source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: 0.78, batteryHealthFraction: 0.96, cycleCount: 84,
            timeRemainingSeconds: 31_800, batteryWatts: -14.2, systemWatts: 14.2, adapterWatts: 0,
            thermalLevel: .nominal,
            sleepAssertions: [
                SleepAssertionRow(pid: 1480, processName: "caffeinate", assertionType: "PreventUserIdleSystemSleep", assertionName: "Build job", scope: .system, ageSeconds: 1_440),
                SleepAssertionRow(pid: 2814, processName: "OrbStack", assertionType: "PreventUserIdleSystemSleep", assertionName: "VM active", scope: .system, ageSeconds: 7_200),
            ],
            totalSleepAssertionCount: 2, assertionsAvailable: true, status: status
        )

        let storage = StorageSnapshot(
            volumeName: "Macintosh HD",
            totalBytes: 1_000 * giB, usedBytes: 540 * giB, nonPurgeableUsedBytes: 492 * giB,
            freeBytes: 460 * giB, purgeableBytes: 48 * giB, availableBytes: 508 * giB,
            usedFraction: 0.54, freeFraction: 0.46, availableFraction: 0.508,
            headroom: .nominal,
            readBytesPerSec: 142_000_000, writeBytesPerSec: 68_000_000,
            readIOPS: 1_840, writeIOPS: 920,
            deviceCount: 1, primaryDeviceName: "Apple Fabric",
            isIOBaseline: false, ioAvailable: true, spaceAvailable: true, status: status
        )

        let aiQuotas = AIQuotaSnapshot(
            providers: [
                AIQuotaProviderRow(id: "claude-work", name: "Claude* studio", window: "5h", usedFraction: 0.28, elapsedFraction: 0.44, weeklyUsedFraction: 0.34, paceDelta: -0.16, paceLevel: .cool, resetInSeconds: 10_080, status: .ok),
                AIQuotaProviderRow(id: "codex-pro", name: "Codex personal", window: "7d", usedFraction: 0.14, elapsedFraction: 0.82, paceDelta: -0.68, paceLevel: .cool, resetInSeconds: 47_100, status: .ok),
                AIQuotaProviderRow(id: "agy-gemini", name: "agy Gemini", window: "7d", usedFraction: 0.52, elapsedFraction: 0.55, paceDelta: -0.03, paceLevel: .onPace, resetInSeconds: 273_120, status: .ok),
                AIQuotaProviderRow(id: "claude-personal", name: "Claude personal", window: "7d", usedFraction: 0.74, elapsedFraction: 0.51, paceDelta: 0.23, paceLevel: .hot, resetInSeconds: 298_800, status: .ok),
                AIQuotaProviderRow(id: "codex-team", name: "Codex studio", window: "7d", usedFraction: 0.41, elapsedFraction: 0.45, paceDelta: -0.04, paceLevel: .onPace, resetInSeconds: 332_400, status: .ok),
            ],
            burnState: .hot, maxUsedFraction: 0.74, maxPaceDelta: 0.23, hotProviderCount: 1,
            topProviderName: "Claude personal", topProviderUsedFraction: 0.74,
            todayCostUsd: 3.42, todayTokens: 4_600_000, cacheHitFraction: 0.94,
            status: status
        )

        let route = NetworkRouteSnapshot(
            linkState: .online, interfaceName: "en0", hardwareKind: "Wi-Fi",
            mtu: 1500, linkSpeedMbps: 1200, gateway: "192.168.1.1",
            primaryDns: "100.100.100.100", dnsCount: 2, hasProxy: false,
            tunnelMode: .tunnel, vpnInterface: "utun4", vpnServiceName: "Tailscale", vpnCount: 1,
            errorsPerSec: 0, isErrorBaseline: false,
            sessionRxBytes: 2_840_000_000, sessionTxBytes: 610_000_000,
            rttMs: 12.4, jitterMs: 1.6, lossFraction: 0, rttTarget: "1.1.1.1",
            rttFreshness: .live, status: status
        )

        let agents = CodingAgentSnapshot(
            agents: [
                CodingAgentRow(key: ProcessKey(pid: 5510, startAbstime: 1), agent: .claude, worktree: "underlay", state: .approval, cpuPercent: 18.2, footprintBytes: 410_000_000, instanceCount: 2, source: .hook, hookToolName: "Edit", hookSummary: "Review changes to the dashboard", sessionId: "demo"),
                CodingAgentRow(key: ProcessKey(pid: 5620, startAbstime: 2), agent: .codex, worktree: "api-server", state: .active, cpuPercent: 11.5, footprintBytes: 290_000_000, instanceCount: 3),
                CodingAgentRow(key: ProcessKey(pid: 5701, startAbstime: 3), agent: .agy, worktree: "underlay", state: .waiting, cpuPercent: 1.4, footprintBytes: 520_000_000, instanceCount: 4),
                CodingAgentRow(key: ProcessKey(pid: 5810, startAbstime: 4), agent: .pi, worktree: "docs-site", state: .idle, cpuPercent: 0.2, footprintBytes: 180_000_000, instanceCount: 1),
            ],
            totalAgentCount: 10, fleetState: .approval, activeCount: 4, waitingCount: 4, stalledCount: 0,
            approvalCount: 1, hookVerifiedCount: 1,
            totalBusyCores: 0.31, totalFootprintBytes: 1_400_000_000, feedFreshness: .live, status: status
        )

        let devPulse = DevPulseSnapshot(
            builds: [
                DevBuildRow(toolchain: "swift", repo: "underlay", workerCount: 4, state: .running, cpuPercent: 185.0, footprintBytes: 1_420_000_000, elapsedSeconds: 18),
            ],
            totalBuildJobs: 4, buildState: .building, totalBuildBusyCores: 1.85,
            containerRuntime: "OrbStack", runningContainers: 3, containerMemBytes: 1_180_000_000,
            worktreeCount: 4, dirtyWorktreeCount: 1, feedFreshness: .live, status: status
        )

        let devPorts = DevPortsSnapshot(
            listeners: [
                DevPortRow(pid: 3690, processName: "caddy", port: 8443, bindLabel: "0.0.0.0 LAN", isLanExposed: true, clientCount: 1, footprintBytes: 42_000_000),
                DevPortRow(pid: 2814, processName: "node", port: 3000, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 3, footprintBytes: 310_000_000),
                DevPortRow(pid: 3102, processName: "postgres", port: 5432, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 8, footprintBytes: 184_000_000),
                DevPortRow(pid: 3240, processName: "vite", port: 5173, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 2, footprintBytes: 142_000_000),
                DevPortRow(pid: 3510, processName: "redis-server", port: 6379, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 4, footprintBytes: 24_000_000),
            ],
            totalListenerCount: 5, lanExposedCount: 1, totalClientCount: 18,
            state: .exposed, truncated: false, status: status
        )

        let flows: [EgressFlowRow] = [
            EgressFlowRow(pid: 5510, processName: "claude", remoteAddress: "160.79.104.10", remotePort: 443, transport: .tcp, region: .usWest, latitude: 37.77, longitude: -122.42, flowCount: 6, isAnomalous: false),
            EgressFlowRow(pid: 5620, processName: "codex", remoteAddress: "104.18.32.47", remotePort: 443, transport: .tcp, region: .usEast, latitude: 39.04, longitude: -77.49, flowCount: 4, isAnomalous: false),
            EgressFlowRow(pid: 5701, processName: "agy", remoteAddress: "142.250.190.78", remotePort: 443, transport: .tcp, region: .euWest, latitude: 52.37, longitude: 4.89, flowCount: 5, isAnomalous: false),
            EgressFlowRow(pid: 1204, processName: "git", remoteAddress: "140.82.114.4", remotePort: 22, transport: .tcp, region: .euCentral, latitude: 50.11, longitude: 8.68, flowCount: 2, isAnomalous: false),
            EgressFlowRow(pid: 2814, processName: "node", remoteAddress: "1.1.1.1", remotePort: 443, transport: .tcp, region: .apEast, latitude: 35.68, longitude: 139.69, flowCount: 3, isAnomalous: false),
        ]
        let regions: [EgressRegionSummary] = [
            EgressRegionSummary(region: .usWest, latitude: 37.77, longitude: -122.42, flowCount: 6, anomalyCount: 0),
            EgressRegionSummary(region: .usEast, latitude: 39.04, longitude: -77.49, flowCount: 4, anomalyCount: 0),
            EgressRegionSummary(region: .euWest, latitude: 52.37, longitude: 4.89, flowCount: 5, anomalyCount: 0),
            EgressRegionSummary(region: .euCentral, latitude: 50.11, longitude: 8.68, flowCount: 2, anomalyCount: 0),
            EgressRegionSummary(region: .apEast, latitude: 35.68, longitude: 139.69, flowCount: 3, anomalyCount: 0),
        ]
        let egress = EgressAtlasSnapshot(
            flows: flows, regions: regions,
            totalFlowCount: 20, uniqueEndpointCount: 5, regionCount: 5, anomalyCount: 0,
            state: .nominal, truncated: false, status: status
        )

        let snap = TelemetrySnapshot(
            monotonicNs: nowNs, wallUnixSeconds: 1_765_300_000,
            cpu: cpu, memory: mem, network: net, quantized: quant, host: host,
            processes: procs, power: power, storage: storage, aiQuotas: aiQuotas,
            networkRoute: route, codingAgents: agents, devPulse: devPulse,
            devPorts: devPorts, egressAtlas: egress
        )

        var cpuHist: [Double] = (0..<64).map { i -> Double in
            let x = Double(i)
            return 0.14 + 0.12 * Darwin.sin(x * 0.22) + 0.05 * Darwin.cos(x * 0.51)
        }
        cpuHist[cpuHist.count - 1] = 0.22
        let memHist: [Double] = (0..<64).map { i -> Double in 0.58 + 0.06 * (Double(i) / 64.0) }
        let rxHist: [Double] = (0..<64).map { i -> Double in 400_000.0 + 1_400_000.0 * abs(Darwin.sin(Double(i) * 0.19)) }
        let txHist: [Double] = (0..<64).map { i -> Double in 120_000.0 + 320_000.0 * abs(Darwin.cos(Double(i) * 0.27)) }
        let wattsHist: [Double] = (0..<64).map { i -> Double in -12.0 - 5.5 * abs(Darwin.sin(Double(i) * 0.17)) }
        let sysWattsHist: [Double] = wattsHist.map { abs($0) }
        let readHist: [Double] = (0..<64).map { i -> Double in 45_000_000.0 + 110_000_000.0 * abs(Darwin.sin(Double(i) * 0.23)) }
        let writeHist: [Double] = (0..<64).map { i -> Double in 20_000_000.0 + 55_000_000.0 * abs(Darwin.cos(Double(i) * 0.31)) }
        let rttHist: [Double] = (0..<64).map { i -> Double in 11.5 + 3.2 * Darwin.sin(Double(i) * 0.29) }

        return RenderFrame(
            snapshot: snap,
            cpuHistory: cpuHist, memoryHistory: memHist,
            netRxHistory: rxHist, netTxHistory: txHist,
            powerWattsHistory: wattsHist, powerSystemWattsHistory: sysWattsHist,
            diskReadHistory: readHist, diskWriteHistory: writeHist,
            netRttHistory: rttHist,
            packError: nil, ignoredProcessKeys: [],
            aiQuotasDisplay: aiQuotasDisplay
        )
    }
}
