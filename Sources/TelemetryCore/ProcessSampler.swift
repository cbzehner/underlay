import Foundation
import Darwin

@_silgen_name("proc_listallpids")
private func underlay_listallpids(_ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32
@_silgen_name("proc_name")
private func underlay_proc_name(_ pid: Int32, _ buffer: UnsafeMutableRawPointer, _ size: UInt32) -> Int32
@_silgen_name("proc_pidpath")
private func underlay_proc_pidpath(_ pid: Int32, _ buffer: UnsafeMutableRawPointer, _ size: UInt32) -> Int32

public final class DarwinProcessProbe: ProcessProbe {
    private var pids = [Int32](repeating: 0, count: 1024)
    public init() {}
    public func listPIDs() -> [Int32] {
        while true {
            let count = pids.withUnsafeMutableBytes { underlay_listallpids($0.baseAddress, Int32($0.count)) }
            guard count >= 0 else { return [] }
            if Int(count) < pids.count || pids.count >= 65_536 {
                return Array(pids.prefix(min(Int(count), pids.count)))
            }
            pids = [Int32](repeating: 0, count: min(pids.count * 2, 65_536))
        }
    }
    public func readUsage(pid: Int32) -> ProcessReadResult {
        var info = rusage_info_v4()
        var err: Int32 = 0
        let result = withUnsafeMutablePointer(to: &info) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rptr in
                let rc = proc_pid_rusage(pid, RUSAGE_INFO_V4, rptr)
                if rc != 0 { err = errno }
                return rc
            }
        }
        guard result == 0 else {
            switch err { case EPERM: return .denied; case ESRCH: return .exited; default: return .unavailable }
        }
        return .usage(RawProcessUsage(
            startAbstime: info.ri_proc_start_abstime,
            userTime: info.ri_user_time,
            systemTime: info.ri_system_time,
            footprintBytes: info.ri_phys_footprint,
            pkgIdleWakeups: info.ri_pkg_idle_wkups,
            diskReadBytes: info.ri_diskio_bytesread,
            diskWriteBytes: info.ri_diskio_byteswritten
        ))
    }
    public func name(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = buffer.withUnsafeMutableBytes { underlay_proc_name(pid, $0.baseAddress!, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
    public func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = buffer.withUnsafeMutableBytes { underlay_proc_pidpath(pid, $0.baseAddress!, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
    public func parentPid(pid: Int32) -> Int32? {
        Self.procInfo(pid: pid)?.kp_eproc.e_ppid
    }
    public func ownerUID(pid: Int32) -> uid_t? {
        Self.ownerUID(pid: pid)
    }
    /// Reads only the kernel-cached current working directory string via `PROC_PIDVNODEPATHINFO`.
    /// Never calls `stat()`, `lstat()`, or `open()` on the path (zero TCC risk).
    public func workingDirectoryPath(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let expectedSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let rc = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, expectedSize)
        guard rc == expectedSize else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            let len = raw.firstIndex(of: 0) ?? raw.count
            guard len > 0 else { return nil }
            return String(decoding: raw[0..<len], as: UTF8.self)
        }
    }
    /// Fetches `KERN_PROCARGS2` and decodes at most `maxArgs` `argv` entries, never parsing or
    /// retaining `envp`, and zeroes the temporary kernel buffer before returning.
    public func argvPrefix(pid: Int32, maxArgs: Int) -> [String] {
        guard maxArgs > 0 else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        let rcSize = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, UInt32(buf.count), nil, &size, nil, 0)
        }
        guard rcSize == 0, size > 4, size <= 262_144 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        defer {
            bytes.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress, raw.count > 0 {
                    _ = memset_s(base, raw.count, 0, raw.count)
                }
            }
        }
        var actualSize = size
        let rcRead = mib.withUnsafeMutableBufferPointer { buf in
            bytes.withUnsafeMutableBytes { out in
                sysctl(buf.baseAddress, UInt32(buf.count), out.baseAddress, &actualSize, nil, 0)
            }
        }
        guard rcRead == 0, actualSize > 4 else { return [] }
        return CodingAgentProbeLogic.parseArgvPrefix(from: bytes, count: actualSize, maxArgs: maxArgs)
    }
    public func currentAbsoluteTime() -> UInt64 {
        mach_absolute_time()
    }
    public static func ownerUID(pid: Int32) -> uid_t? {
        procInfo(pid: pid)?.kp_eproc.e_ucred.cr_uid
    }
    public static func verifyStartAbstime(pid: Int32, expected: UInt64) -> Bool {
        guard case .usage(let u) = DarwinProcessProbe().readUsage(pid: pid) else { return false }
        return u.startAbstime == expected
    }
    private static func procInfo(pid: Int32) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let rc = mib.withUnsafeMutableBufferPointer { buf in
            sysctl(buf.baseAddress, UInt32(buf.count), &info, &size, nil, 0)
        }
        guard rc == 0, size == MemoryLayout<kinfo_proc>.size else { return nil }
        return info
    }
    public static func timebase() -> (numer: UInt32, denom: UInt32) {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return (1, 1) }
        return (info.numer, info.denom)
    }
}

