import Foundation
import Darwin

@_silgen_name("proc_listallpids")
private func underlay_listallpids(_ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32
@_silgen_name("proc_name")
private func underlay_proc_name(_ pid: Int32, _ buffer: UnsafeMutableRawPointer, _ size: UInt32) -> Int32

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
        return .usage(RawProcessUsage(startAbstime: info.ri_proc_start_abstime, userTime: info.ri_user_time, systemTime: info.ri_system_time, footprintBytes: info.ri_phys_footprint))
    }
    public func name(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = buffer.withUnsafeMutableBytes { underlay_proc_name(pid, $0.baseAddress!, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
    public static func timebase() -> (numer: UInt32, denom: UInt32) {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return (1, 1) }
        return (info.numer, info.denom)
    }
}

public final class ProcessSampler {
    private let probe: ProcessProbe
    private let scale: Double
    private let maxGap: Double
    private let limit: Int
    private var previous: [ProcessKey: RawProcessUsage] = [:]
    private var names: [ProcessKey: String] = [:]
    private var lastTime: UInt64?
    private var lastHostTicks: [CoreCPUTicks]?

    public init(probe: ProcessProbe, timebaseNumer: UInt32, timebaseDenom: UInt32, maxSampleGapSeconds: Double, topLimit: Int = 16) {
        precondition(timebaseNumer > 0 && timebaseDenom > 0 && maxSampleGapSeconds.isFinite && maxSampleGapSeconds >= 0 && topLimit >= 0 && topLimit <= 40)
        self.probe = probe; scale = Double(timebaseNumer) / Double(timebaseDenom); maxGap = maxSampleGapSeconds; limit = topLimit
    }
    public func reset() { previous.removeAll(); names.removeAll(); lastTime = nil; lastHostTicks = nil }

    public func sample(at monotonicNs: UInt64, hostTicks: [CoreCPUTicks]) -> ProcessSnapshot {
        let dt: Double? = lastTime.flatMap { monotonicNs > $0 ? Double(monotonicNs - $0) / 1e9 : nil }
        let baseline = dt == nil || dt! > maxGap
        if baseline { previous.removeAll(); lastHostTicks = nil }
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
                if !baseline, let old = previous[key], usage.userTime >= old.userTime, usage.systemTime >= old.systemTime {
                    let delta = Double(usage.userTime - old.userTime) + Double(usage.systemTime - old.systemTime)
                    cpu = delta * scale / (dt! * 1e9) * 100
                }
                rows.append(ProcessRow(key: key, name: "", cpuPercent: cpu, footprintBytes: usage.footprintBytes))
            }
        }
        let sum = rows.reduce(0.0) { $0 + $1.cpuPercent }
        var other: Double?
        if !baseline, let old = lastHostTicks, !old.isEmpty, old.count == hostTicks.count {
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
        let cpuRows = Array(rows.sorted { $0.cpuPercent == $1.cpuPercent ? before($0, $1) : $0.cpuPercent > $1.cpuPercent }.prefix(limit))
        let memRows = Array(rows.sorted { $0.footprintBytes == $1.footprintBytes ? before($0, $1) : $0.footprintBytes > $1.footprintBytes }.prefix(limit))
        let displayed = Set((cpuRows + memRows).map(\.key))
        names = names.filter { displayed.contains($0.key) }
        func named(_ row: ProcessRow) -> ProcessRow {
            var row = row
            if names[row.key] == nil, let name = probe.name(pid: row.key.pid) {
                names[row.key] = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            }
            row.name = names[row.key].flatMap { $0.isEmpty ? nil : $0 } ?? String(row.key.pid)
            return row
        }
        let topCpu = cpuRows.map(named), topMem = memRows.map(named)
        previous = current; lastTime = monotonicNs; lastHostTicks = hostTicks
        return ProcessSnapshot(topCpu: topCpu, topMem: topMem, deniedCount: denied, otherCpuPercent: other, isBaseline: baseline)
    }
}
