import Foundation
import Darwin
import SystemConfiguration

public final class DarwinSystemProbe: SystemProbe {
    private let totalMemory: UInt64
    private let perfLevels: [PerfLevelInfo]
    private let hostPort: mach_port_t
    private let dynamicStore: SCDynamicStore?
    private let storageProbe = DarwinStorageProbe()
    private let aiQuotaProbe: DarwinAIQuotaProbe
    private let networkRouteProbe: DarwinNetworkRouteProbe
    private let devPulseFeedProbe: DarwinDevPulseFeedProbe
    private let agentEventFeedProbe: DarwinAgentEventFeedProbe
    private let socketProbe = DarwinSocketProbe()
    public init(feedsDirectory: URL? = nil) {
        hostPort = mach_host_self()
        dynamicStore = SCDynamicStoreCreate(nil, "com.cbzehner.underlay" as CFString, nil, nil)
        let resolvedFeeds = feedsDirectory ?? HardenedFeedReader.defaultFeedsDirectory()
        aiQuotaProbe = DarwinAIQuotaProbe(directoryURL: resolvedFeeds)
        networkRouteProbe = DarwinNetworkRouteProbe(feedsDirectoryURL: resolvedFeeds)
        devPulseFeedProbe = DarwinDevPulseFeedProbe(directoryURL: resolvedFeeds)
        agentEventFeedProbe = DarwinAgentEventFeedProbe(directoryURL: resolvedFeeds)
        totalMemory = Self.integerSysctl("hw.memsize", as: UInt64.self) ?? 0
        let count = Self.integerSysctl("hw.nperflevels", as: UInt32.self) ?? 0
        perfLevels = (0..<count).map { index in
            PerfLevelInfo(name: Self.stringSysctl("hw.perflevel\(index).name") ?? "", logicalCPUCount: Int(Self.integerSysctl("hw.perflevel\(index).logicalcpu", as: UInt32.self) ?? 0))
        }
    }
    deinit {
        mach_port_deallocate(mach_task_self_, hostPort)
    }
    public static func monotonicContinuousNanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
    }
    private static func integerSysctl<T: FixedWidthInteger>(_ name: String, as: T.Type) -> T? {
        var value: T = 0
        var size = MemoryLayout<T>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 && size == MemoryLayout<T>.size ? value : nil
    }
    private static func stringSysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }
    public func readSample() -> RawSystemSample {
        readSample(capabilities: [.coreFast, .perCore, .network])
    }
    public func readSample(capabilities: SampleCapabilities) -> RawSystemSample {
        var load = 0.0
        if getloadavg(&load, 1) != 1 { load = 0 }
        let needsCPU = !capabilities.intersection([.coreFast, .perCore, .processes, .codingAgents, .devPulse]).isEmpty
        let memory = capabilities.contains(.coreFast) ? readMemory() : RawMemoryStats(totalBytes: totalMemory, pageSize: UInt64(vm_kernel_page_size), activePages: 0, inactivePages: 0, wiredPages: 0, freePages: 0, speculativePages: 0, internalPages: 0, purgeablePages: 0, externalPages: 0, compressorPages: 0, swapUsedBytes: 0, swapTotalBytes: 0, pressure: .unknown)
        let power = capabilities.contains(.power) ? DarwinPowerProbe.readRawPower() : nil
        let storage = capabilities.contains(.storage)
            ? storageProbe.readRawStorage(includePurgeable: capabilities.contains(.storagePurgeable))
            : nil
        let aiQuotas = capabilities.contains(.aiQuotas)
            ? aiQuotaProbe.readRawAIQuotas()
            : nil
        let networkRoute = capabilities.contains(.networkRoute)
            ? networkRouteProbe.readRawRoute(includeRTTFeed: true)
            : nil
        let devPulseFeed = capabilities.contains(.devPulse)
            ? devPulseFeedProbe.readRawDevPulseFeed()
            : nil
        let agentEventFeed = capabilities.contains(.codingAgents)
            ? agentEventFeedProbe.readRawAgentEventFeed()
            : nil
        let wantListeners = capabilities.contains(.devPorts)
        let wantEgress = capabilities.contains(.egressAtlas)
        let socketScan = (wantListeners || wantEgress)
            ? socketProbe.readSockets(includeListeners: wantListeners, includeEgress: wantEgress)
            : nil
        return RawSystemSample(
            cpuTicks: needsCPU ? readCPU() : [],
            perfLevels: perfLevels,
            memory: memory,
            network: capabilities.contains(.network) ? readNetwork() : nil,
            host: HostSnapshot(load1m: load, uptimeSeconds: readUptimeSeconds()),
            power: power,
            storage: storage,
            aiQuotas: aiQuotas,
            networkRoute: networkRoute,
            devPulseFeed: devPulseFeed,
            agentEventFeed: agentEventFeed,
            socketScan: socketScan
        )
    }
    private func readUptimeSeconds() -> Double {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, size == MemoryLayout<timeval>.size else {
            return ProcessInfo.processInfo.systemUptime
        }
        var now = timeval()
        gettimeofday(&now, nil)
        let bootSec = Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000.0
        let nowSec = Double(now.tv_sec) + Double(now.tv_usec) / 1_000_000.0
        return max(0, nowSec - bootSec)
    }
    private func readCPU() -> [CoreCPUTicks] {
        var count: natural_t = 0, infoCount: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        guard host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        guard Int(infoCount) >= Int(count) * Int(CPU_STATE_MAX) else { return [] }
        return (0..<Int(count)).map { index in
            let base = index * Int(CPU_STATE_MAX)
            return CoreCPUTicks(user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]), system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]), idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]), nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
    }
    private func readMemory() -> RawMemoryStats {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(hostPort, HOST_VM_INFO64, $0, &count) }
        }
        if result != KERN_SUCCESS { stats = vm_statistics64() }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) != 0 { swap = xsw_usage() }
        let pressure = Self.integerSysctl("kern.memorystatus_vm_pressure_level", as: Int32.self).flatMap { MemoryPressureLevel(rawValue: Int($0)) } ?? .unknown
        return RawMemoryStats(totalBytes: totalMemory, pageSize: UInt64(vm_kernel_page_size), activePages: UInt64(stats.active_count), inactivePages: UInt64(stats.inactive_count), wiredPages: UInt64(stats.wire_count), freePages: UInt64(stats.free_count), speculativePages: UInt64(stats.speculative_count), internalPages: UInt64(stats.internal_page_count), purgeablePages: UInt64(stats.purgeable_count), externalPages: UInt64(stats.external_page_count), compressorPages: UInt64(stats.compressor_page_count), swapUsedBytes: swap.xsu_used, swapTotalBytes: swap.xsu_total, pressure: pressure)
    }
    private func primaryInterface() -> String? {
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let value = SCDynamicStoreCopyValue(dynamicStore, key as CFString) as? [String: Any], let name = value["PrimaryInterface"] as? String, !name.isEmpty { return name }
        }
        return nil
    }
    private func readNetwork() -> RawNetworkStats? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bufferSize = size + 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        guard sysctl(&mib, u_int(mib.count), &buffer, &bufferSize, nil, 0) == 0 else { return nil }
        let primary = primaryInterface()
        var fallback: RawNetworkStats?
        return buffer.withUnsafeBytes { bytes in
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
                    if bytes[address + 1] == UInt8(AF_LINK), addressLength >= 8, address + addressLength <= offset + length, nameStart + nameLength <= address + addressLength,
                       let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) {
                        let item = RawNetworkStats(interfaceName: name, rxBytes: header.ifm_data.ifi_ibytes, txBytes: header.ifm_data.ifi_obytes)
                        if name == primary { return item }
                        let flags = Int32(header.ifm_flags)
                        if fallback == nil, name.hasPrefix("en"), flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING), flags & IFF_LOOPBACK == 0 { fallback = item }
                    }
                }
                offset += length
            }
            return fallback
        }
    }
}