public final class ProcessSampler {
    private struct RunawayTracker {
        var hotSec: Double = 0
        var coolSec: Double = 0
        var wakeSec: Double = 0
        var wakeCoolSec: Double = 0
        var hotTicks: Int = 0
        var flag: ProcessFlag = .none
    }

    private enum CachedAgentClassification {
        case foreignUID
        case nonAgent(processName: String, retryAfterNs: UInt64?, retriesRemaining: Int)
        case agent(CodingAgentKind, processName: String, isWrapper: Bool)
    }

    private enum CachedToolchainClassification {
        case foreignUID
        case nonToolchain(processName: String)
        case toolchain(String, processName: String)
    }

    private static let runtimeRetryDelayNs: UInt64 = 30_000_000_000
    private static let maxRuntimeRetries = 3

    private let probe: ProcessProbe
    private let scale: Double
    private let maxGap: Double
    private let limit: Int
    private let selfPid: Int32
    private let effectiveUID: uid_t?
    private var previous: [ProcessKey: RawProcessUsage] = [:]
    private var names: [ProcessKey: String] = [:]
    private var trackers: [ProcessKey: RunawayTracker] = [:]
    private var pathCache: [ProcessKey: String?] = [:]
    private var agentClassificationCache: [ProcessKey: CachedAgentClassification] = [:]
    private var agentLastActiveNs: [ProcessKey: UInt64] = [:]
    private var toolchainClassificationCache: [ProcessKey: CachedToolchainClassification] = [:]
    private var lastTime: UInt64?
    private var lastHostTicks: [CoreCPUTicks]?

    public init(probe: ProcessProbe, timebaseNumer: UInt32, timebaseDenom: UInt32, maxSampleGapSeconds: Double, topLimit: Int = 16, selfPid: Int32 = getpid(), effectiveUID: uid_t? = geteuid()) {
        precondition(timebaseNumer > 0 && timebaseDenom > 0 && maxSampleGapSeconds.isFinite && maxSampleGapSeconds >= 0 && topLimit >= 0 && topLimit <= 40)
        self.probe = probe; scale = Double(timebaseNumer) / Double(timebaseDenom); maxGap = maxSampleGapSeconds; limit = topLimit; self.selfPid = selfPid; self.effectiveUID = effectiveUID
    }
    public func reset() {
        previous.removeAll(); names.removeAll(); trackers.removeAll(); pathCache.removeAll()
        agentClassificationCache.removeAll(); agentLastActiveNs.removeAll()
        toolchainClassificationCache.removeAll()
        lastTime = nil; lastHostTicks = nil
    }
    public func resetCodingAgents() {
        agentClassificationCache.removeAll()
        agentLastActiveNs.removeAll()
    }
    public func resetDevBuilds() {
        toolchainClassificationCache.removeAll()
    }

