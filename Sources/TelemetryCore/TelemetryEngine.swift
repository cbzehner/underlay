import Foundation

public final class TelemetryEngine {
    private let probe: SystemProbe
    private let processSampler: ProcessSampler?
    private var lastProcesses: ProcessSnapshot?
    private var lastCodingAgents: CodingAgentSnapshot?
    private var lastDevPulseFeed: RawDevPulseFeedSample?
    private var lastDevPulse: DevPulseSnapshot?
    private var lastDevPorts: DevPortsSnapshot?
    private var lastEgressAtlas: EgressAtlasSnapshot?
    private var lastPower: PowerSnapshot?
    private var lastStorage: StorageSnapshot?
    private var lastRawAIQuotas: (raw: RawAIQuotaSample, updatedNs: UInt64)?
    private var lastAIQuotas: AIQuotaSnapshot?
    private var lastNetworkRoute: NetworkRouteSnapshot?
    private var previousRouteCounters: (iface: String, rx: UInt64, tx: UInt64, errs: UInt64, timeNs: UInt64)?
    private var lastRttGeneratedAt: Double?
    private var sessionRxBytes: UInt64 = 0
    private var sessionTxBytes: UInt64 = 0
    private let maxGap: Double
    private let idleFloor: Double
    private var previousCPU: [CoreCPUTicks]?
    private var previousNetwork: (RawNetworkStats, UInt64)?
    private var previousBlockDevices: ([UInt64: RawBlockDeviceStats], UInt64)?
    private var cachedPurgeable: (bytes: UInt64, volumeUUID: String?, volumeName: String?)?
    private var lastHeadroom: StorageHeadroomLevel?
    public private(set) var cpuHistory: RingBuffer<Double>
    public private(set) var memoryHistory: RingBuffer<Double>
    public private(set) var netRxHistory: RingBuffer<Double>
    public private(set) var netTxHistory: RingBuffer<Double>
    public private(set) var powerWattsHistory: RingBuffer<Double>
    public private(set) var powerSystemWattsHistory: RingBuffer<Double>
    public private(set) var diskReadHistory: RingBuffer<Double>
    public private(set) var diskWriteHistory: RingBuffer<Double>
    public private(set) var netRttHistory: RingBuffer<Double>
    public private(set) var lastSnapshot: TelemetrySnapshot?
    /// Nil for ticks that did not sample agent events. Not part of exported telemetry.
    public private(set) var sampledHookStates: [String: AgentHookEventState]?
    public init(probe: SystemProbe, historyCapacity: Int = 120, maxSampleGapSeconds: Double = 60, networkIdleFloorBytesPerSec: Double = 1024, processSampler: ProcessSampler? = nil) {
        precondition(maxSampleGapSeconds.isFinite && maxSampleGapSeconds >= 0 && networkIdleFloorBytesPerSec.isFinite && networkIdleFloorBytesPerSec >= 0)
        self.probe = probe; self.processSampler = processSampler; maxGap = maxSampleGapSeconds; idleFloor = networkIdleFloorBytesPerSec
        cpuHistory = RingBuffer(capacity: historyCapacity); memoryHistory = RingBuffer(capacity: historyCapacity); netRxHistory = RingBuffer(capacity: historyCapacity); netTxHistory = RingBuffer(capacity: historyCapacity)
        powerWattsHistory = RingBuffer(capacity: historyCapacity); powerSystemWattsHistory = RingBuffer(capacity: historyCapacity)
        diskReadHistory = RingBuffer(capacity: historyCapacity); diskWriteHistory = RingBuffer(capacity: historyCapacity)
        netRttHistory = RingBuffer(capacity: historyCapacity)
    }
    public func sample(at monotonicNs: UInt64, wallUnixSeconds: Double? = nil) -> TelemetrySnapshot {
        sample(at: monotonicNs, wallUnixSeconds: wallUnixSeconds, capabilities: [.coreFast, .perCore, .network])
    }
    public func resetProcessBaselines() { processSampler?.reset(); lastProcesses = nil; lastCodingAgents = nil; lastDevPulse = nil; lastDevPulseFeed = nil }
    public func clearLastProcessSnapshot() { lastProcesses = nil }
    public func resetCodingAgentsBaselines() { processSampler?.resetCodingAgents(); lastCodingAgents = nil }
    public func resetDevPulseBaselines() { processSampler?.resetDevBuilds(); lastDevPulse = nil; lastDevPulseFeed = nil }
    public func resetDevPortsBaselines() { lastDevPorts = nil }
    public func resetEgressAtlasBaselines() { lastEgressAtlas = nil }
    public func resetPowerBaselines() { lastPower = nil }
    public func resetStorageBaselines() {
        lastStorage = nil
        previousBlockDevices = nil
        cachedPurgeable = nil
        lastHeadroom = nil
    }
    public func resetAIQuotasBaselines() {
        lastRawAIQuotas = nil
        lastAIQuotas = nil
    }
    public func resetNetworkRouteBaselines() {
        lastNetworkRoute = nil
        previousRouteCounters = nil
        lastRttGeneratedAt = nil
        netRttHistory = RingBuffer(capacity: netRttHistory.capacity)
    }
    public func clearPurgeableCache() {
        cachedPurgeable = nil
        if var snap = lastStorage {
            snap.purgeableBytes = nil
            snap.nonPurgeableUsedBytes = snap.usedBytes
            snap.availableBytes = snap.freeBytes
            snap.availableFraction = snap.freeFraction
            lastStorage = snap
        }
    }
    public func sample(
        at monotonicNs: UInt64, wallUnixSeconds: Double? = nil,
        capabilities: SampleCapabilities, isOnBattery: Bool = false
    ) -> TelemetrySnapshot {
        let raw = probe.readSample(capabilities: capabilities)
        sampledHookStates = capabilities.contains(.codingAgents)
            ? CodingAgentProbeLogic.notableHookStates(sample: raw.agentEventFeed, wallUnixSeconds: wallUnixSeconds)
            : nil
        if (capabilities.contains(.processes) || capabilities.contains(.codingAgents) || capabilities.contains(.devPulse)), let processSampler {
            let result = processSampler.sampleWithExtras(
                at: monotonicNs,
                hostTicks: raw.cpuTicks,
                isOnBattery: isOnBattery,
                includeCodingAgents: capabilities.contains(.codingAgents),
                includeDevBuilds: capabilities.contains(.devPulse),
                hookFeedSample: capabilities.contains(.codingAgents) ? raw.agentEventFeed : nil,
                wallUnixSeconds: wallUnixSeconds
            )
            if capabilities.contains(.processes) {
                lastProcesses = result.processes
            }
            if capabilities.contains(.codingAgents) {
                lastCodingAgents = result.codingAgents
            }
            if capabilities.contains(.devPulse) {
                lastDevPulseFeed = raw.devPulseFeed
                lastDevPulse = DevPulseProbeLogic.summarize(
                    groupedBuilds: result.groupedBuilds ?? [],
                    displayLimit: 16,
                    processStatus: result.processes.status,
                    isBaseline: result.processes.isBaseline,
                    feedSample: raw.devPulseFeed,
                    wallUnixSeconds: wallUnixSeconds
                )
            }
        } else if capabilities.contains(.codingAgents), let hookFeed = raw.agentEventFeed {
            lastCodingAgents = CodingAgentProbeLogic.summarizeFleet(
                entries: [],
                displayLimit: 16,
                processStatus: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs),
                isBaseline: false,
                hookFeedSample: hookFeed,
                wallUnixSeconds: wallUnixSeconds
            )
        }
        var processes = lastProcesses
        if !capabilities.contains(.processes), var cached = processes,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            processes = cached
        }
        var codingAgents = lastCodingAgents
        if !capabilities.contains(.codingAgents), var cached = codingAgents,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            codingAgents = cached
        }
        var devPulse = lastDevPulse
        if !capabilities.contains(.devPulse), var cached = devPulse {
            if let feedSample = lastDevPulseFeed {
                let evalFeed = DevPulseProbeLogic.evaluateFeed(sample: feedSample, wallUnixSeconds: wallUnixSeconds)
                cached.feedFreshness = evalFeed.freshness
                cached.containerRuntime = evalFeed.feed?.containerRuntime
                cached.runningContainers = evalFeed.feed?.runningContainers
                cached.containerMemBytes = evalFeed.feed?.containerMemBytes
                cached.worktreeCount = evalFeed.feed?.worktreeCount
                cached.dirtyWorktreeCount = evalFeed.feed?.dirtyWorktreeCount
            }
            if cached.status.freshness == .live,
               let updated = cached.status.updatedMonotonicNs,
               monotonicNs > updated,
               Double(monotonicNs - updated) / 1e9 > maxGap {
                cached.status.freshness = .stale
            }
            devPulse = cached
        }
        if capabilities.contains(.devPorts) {
            lastDevPorts = SocketProbeLogic.buildSnapshot(raw: raw.socketScan, displayLimit: 16, monotonicNs: monotonicNs)
        }
        var devPorts = lastDevPorts
        if !capabilities.contains(.devPorts), var cached = devPorts,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            devPorts = cached
        }
        if capabilities.contains(.egressAtlas) {
            lastEgressAtlas = EgressAtlasProbeLogic.buildSnapshot(raw: raw.socketScan, displayLimit: 16, monotonicNs: monotonicNs)
        }
        var egressAtlas = lastEgressAtlas
        if !capabilities.contains(.egressAtlas), var cached = egressAtlas,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            egressAtlas = cached
        }
        if capabilities.contains(.power) {
            if let rawPower = raw.power {
                let snap = PowerProbeLogic.buildSnapshot(raw: rawPower, monotonicNs: monotonicNs, wallUnixSeconds: wallUnixSeconds)
                lastPower = snap
                if let w = snap.batteryWatts { powerWattsHistory.append(w) }
                if let sw = snap.systemWatts { powerSystemWattsHistory.append(sw) }
            } else {
                lastPower = PowerSnapshot(
                    source: .unknown, hasBattery: false, isCharging: false, isCharged: false, isLowPowerMode: false,
                    thermalLevel: .nominal, sleepAssertions: [],
                    status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
                )
            }
        }
        var power = lastPower
        if !capabilities.contains(.power), var cached = power,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            power = cached
        }
        if capabilities.contains(.storage) {
            if let rawStorage = raw.storage {
                let spaceAvailable: Bool
                var volumeName = cachedPurgeable?.volumeName ?? "Volume"
                var volumeUUID: String?
                var totalBytes: UInt64 = 0
                var usedBytes: UInt64 = 0
                var nonPurgeableUsedBytes: UInt64 = 0
                var freeBytes: UInt64 = 0
                var effectivePurgeable: UInt64?
                var availableBytes: UInt64 = 0
                var usedFraction = 0.0
                var freeFraction = 0.0
                var availableFraction = 0.0
                var headroom: StorageHeadroomLevel?

                if let sp = rawStorage.space, sp.totalBytes > 0 {
                    spaceAvailable = true
                    totalBytes = sp.totalBytes
                    freeBytes = min(sp.freeBytes, sp.totalBytes)
                    usedBytes = totalBytes - freeBytes
                    volumeUUID = sp.volumeUUID ?? cachedPurgeable?.volumeUUID
                    if let name = sp.volumeName, !name.isEmpty {
                        volumeName = StorageProbeLogic.sanitize(name)
                    }
                    if let prevUUID = cachedPurgeable?.volumeUUID, let newUUID = sp.volumeUUID, prevUUID != newUUID {
                        cachedPurgeable = nil
                        lastHeadroom = nil
                    }
                    if capabilities.contains(.storagePurgeable) {
                        if let p = sp.purgeableBytes {
                            cachedPurgeable = (bytes: p, volumeUUID: sp.volumeUUID, volumeName: sp.volumeName)
                        } else {
                            // Failed purgeable refresh clears stale estimate so we never overstate headroom.
                            cachedPurgeable = nil
                        }
                    }
                    if let cachedP = cachedPurgeable?.bytes {
                        let clampedP = min(cachedP, usedBytes)
                        effectivePurgeable = clampedP
                        nonPurgeableUsedBytes = usedBytes - clampedP
                        availableBytes = min(totalBytes, freeBytes &+ clampedP)
                    } else {
                        effectivePurgeable = nil
                        nonPurgeableUsedBytes = usedBytes
                        availableBytes = freeBytes
                    }
                    usedFraction = min(1, max(0, Double(usedBytes) / Double(totalBytes)))
                    freeFraction = min(1, max(0, Double(freeBytes) / Double(totalBytes)))
                    availableFraction = min(1, max(0, Double(availableBytes) / Double(totalBytes)))
                    headroom = StorageProbeLogic.evaluateHeadroom(freeBytes: freeBytes, totalBytes: totalBytes, previous: lastHeadroom)
                    lastHeadroom = headroom
                } else {
                    spaceAvailable = false
                    cachedPurgeable = nil
                    lastHeadroom = nil
                }

                let ioAvailable: Bool
                var isIOBaseline = true
                var readRate = 0.0, writeRate = 0.0, readIOPS = 0.0, writeIOPS = 0.0
                var deviceCount = 0
                var primaryDeviceName = ""

                if let devices = rawStorage.devices {
                    ioAvailable = true
                    deviceCount = devices.count
                    if let internalDev = devices.first(where: { $0.isInternal && !$0.name.isEmpty }) {
                        primaryDeviceName = internalDev.name
                    } else if let anyNamed = devices.first(where: { !$0.name.isEmpty }) {
                        primaryDeviceName = anyNamed.name
                    }
                    var currentMap: [UInt64: RawBlockDeviceStats] = [:]
                    currentMap.reserveCapacity(devices.count)
                    for d in devices { currentMap[d.entryID] = d }

                    if let (prevMap, prevTime) = previousBlockDevices, monotonicNs > prevTime {
                        let dt = Double(monotonicNs - prevTime) / 1e9
                        if dt <= maxGap {
                            var dReadBytes: UInt64 = 0, dWriteBytes: UInt64 = 0
                            var dReadOps: UInt64 = 0, dWriteOps: UInt64 = 0
                            var comparable = 0
                            for (id, cur) in currentMap {
                                guard let old = prevMap[id],
                                      cur.readBytes >= old.readBytes,
                                      cur.writeBytes >= old.writeBytes,
                                      cur.readOps >= old.readOps,
                                      cur.writeOps >= old.writeOps else {
                                    continue
                                }
                                comparable += 1
                                dReadBytes &+= (cur.readBytes - old.readBytes)
                                dWriteBytes &+= (cur.writeBytes - old.writeBytes)
                                dReadOps &+= (cur.readOps - old.readOps)
                                dWriteOps &+= (cur.writeOps - old.writeOps)
                            }
                            if comparable > 0 || currentMap.isEmpty {
                                isIOBaseline = false
                                readRate = Double(dReadBytes) / dt
                                writeRate = Double(dWriteBytes) / dt
                                readIOPS = Double(dReadOps) / dt
                                writeIOPS = Double(dWriteOps) / dt
                            }
                        }
                    }
                    previousBlockDevices = (currentMap, monotonicNs)
                    if !isIOBaseline {
                        diskReadHistory.append(readRate)
                        diskWriteHistory.append(writeRate)
                    }
                } else {
                    ioAvailable = false
                    previousBlockDevices = nil
                }

                let freshness: SampleFreshness
                if !ioAvailable && !spaceAvailable {
                    freshness = .unavailable
                } else if !spaceAvailable && isIOBaseline {
                    freshness = .baseline
                } else {
                    freshness = .live
                }
                lastStorage = StorageSnapshot(
                    volumeName: volumeName,
                    volumeUUID: volumeUUID,
                    totalBytes: totalBytes,
                    usedBytes: usedBytes,
                    nonPurgeableUsedBytes: nonPurgeableUsedBytes,
                    freeBytes: freeBytes,
                    purgeableBytes: effectivePurgeable,
                    availableBytes: availableBytes,
                    usedFraction: usedFraction,
                    freeFraction: freeFraction,
                    availableFraction: availableFraction,
                    headroom: headroom,
                    readBytesPerSec: readRate,
                    writeBytesPerSec: writeRate,
                    readIOPS: readIOPS,
                    writeIOPS: writeIOPS,
                    deviceCount: deviceCount,
                    primaryDeviceName: primaryDeviceName,
                    isIOBaseline: isIOBaseline,
                    ioAvailable: ioAvailable,
                    spaceAvailable: spaceAvailable,
                    status: DomainStatus(freshness: freshness, updatedMonotonicNs: monotonicNs)
                )
            } else {
                previousBlockDevices = nil
                cachedPurgeable = nil
                lastHeadroom = nil
                lastStorage = StorageSnapshot(
                    volumeName: "Volume",
                    totalBytes: 0, usedBytes: 0, nonPurgeableUsedBytes: 0,
                    freeBytes: 0, purgeableBytes: nil, availableBytes: 0,
                    usedFraction: 0, freeFraction: 0, availableFraction: 0,
                    headroom: nil, isIOBaseline: true, ioAvailable: false, spaceAvailable: false,
                    status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
                )
            }
        }
        var storage = lastStorage
        if !capabilities.contains(.storage), var cached = storage,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            storage = cached
        }
        if capabilities.contains(.aiQuotas) {
            let rawAI = raw.aiQuotas ?? .missing
            lastRawAIQuotas = (rawAI, monotonicNs)
            lastAIQuotas = AIQuotaProbeLogic.buildSnapshot(
                raw: rawAI,
                monotonicNs: monotonicNs,
                wallUnixSeconds: wallUnixSeconds
            )
        }
        var aiQuotas = lastAIQuotas
        if !capabilities.contains(.aiQuotas), let cachedRaw = lastRawAIQuotas {
            // Re-evaluate wall-time TTL staleness and reset countdowns even between feed polls.
            var rebuilt = AIQuotaProbeLogic.buildSnapshot(
                raw: cachedRaw.raw,
                monotonicNs: cachedRaw.updatedNs,
                wallUnixSeconds: wallUnixSeconds
            )
            if rebuilt.status.freshness == .live,
               monotonicNs > cachedRaw.updatedNs,
               Double(monotonicNs - cachedRaw.updatedNs) / 1e9 > maxGap {
                rebuilt.status.freshness = .stale
                rebuilt.burnState = .stale
            }
            aiQuotas = rebuilt
        }
        if capabilities.contains(.networkRoute) {
            if let rawRoute = raw.networkRoute {
                var errorsPerSec = 0.0
                var isErrorBaseline = true
                if let primary = rawRoute.primary {
                    let totalErrs = primary.rxErrors &+ primary.txErrors &+ primary.rxDrops
                    if let prev = previousRouteCounters, prev.iface == primary.name, monotonicNs > prev.timeNs {
                        let dt = Double(monotonicNs - prev.timeNs) / 1e9
                        if dt <= maxGap {
                            if primary.rxBytes >= prev.rx { sessionRxBytes &+= (primary.rxBytes - prev.rx) }
                            if primary.txBytes >= prev.tx { sessionTxBytes &+= (primary.txBytes - prev.tx) }
                            if totalErrs >= prev.errs {
                                errorsPerSec = Double(totalErrs - prev.errs) / dt
                                isErrorBaseline = false
                            }
                        }
                    }
                    previousRouteCounters = (primary.name, primary.rxBytes, primary.txBytes, totalErrs, monotonicNs)
                } else {
                    previousRouteCounters = nil
                }

                let rtt = NetworkRouteProbeLogic.evaluateRTT(sample: rawRoute.rttFeed, wallUnixSeconds: wallUnixSeconds)
                let tunnelInfo = NetworkRouteProbeLogic.classifyTunnel(primaryName: rawRoute.primary?.name, tunnels: rawRoute.tunnels)
                let linkState = NetworkRouteProbeLogic.classifyLinkState(
                    primary: rawRoute.primary,
                    dnsCount: rawRoute.dnsServers.count,
                    errorsPerSec: errorsPerSec,
                    isErrorBaseline: isErrorBaseline,
                    rttMs: rtt.rttMs,
                    lossFraction: rtt.lossFraction,
                    rttFreshness: rtt.freshness
                )
                var rttGeneratedAt: Double? = nil
                if case .loaded(let feed) = rawRoute.rttFeed {
                    rttGeneratedAt = feed.generatedAtUnixSeconds
                }
                if linkState != .offline, rtt.freshness == .live, let ms = rtt.rttMs,
                   let genAt = rttGeneratedAt {
                    if lastRttGeneratedAt != genAt {
                        lastRttGeneratedAt = genAt
                        netRttHistory.append(ms)
                    }
                }
                let speedMbps: Double? = (rawRoute.primary?.baudrateBitsPerSec ?? 0) > 0
                    ? Double(rawRoute.primary!.baudrateBitsPerSec) / 1_000_000.0
                    : nil
                let mtu: UInt32? = (rawRoute.primary?.mtu ?? 0) > 0 ? rawRoute.primary?.mtu : nil

                lastNetworkRoute = NetworkRouteSnapshot(
                    linkState: linkState,
                    interfaceName: rawRoute.primary?.name ?? "none",
                    hardwareKind: rawRoute.primary?.hardwareKind ?? "--",
                    mtu: mtu,
                    linkSpeedMbps: speedMbps,
                    gateway: rawRoute.gateway,
                    primaryDns: rawRoute.dnsServers.first,
                    dnsCount: rawRoute.dnsServers.count,
                    dnsServers: rawRoute.dnsServers,
                    hasProxy: rawRoute.hasProxy,
                    tunnelMode: tunnelInfo.mode,
                    vpnInterface: tunnelInfo.active?.interfaceName,
                    vpnServiceName: tunnelInfo.active?.serviceName,
                    vpnCount: rawRoute.tunnels.count,
                    errorsPerSec: errorsPerSec,
                    isErrorBaseline: isErrorBaseline,
                    sessionRxBytes: sessionRxBytes,
                    sessionTxBytes: sessionTxBytes,
                    rttMs: rtt.rttMs,
                    jitterMs: rtt.jitterMs,
                    lossFraction: rtt.lossFraction,
                    rttTarget: rtt.target,
                    rttFreshness: rtt.freshness,
                    rttGeneratedAtUnixSeconds: rttGeneratedAt,
                    status: DomainStatus(freshness: .live, updatedMonotonicNs: monotonicNs)
                )
            } else {
                previousRouteCounters = nil
                lastNetworkRoute = NetworkRouteSnapshot(
                    linkState: .unavailable,
                    status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: monotonicNs)
                )
            }
        }
        var networkRoute = lastNetworkRoute
        if !capabilities.contains(.networkRoute), var cached = networkRoute,
           cached.status.freshness == .live,
           let updated = cached.status.updatedMonotonicNs,
           monotonicNs > updated,
           Double(monotonicNs - updated) / 1e9 > maxGap {
            cached.status.freshness = .stale
            networkRoute = cached
        }
        let sampleCPU = capabilities.contains(.coreFast) || capabilities.contains(.perCore)
        let cpu: CPUSnapshot
        if sampleCPU {
            var perCore = capabilities.contains(.perCore) ? [Double](repeating: 0, count: raw.cpuTicks.count) : []
            var user: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0
            if let previous = previousCPU, previous.count == raw.cpuTicks.count {
                for (index, pair) in zip(previous, raw.cpuTicks).enumerated() {
                    let (p, c) = pair
                    let u = UInt64(c.user &- p.user) + UInt64(c.nice &- p.nice)
                    let s = UInt64(c.system &- p.system), i = UInt64(c.idle &- p.idle)
                    let total = u + s + i
                    if capabilities.contains(.perCore), total > 0 { perCore[index] = Double(u + s) / Double(total) }
                    user += u; system += s; idle += i
                }
            }
            previousCPU = raw.cpuTicks
            let total = user + system + idle
            cpu = CPUSnapshot(totalBusy: total == 0 ? 0 : min(1, Double(user + system) / Double(total)), user: total == 0 ? 0 : Double(user) / Double(total), system: total == 0 ? 0 : Double(system) / Double(total), idle: total == 0 ? 1 : Double(idle) / Double(total), perCoreBusy: perCore, perfLevels: raw.perfLevels)
            cpuHistory.append(cpu.totalBusy)
        } else {
            cpu = lastSnapshot?.cpu ?? CPUSnapshot(totalBusy: 0, user: 0, system: 0, idle: 1, perCoreBusy: [], perfLevels: raw.perfLevels)
        }

        let memory: MemorySnapshot
        if capabilities.contains(.coreFast) {
            let m = raw.memory
            let app = (m.internalPages > m.purgeablePages ? m.internalPages - m.purgeablePages : 0) &* m.pageSize
            let wired = m.wiredPages &* m.pageSize, compressed = m.compressorPages &* m.pageSize
            let used = app &+ wired &+ compressed
            memory = MemorySnapshot(pressure: m.pressure, totalBytes: m.totalBytes, usedBytes: used, appBytes: app, wiredBytes: wired, compressedBytes: compressed, cachedFilesBytes: (m.externalPages &+ m.purgeablePages) &* m.pageSize, swapUsedBytes: m.swapUsedBytes, swapTotalBytes: m.swapTotalBytes, pageSize: m.pageSize, usedFraction: m.totalBytes == 0 ? 0 : min(1, max(0, Double(used) / Double(m.totalBytes))))
            memoryHistory.append(memory.usedFraction)
        } else {
            memory = lastSnapshot?.memory ?? MemorySnapshot(pressure: .unknown, totalBytes: raw.memory.totalBytes, usedBytes: 0, appBytes: 0, wiredBytes: 0, compressedBytes: 0, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: raw.memory.pageSize, usedFraction: 0)
        }

        var network: NetworkSnapshot
        if capabilities.contains(.network) {
            network = NetworkSnapshot(interfaceName: raw.network?.interfaceName ?? "none", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: true)
            if let current = raw.network {
                if let (previous, time) = previousNetwork, monotonicNs > time, previous.interfaceName == current.interfaceName, current.rxBytes >= previous.rxBytes, current.txBytes >= previous.txBytes {
                    let dt = Double(monotonicNs - time) / 1e9
                    if dt <= maxGap {
                        network.rxBytesPerSec = Double(current.rxBytes - previous.rxBytes) / dt
                        network.txBytesPerSec = Double(current.txBytes - previous.txBytes) / dt
                        network.isBaseline = false
                    }
                }
                previousNetwork = (current, monotonicNs)
            } else { previousNetwork = nil }
            netRxHistory.append(network.rxBytesPerSec)
            netTxHistory.append(network.txBytesPerSec)
        } else {
            network = lastSnapshot?.network ?? NetworkSnapshot(interfaceName: "none", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: true)
        }

        func kb(_ rate: Double) -> Int {
            guard rate >= idleFloor else { return 0 }
            let value = (rate / 1024).rounded()
            return value >= Double(Int.max) ? Int.max : Int(value)
        }
        let quantized = QuantizedTelemetry(cpuPercent: Int((cpu.totalBusy * 100).rounded()), memoryPercent: Int((memory.usedFraction * 100).rounded()), memoryPressure: memory.pressure, networkInterface: network.interfaceName, rxKBPerSec: kb(network.rxBytesPerSec), txKBPerSec: kb(network.txBytesPerSec))
        let snapshot = TelemetrySnapshot(
            monotonicNs: monotonicNs, wallUnixSeconds: wallUnixSeconds,
            cpu: cpu, memory: memory, network: network, quantized: quantized, host: raw.host,
            processes: processes, power: power, storage: storage, aiQuotas: aiQuotas,
            networkRoute: networkRoute, codingAgents: codingAgents, devPulse: devPulse,
            devPorts: devPorts, egressAtlas: egressAtlas
        )
        lastSnapshot = snapshot
        return snapshot
    }
}
