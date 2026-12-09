import Darwin
import Foundation
import IOKit

public enum StorageProbeLogic {
    public static func sanitize(_ text: String) -> String {
        let stripped = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? UnicodeScalar(32)! : scalar
        }))
        return stripped.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// Evaluates disk headroom state from unprivileged caller-free bytes (`f_bavail * f_bsize`)
    /// using AND-capped thresholds `min(byteLimit, fractionLimit * totalBytes)` with 10% exit hysteresis.
    public static func evaluateHeadroom(
        freeBytes: UInt64,
        totalBytes: UInt64,
        previous: StorageHeadroomLevel?
    ) -> StorageHeadroomLevel? {
        guard totalBytes > 0 else { return nil }
        let total = Double(totalBytes)
        let free = Double(freeBytes)
        let giB = 1_073_741_824.0

        let criticalEntry = min(10.0 * giB, 0.03 * total)
        let lowEntry = min(25.0 * giB, 0.08 * total)
        let tightEntry = min(60.0 * giB, 0.15 * total)

        let raw: StorageHeadroomLevel
        if free < criticalEntry {
            raw = .critical
        } else if free < lowEntry {
            raw = .low
        } else if free < tightEntry {
            raw = .tight
        } else {
            raw = .nominal
        }

        guard let prev = previous, raw.rawValue < prev.rawValue else {
            return raw
        }

        // Apply 10% exit hysteresis when stepping down from a more severe state.
        let hysteresis = 1.10
        if prev == .critical && free < criticalEntry * hysteresis {
            return .critical
        }
        if prev.rawValue >= StorageHeadroomLevel.low.rawValue && raw.rawValue < StorageHeadroomLevel.low.rawValue && free < lowEntry * hysteresis {
            return .low
        }
        if prev.rawValue >= StorageHeadroomLevel.tight.rawValue && raw.rawValue < StorageHeadroomLevel.tight.rawValue && free < tightEntry * hysteresis {
            return .tight
        }
        return raw
    }

    /// Classifies an IOBlockStorageDriver provider from its conformance and IORegistry dictionaries.
    /// Returns `true` if virtual/disk-image (exclude), `false` if physical (include),
    /// or `nil` if properties give insufficient evidence (skip safely).
    public static func isVirtualBlockDevice(
        conformsToDiskImage: Bool,
        protocolCharacteristics: [String: Any]?,
        deviceCharacteristics: [String: Any]?
    ) -> Bool? {
        if conformsToDiskImage { return true }
        if let proto = protocolCharacteristics {
            let interconnect = proto["Physical Interconnect"] as? String
            let location = proto["Physical Interconnect Location"] as? String
            if interconnect == "Virtual Interface" || location == "File" {
                return true
            }
            if interconnect != nil || location != nil {
                return false
            }
        }
        if let dev = deviceCharacteristics {
            if let product = dev["Product Name"] as? String, product == "Disk Image" {
                return true
            }
            return false
        }
        return nil
    }
}

public final class DarwinStorageProbe {
    private struct DriverClassification {
        let isPhysical: Bool
        let name: String
        let isInternal: Bool
        let retryAfterNs: UInt64?
        let retriesRemaining: Int
    }

    private static let retryDelayNs: UInt64 = 30_000_000_000
    private static let maxUnknownRetries = 3

    private let cacheLock = NSLock()
    private var driverCache: [UInt64: DriverClassification] = [:]
    private let volumePath: String
    private var cachedVolumeName: String?
    private var cachedVolumeUUID: String?