    private static func isOrphanExecutable(_ path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        if path.contains(".app/Contents/") || path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/") || path.hasPrefix("/Library/") {
            return false
        }
        return true
    }

    private static func sanitize(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
    }

    public func sample(at monotonicNs: UInt64, hostTicks: [CoreCPUTicks], isOnBattery: Bool = false) -> ProcessSnapshot {
        sampleWithAgents(at: monotonicNs, hostTicks: hostTicks, isOnBattery: isOnBattery, includeCodingAgents: false).processes
    }

    public func sampleWithAgents(
        at monotonicNs: UInt64,
        hostTicks: [CoreCPUTicks],
        isOnBattery: Bool = false,
        includeCodingAgents: Bool
    ) -> (processes: ProcessSnapshot, codingAgents: CodingAgentSnapshot?) {
        let res = sampleWithExtras(
            at: monotonicNs, hostTicks: hostTicks, isOnBattery: isOnBattery,
            includeCodingAgents: includeCodingAgents, includeDevBuilds: false
        )
        return (res.processes, res.codingAgents)
    }

    public func sampleWithExtras(
        at monotonicNs: UInt64,
        hostTicks: [CoreCPUTicks],
        isOnBattery: Bool = false,
        includeCodingAgents: Bool,
        includeDevBuilds: Bool,
        hookFeedSample: RawAgentEventFeedSample? = nil,
        wallUnixSeconds: Double? = nil
    ) -> (processes: ProcessSnapshot, codingAgents: CodingAgentSnapshot?, groupedBuilds: [DevBuildRow]?) {
        let dt: Double? = lastTime.flatMap { monotonicNs > $0 ? Double(monotonicNs - $0) / 1e9 : nil }
        let baseline = dt == nil || dt! > maxGap
        if baseline {
            previous.removeAll(); lastHostTicks = nil
            trackers.removeAll()
        }
        let nowAbs = probe.currentAbsoluteTime()
        let minRunawaySec: Double = isOnBattery ? 180.0 : 300.0
        var current: [ProcessKey: RawProcessUsage] = [:]
        var rows: [ProcessRow] = []
        var denied = 0

        for pid in Set(probe.listPIDs()).sorted() where pid > 0 {
            switch probe.readUsage(pid: pid) {
            case .denied: denied += 1
            case .exited, .unavailable: break
            case .usage(let usage):
                let key = ProcessKey(pid: pid, startAbstime: usage.startAbstime)
                current[key] = usage
                var cpu = 0.0
                var wakeRate = 0.0
                var diskReadRate = 0.0
                var diskWriteRate = 0.0
                if !baseline, let old = previous[key], usage.userTime >= old.userTime, usage.systemTime >= old.systemTime {
                    let delta = Double(usage.userTime - old.userTime) + Double(usage.systemTime - old.systemTime)
                    cpu = delta * scale / (dt! * 1e9) * 100
                    if usage.pkgIdleWakeups >= old.pkgIdleWakeups {
                        wakeRate = Double(usage.pkgIdleWakeups - old.pkgIdleWakeups) / dt!
                    }
                    if usage.diskReadBytes >= old.diskReadBytes {
                        diskReadRate = Double(usage.diskReadBytes - old.diskReadBytes) / dt!
                    }
                    if usage.diskWriteBytes >= old.diskWriteBytes {
                        diskWriteRate = Double(usage.diskWriteBytes - old.diskWriteBytes) / dt!
                    }
                }
                let awakeAgeSec = nowAbs > usage.startAbstime ? Double(nowAbs - usage.startAbstime) * scale / 1e9 : 0
                let lifetimeCpuSec = (Double(usage.userTime) + Double(usage.systemTime)) * scale / 1e9
                let lifetimeAvgCorePct = awakeAgeSec >= 1.0 ? (lifetimeCpuSec / awakeAgeSec) * 100.0 : 0.0

                var tracker = trackers[key] ?? RunawayTracker()
                if !baseline, let stepDt = dt, pid != selfPid, pid != 1 {
                    let isCpuFlagged = (tracker.flag == .highCpu || tracker.flag == .orphanCpu)
                    if isCpuFlagged {
                        if cpu < 25.0 {
                            tracker.coolSec += stepDt
                            if tracker.coolSec >= 30.0 {
                                tracker.flag = .none
                                tracker.hotSec = 0
                                tracker.hotTicks = 0
                                tracker.coolSec = 0
                            }
                        } else {
                            tracker.coolSec = 0
                            if cpu >= 65.0 { tracker.hotSec += stepDt }
                        }
                    } else {
                        // Lane A1: instant historical runaway detection (catches already-spinning long-running processes on Tick 2)
                        if cpu >= 65.0 { tracker.hotTicks += 1 } else { tracker.hotTicks = 0 }
                        let historicalHit = tracker.hotTicks >= 2 && awakeAgeSec >= minRunawaySec && lifetimeAvgCorePct >= 50.0

                        // Lane A2: live leaky-bucket sustained CPU
                        if cpu >= 65.0 {
                            tracker.hotSec += stepDt
                        } else if cpu < 35.0 {
                            tracker.hotSec = max(0, tracker.hotSec - 2.0 * stepDt)
                        }

                        if historicalHit {
                            tracker.flag = .highCpu
                            tracker.hotSec = max(tracker.hotSec, awakeAgeSec)
                            tracker.coolSec = 0
                        } else if tracker.hotSec >= minRunawaySec {
                            tracker.flag = .highCpu
                            tracker.coolSec = 0
                        }
                    }

                    // Lane B: battery-only idle wakeup storms
                    if !isOnBattery {
                        tracker.wakeSec = 0
                        tracker.wakeCoolSec = 0
                        if tracker.flag == .wakeups { tracker.flag = .none }
                    } else if tracker.flag == .wakeups {
                        if wakeRate < 150.0 {
                            tracker.wakeCoolSec += stepDt
                            if tracker.wakeCoolSec >= 30.0 {
                                tracker.flag = .none
                                tracker.wakeSec = 0
                                tracker.wakeCoolSec = 0
                            }
                        } else {
                            tracker.wakeCoolSec = 0
                        }
                    } else {
                        if wakeRate >= 300.0 && cpu >= 3.0 {
                            tracker.wakeSec += stepDt
                            tracker.wakeCoolSec = 0
                        } else {
                            tracker.wakeSec = max(0, tracker.wakeSec - 2.0 * stepDt)
                        }
                        if tracker.flag == .none && tracker.wakeSec >= 120.0 {
                            tracker.flag = .wakeups
                        }
                    }
                    trackers[key] = tracker
                }

                var path: String?
                var ppid: Int32?
                if tracker.flag != .none {
                    if let cachedPath = pathCache[key] {
                        path = cachedPath
                    } else {
                        let fetchedPath = probe.executablePath(pid: pid).map(Self.sanitize)
                        pathCache[key] = fetchedPath
                        path = fetchedPath
                    }
                    ppid = probe.parentPid(pid: pid)
                    if tracker.flag == .highCpu && ppid == 1 && Self.isOrphanExecutable(path) {
                        tracker.flag = .orphanCpu
                        trackers[key] = tracker
                    }
                }

                rows.append(ProcessRow(
                    key: key, name: "", cpuPercent: cpu, footprintBytes: usage.footprintBytes,
                    flag: tracker.flag, awakeAgeSeconds: awakeAgeSec, observedHotSeconds: tracker.hotSec,
                    pkgWakeupsPerSec: wakeRate, diskReadBytesPerSec: diskReadRate, diskWriteBytesPerSec: diskWriteRate,
                    executablePath: path, parentPid: ppid
                ))
            }
        }

        // Prune state for exited or replaced processes
        trackers = trackers.filter { current[$0.key] != nil }
        pathCache = pathCache.filter { current[$0.key] != nil }
        agentClassificationCache = agentClassificationCache.filter { current[$0.key] != nil }
        agentLastActiveNs = agentLastActiveNs.filter { current[$0.key] != nil }
        toolchainClassificationCache = toolchainClassificationCache.filter { current[$0.key] != nil }

        let sum = rows.reduce(0.0) { $0 + $1.cpuPercent }
        let totalWakeups = baseline ? 0.0 : rows.reduce(0.0) { $0 + $1.pkgWakeupsPerSec }
        var other: Double?
        if !baseline, !rows.isEmpty, let old = lastHostTicks, !old.isEmpty, old.count == hostTicks.count {
            var busyCores = 0.0
            for (a, b) in zip(old, hostTicks) {
                let busy = UInt64(b.user &- a.user) + UInt64(b.system &- a.system) + UInt64(b.nice &- a.nice)
                let total = busy + UInt64(b.idle &- a.idle)
                if total > 0 { busyCores += Double(busy) / Double(total) }
            }
            // Both host and process deltas cover the same scan window, in percent of one core.
            other = max(0, busyCores * 100 - sum)
        }
        func before(_ a: ProcessRow, _ b: ProcessRow) -> Bool { a.key.pid < b.key.pid }
        func severity(_ f: ProcessFlag) -> Int {
            switch f { case .orphanCpu: return 3; case .highCpu: return 2; case .wakeups: return 1; case .none: return 0 }
        }
        let cpuRows = Array(rows.sorted { $0.cpuPercent == $1.cpuPercent ? before($0, $1) : $0.cpuPercent > $1.cpuPercent }.prefix(limit))
        let memRows = Array(rows.sorted { $0.footprintBytes == $1.footprintBytes ? before($0, $1) : $0.footprintBytes > $1.footprintBytes }.prefix(limit))
        let wakeupRows: [ProcessRow] = baseline ? [] : Array(
            rows.filter { $0.pkgWakeupsPerSec > 0 || $0.flag == .wakeups }
                .sorted {
                    if $0.pkgWakeupsPerSec != $1.pkgWakeupsPerSec { return $0.pkgWakeupsPerSec > $1.pkgWakeupsPerSec }
                    if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
                    return before($0, $1)
                }
                .prefix(limit)
        )
        let diskRows: [ProcessRow] = baseline ? [] : Array(
            rows.filter { ($0.diskReadBytesPerSec + $0.diskWriteBytesPerSec) > 0 }
                .sorted {
                    let aTot = $0.diskReadBytesPerSec + $0.diskWriteBytesPerSec
                    let bTot = $1.diskReadBytesPerSec + $1.diskWriteBytesPerSec
                    if aTot != bTot { return aTot > bTot }
                    if $0.diskWriteBytesPerSec != $1.diskWriteBytesPerSec { return $0.diskWriteBytesPerSec > $1.diskWriteBytesPerSec }
                    return before($0, $1)
                }
                .prefix(limit)
        )
        let runawayRows = Array(rows.filter { $0.flag != .none }.sorted {
            let sa = severity($0.flag), sb = severity($1.flag)
            if sa != sb { return sa > sb }
            return $0.cpuPercent == $1.cpuPercent ? before($0, $1) : $0.cpuPercent > $1.cpuPercent
        })
        let displayed = Set((cpuRows + memRows + wakeupRows + diskRows + runawayRows).map(\.key))
        names = names.filter { displayed.contains($0.key) }
        func named(_ row: ProcessRow) -> ProcessRow {
            var row = row
            if names[row.key] == nil, let name = probe.name(pid: row.key.pid) {
                names[row.key] = Self.sanitize(name)
            }
            row.name = names[row.key].flatMap { $0.isEmpty ? nil : $0 } ?? String(row.key.pid)
            return row
        }
        let topCpu = cpuRows.map(named), topMem = memRows.map(named), topWakeups = wakeupRows.map(named), topDisk = diskRows.map(named), runaways = runawayRows.map(named)
        let freshness: SampleFreshness
        if rows.isEmpty && denied > 0 {
            freshness = .permissionDenied
        } else if rows.isEmpty {
            freshness = .unavailable
        } else if baseline {
            freshness = .baseline
        } else {
            freshness = .live
        }
        let status = DomainStatus(
            freshness: freshness,
            updatedMonotonicNs: monotonicNs,
            coverage: SampleCoverage(observedCount: rows.count, deniedCount: denied)
        )
        if rows.isEmpty {
            previous.removeAll(); names.removeAll(); trackers.removeAll(); pathCache.removeAll()
            agentClassificationCache.removeAll(); agentLastActiveNs.removeAll()
            toolchainClassificationCache.removeAll()
            lastTime = nil; lastHostTicks = nil
        } else {
            previous = current; lastTime = monotonicNs; lastHostTicks = hostTicks
        }
        let procSnapshot = ProcessSnapshot(
            topCpu: topCpu, topMem: topMem, deniedCount: denied, otherCpuPercent: other, isBaseline: baseline,
            runaways: runaways, topWakeups: topWakeups, topDisk: topDisk, totalPkgWakeupsPerSec: totalWakeups,
            observedCount: rows.count, status: status
        )

        var agentSnapshot: CodingAgentSnapshot?
        if includeCodingAgents {
            var matched: [(row: ProcessRow, kind: CodingAgentKind, isWrapper: Bool, parentPid: Int32?)] = []
            var matchedByPid: [Int32: (kind: CodingAgentKind, isWrapper: Bool)] = [:]
            for row in rows where row.key.pid != selfPid && row.key.pid > 1 {
                let classification: CachedAgentClassification
                if let cached = agentClassificationCache[row.key] {
                    switch cached {
                    case .foreignUID:
                        classification = .foreignUID
                    case .nonAgent(let prevName, let retryAfterNs, let retriesRemaining):
                        let currentName = probe.name(pid: row.key.pid).map(Self.sanitize) ?? ""
                        if currentName != prevName {
                            classification = classifyOwnedProcess(row: row, procName: currentName, nowNs: monotonicNs, retriesRemaining: Self.maxRuntimeRetries)
                            agentClassificationCache[row.key] = classification
                        } else if let retryAt = retryAfterNs, monotonicNs >= retryAt {
                            classification = classifyOwnedProcess(row: row, procName: currentName, nowNs: monotonicNs, retriesRemaining: max(0, retriesRemaining - 1))
                            agentClassificationCache[row.key] = classification
                        } else {
                            classification = cached
                        }
                    case .agent(_, let prevName, _):
                        let currentName = probe.name(pid: row.key.pid).map(Self.sanitize) ?? ""
                        if currentName == prevName {
                            classification = cached
                        } else {
                            classification = classifyOwnedProcess(row: row, procName: currentName, nowNs: monotonicNs, retriesRemaining: Self.maxRuntimeRetries)
                            agentClassificationCache[row.key] = classification
                        }
                    }
                } else {
                    let uidAllowed: Bool
                    if let expected = effectiveUID {
                        uidAllowed = (probe.ownerUID(pid: row.key.pid) == expected)
                    } else {
                        uidAllowed = true
                    }
                    if !uidAllowed {
                        classification = .foreignUID
                    } else {
                        let currentName = probe.name(pid: row.key.pid).map(Self.sanitize) ?? ""
                        classification = classifyOwnedProcess(row: row, procName: currentName, nowNs: monotonicNs, retriesRemaining: Self.maxRuntimeRetries)
                    }
                    agentClassificationCache[row.key] = classification
                }
                guard case .agent(let agentKind, _, let isWrapper) = classification else { continue }
                let ppid = row.parentPid ?? probe.parentPid(pid: row.key.pid)
                matched.append((row, agentKind, isWrapper, ppid))
                matchedByPid[row.key.pid] = (agentKind, isWrapper)
            }

            // Collapse ONLY script-wrapper launcher parents when a child of the same agent kind is present
            // (e.g. npm `node .../codex.js` launching native `codex`), keeping native-to-native spawns intact.
            var suppressedWrapperPids = Set<Int32>()
            for item in matched {
                if let ppid = item.parentPid, let parentInfo = matchedByPid[ppid],
                   parentInfo.kind == item.kind, parentInfo.isWrapper {
                    suppressedWrapperPids.insert(ppid)
                }
            }
            let effectiveMatched = matched.filter { !suppressedWrapperPids.contains($0.row.key.pid) }
            let agentPids = Set(effectiveMatched.map { $0.row.key.pid })

            var busyParentPIDs = Set<Int32>()
            if !baseline {
                for row in rows where row.cpuPercent >= CodingAgentProbeLogic.busyChildCpuThresholdPercent && !agentPids.contains(row.key.pid) {
                    if let ppid = row.parentPid ?? probe.parentPid(pid: row.key.pid), ppid > 1 {
                        busyParentPIDs.insert(ppid)
                    }
                }
            }

            var agentEntries: [(row: CodingAgentRow, rawCwd: String?)] = []
            agentEntries.reserveCapacity(effectiveMatched.count)
            for item in effectiveMatched {
                let row = item.row
                let cwd = probe.workingDirectoryPath(pid: row.key.pid)
                let worktree = CodingAgentProbeLogic.worktreeLabel(from: cwd)
                let isBusyChild = busyParentPIDs.contains(row.key.pid)
                let state: CodingAgentActivityState
                if row.flag == .highCpu || row.flag == .orphanCpu {
                    state = .stalled
                    agentLastActiveNs[row.key] = monotonicNs
                } else if isBusyChild {
                    state = .running
                    agentLastActiveNs[row.key] = monotonicNs
                } else if row.cpuPercent >= CodingAgentProbeLogic.activeCpuThresholdPercent {
                    state = .active
                    agentLastActiveNs[row.key] = monotonicNs
                } else if let lastAct = agentLastActiveNs[row.key],
                          monotonicNs >= lastAct,
                          Double(monotonicNs - lastAct) / 1e9 <= CodingAgentProbeLogic.waitingWindowSeconds {
                    state = .waiting
                } else {
                    state = .idle
                }
                agentEntries.append((
                    row: CodingAgentRow(
                        key: row.key,
                        agent: item.kind,
                        worktree: worktree,
                        state: state,
                        cpuPercent: row.cpuPercent,
                        footprintBytes: row.footprintBytes,
                        awakeAgeSeconds: row.awakeAgeSeconds,
                        worktreePath: cwd
                    ),
                    rawCwd: cwd
                ))
            }
            var liveStartTimes: [Int32: UInt64] = [:]
            liveStartTimes.reserveCapacity(rows.count)
            for r in rows { liveStartTimes[r.key.pid] = r.key.startAbstime }
            agentSnapshot = CodingAgentProbeLogic.summarizeFleet(
                entries: agentEntries,
                displayLimit: limit,
                processStatus: status,
                isBaseline: baseline,
                hookFeedSample: hookFeedSample,
                wallUnixSeconds: wallUnixSeconds,
                liveProcessStartTimes: liveStartTimes
            )
        }

        var groupedBuilds: [DevBuildRow]?
        if includeDevBuilds {
            struct GroupKey: Hashable { let toolchain: String; let fullCwd: String }
            struct GroupAccum {
                var repo: String
                var workers = 0
                var cpu = 0.0
                var mem: UInt64 = 0
                var maxElapsed = 0.0
                var anyHot = false
            }
            var groups: [GroupKey: GroupAccum] = [:]
            for row in rows where row.key.pid != selfPid && row.key.pid > 1 {
                let tc: CachedToolchainClassification
                if let cached = toolchainClassificationCache[row.key] {
                    switch cached {
                    case .foreignUID:
                        tc = .foreignUID
                    case .nonToolchain(let prevName), .toolchain(_, let prevName):
                        let currentName = probe.name(pid: row.key.pid).map(Self.sanitize) ?? ""
                        if currentName == prevName {
                            tc = cached
                        } else {
                            tc = classifyOwnedToolchain(row: row, procName: currentName)
                            toolchainClassificationCache[row.key] = tc
                        }
                    }
                } else {
                    let uidAllowed: Bool
                    if let expected = effectiveUID {
                        uidAllowed = (probe.ownerUID(pid: row.key.pid) == expected)
                    } else {
                        uidAllowed = true
                    }
                    if !uidAllowed {
                        tc = .foreignUID
                    } else {
                        let currentName = probe.name(pid: row.key.pid).map(Self.sanitize) ?? ""
                        tc = classifyOwnedToolchain(row: row, procName: currentName)
                    }
                    toolchainClassificationCache[row.key] = tc
                }
                guard case .toolchain(let toolName, _) = tc else { continue }
                let rawCwd = probe.workingDirectoryPath(pid: row.key.pid) ?? ""
                let repo = CodingAgentProbeLogic.worktreeLabel(from: rawCwd.isEmpty ? nil : rawCwd)
                let gk = GroupKey(toolchain: toolName, fullCwd: rawCwd)
                var acc = groups[gk] ?? GroupAccum(repo: repo)
                acc.workers += 1
                acc.cpu += row.cpuPercent
                acc.mem &+= row.footprintBytes
                acc.maxElapsed = max(acc.maxElapsed, row.awakeAgeSeconds)
                if row.flag == .highCpu || row.flag == .orphanCpu || row.cpuPercent >= 150.0 {
                    acc.anyHot = true
                }
                groups[gk] = acc
            }
            var keyedBuilds: [(fullCwd: String, row: DevBuildRow)] = groups.map { key, acc in
                let st: DevBuildActivityState
                if acc.anyHot || acc.cpu >= 150.0 {
                    st = .hot
                } else if acc.cpu >= 3.0 {
                    st = .running
                } else {
                    st = .idle
                }
                return (
                    fullCwd: key.fullCwd,
                    row: DevBuildRow(
                        toolchain: key.toolchain, repo: acc.repo, workerCount: acc.workers,
                        state: st, cpuPercent: acc.cpu, footprintBytes: acc.mem, elapsedSeconds: acc.maxElapsed,
                        groupKey: key.fullCwd.isEmpty ? nil : key.fullCwd
                    )
                )
            }
            keyedBuilds.sort { a, b in
                if a.row.state.severity != b.row.state.severity { return a.row.state.severity > b.row.state.severity }
                if a.row.cpuPercent != b.row.cpuPercent { return a.row.cpuPercent > b.row.cpuPercent }
                if a.row.elapsedSeconds != b.row.elapsedSeconds { return a.row.elapsedSeconds > b.row.elapsedSeconds }
                if a.row.toolchain != b.row.toolchain { return a.row.toolchain < b.row.toolchain }
                if a.row.repo != b.row.repo { return a.row.repo < b.row.repo }
                return a.fullCwd < b.fullCwd
            }
            groupedBuilds = keyedBuilds.map(\.row)
        }

        return (procSnapshot, agentSnapshot, groupedBuilds)
    }

    private func classifyOwnedProcess(row: ProcessRow, procName: String, nowNs: UInt64, retriesRemaining: Int) -> CachedAgentClassification {
        if CodingAgentProbeLogic.classifyDirect(processName: procName) != nil {
            // Check executablePath once on direct-name match to exclude GUI .app bundles (e.g. Claude.app).
            let execPath = row.executablePath ?? probe.executablePath(pid: row.key.pid).map(Self.sanitize)
            if let direct = CodingAgentProbeLogic.classifyDirect(processName: procName, executablePath: execPath) {
                return .agent(direct, processName: procName, isWrapper: false)
            }
            return .nonAgent(processName: procName, retryAfterNs: nil, retriesRemaining: 0)
        }
        if CodingAgentProbeLogic.isScriptRuntime(processName: procName) {
            let argv = probe.argvPrefix(pid: row.key.pid, maxArgs: 4)
            if let wrapped = CodingAgentProbeLogic.classifyWrapped(argvPrefix: argv) {
                return .agent(wrapped, processName: procName, isWrapper: true)
            }
            let nextRetry: UInt64? = retriesRemaining > 0 ? (nowNs &+ Self.runtimeRetryDelayNs) : nil
            return .nonAgent(processName: procName, retryAfterNs: nextRetry, retriesRemaining: retriesRemaining)
        }
        return .nonAgent(processName: procName, retryAfterNs: nil, retriesRemaining: 0)
    }

    private func classifyOwnedToolchain(row: ProcessRow, procName: String) -> CachedToolchainClassification {
        if let direct = DevPulseProbeLogic.classifyDirectToolchain(processName: procName) {
            return .toolchain(direct, processName: procName)
        }
        if CodingAgentProbeLogic.isScriptRuntime(processName: procName) {
            let argv = probe.argvPrefix(pid: row.key.pid, maxArgs: 4)
            if let wrapped = DevPulseProbeLogic.classifyWrappedToolchain(argvPrefix: argv) {
                return .toolchain(wrapped, processName: procName)
            }
        }
        return .nonToolchain(processName: procName)
    }
}