    public init() {
        var st = statfs()
        if statfs("/System/Volumes/Data", &st) == 0 {
            volumePath = "/System/Volumes/Data"
        } else {
            volumePath = "/"
        }
        let freshURL = URL(fileURLWithPath: volumePath)
        if let vals = try? freshURL.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey]) {
            cachedVolumeName = vals.volumeName.map(StorageProbeLogic.sanitize)
            cachedVolumeUUID = vals.volumeUUIDString
        }
    }

    public func readRawStorage(includePurgeable: Bool) -> RawStorageStats {
        let devices = readPhysicalBlockDevices()
        let space = readVolumeSpace(includePurgeable: includePurgeable)
        return RawStorageStats(devices: devices, space: space)
    }

    private func readVolumeSpace(includePurgeable: Bool) -> RawVolumeSpace? {
        var st = statfs()
        guard statfs(volumePath, &st) == 0 else { return nil }
        let blockSize = UInt64(st.f_bsize)
        let totalBytes = UInt64(st.f_blocks) &* blockSize
        guard totalBytes > 0 else { return nil }
        let freeBytes = UInt64(st.f_bavail) &* blockSize

        var volName: String?
        var volUUID: String?
        var purgeableBytes: UInt64?

        if includePurgeable {
            // Create a fresh URL so Foundation never serves stale cached resource values.
            let freshURL = URL(fileURLWithPath: volumePath)
            let keys: Set<URLResourceKey> = [
                .volumeNameKey,
                .volumeUUIDStringKey,
                .volumeAvailableCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
            ]
            if let vals = try? freshURL.resourceValues(forKeys: keys) {
                let name = vals.volumeName.map(StorageProbeLogic.sanitize)
                let uuid = vals.volumeUUIDString
                cacheLock.lock()
                if let name, !name.isEmpty { cachedVolumeName = name }
                if let uuid, !uuid.isEmpty { cachedVolumeUUID = uuid }
                volName = cachedVolumeName
                volUUID = cachedVolumeUUID
                cacheLock.unlock()

                if let important = vals.volumeAvailableCapacityForImportantUsage,
                   let available = vals.volumeAvailableCapacity,
                   important >= 0, available >= 0 {
                    let impU64 = UInt64(important)
                    let availU64 = UInt64(available)
                    purgeableBytes = impU64 >= availU64 ? (impU64 - availU64) : 0
                }
            } else {
                cacheLock.lock()
                volName = cachedVolumeName
                volUUID = cachedVolumeUUID
                cacheLock.unlock()
            }
        } else {
            cacheLock.lock()
            volName = cachedVolumeName
            volUUID = cachedVolumeUUID
            cacheLock.unlock()
        }

        return RawVolumeSpace(
            mountPath: volumePath,
            volumeUUID: volUUID,
            volumeName: volName,
            totalBytes: totalBytes,
            freeBytes: freeBytes,
            purgeableBytes: purgeableBytes
        )
    }

    private func classifyDriver(service: io_registry_entry_t, entryID: UInt64, nowNs: UInt64) -> DriverClassification? {
        cacheLock.lock()
        let cached = driverCache[entryID]
        cacheLock.unlock()
        if let cached {
            if let retryAt = cached.retryAfterNs {
                if nowNs < retryAt { return cached }
            } else {
                return cached
            }
        }

        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS, parent != 0 else {
            return nil
        }
        defer { IOObjectRelease(parent) }

        func isDiskImageClass(_ entry: io_registry_entry_t) -> Bool {
            IOObjectConformsTo(entry, "AppleDiskImageDevice") != 0
                || IOObjectConformsTo(entry, "IOHDIXHDDrive") != 0
                || IOObjectConformsTo(entry, "IOHDIXHDDriveOutKernel") != 0
        }

        var conformsDiskImage = isDiskImageClass(parent)
        var proto = IORegistryEntryCreateCFProperty(parent, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
        var dev = IORegistryEntryCreateCFProperty(parent, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]

        // External USB/Thunderbolt bridges occasionally place Protocol Characteristics one level up on the nub.
        if !conformsDiskImage && proto == nil {
            var grandparent: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(parent, kIOServicePlane, &grandparent) == KERN_SUCCESS, grandparent != 0 {
                defer { IOObjectRelease(grandparent) }
                if isDiskImageClass(grandparent) {
                    conformsDiskImage = true
                } else {
                    proto = IORegistryEntryCreateCFProperty(grandparent, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
                    if dev == nil {
                        dev = IORegistryEntryCreateCFProperty(grandparent, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
                    }
                }
            }
        }

        guard let isVirtual = StorageProbeLogic.isVirtualBlockDevice(
            conformsToDiskImage: conformsDiskImage,
            protocolCharacteristics: proto,
            deviceCharacteristics: dev
        ) else {
            let remaining = cached.map { max(0, $0.retriesRemaining - 1) } ?? Self.maxUnknownRetries
            let nextRetry: UInt64? = remaining > 0 ? (nowNs &+ Self.retryDelayNs) : nil
            let unknown = DriverClassification(
                isPhysical: false, name: "", isInternal: false,
                retryAfterNs: nextRetry, retriesRemaining: remaining
            )
            cacheLock.lock()
            if driverCache.count >= 256 { driverCache.removeAll() }
            driverCache[entryID] = unknown
            cacheLock.unlock()
            return unknown
        }

        let rawName = (dev?["Product Name"] as? String) ?? ""
        let cleanName = StorageProbeLogic.sanitize(rawName)
        let isInternal = (proto?["Physical Interconnect Location"] as? String) == "Internal"
        let result = DriverClassification(
            isPhysical: !isVirtual, name: cleanName, isInternal: isInternal,
            retryAfterNs: nil, retriesRemaining: 0
        )

        cacheLock.lock()
        if driverCache.count >= 256 { driverCache.removeAll() }
        driverCache[entryID] = result
        cacheLock.unlock()
        return result
    }

    private func readPhysicalBlockDevices() -> [RawBlockDeviceStats]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        let nowNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
        var devices: [RawBlockDeviceStats] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            var entryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS,
               let cls = classifyDriver(service: service, entryID: entryID, nowNs: nowNs),
               cls.isPhysical,
               let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                let readBytes = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                let writeBytes = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                let readOps = (stats["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
                let writeOps = (stats["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
                devices.append(RawBlockDeviceStats(
                    entryID: entryID,
                    name: cls.name,
                    isInternal: cls.isInternal,
                    readBytes: readBytes,
                    writeBytes: writeBytes,
                    readOps: readOps,
                    writeOps: writeOps
                ))
            }
        }
        return devices
    }
}
