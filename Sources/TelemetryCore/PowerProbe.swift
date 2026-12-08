import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

public enum PowerProbeLogic {
    public static func classifyAssertionType(_ type: String) -> SleepAssertionScope? {
        switch type {
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion":
            return .display
        case "PreventSystemSleep":
            return .hardSystem
        case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion":
            return .system
        case "PreventDiskSleep", "PreventDiskIdle":
            return .disk
        default:
            return nil
        }
    }

    public static func sanitize(_ text: String) -> String {
        let stripped = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) ? UnicodeScalar(32)! : scalar
        }))
        return stripped.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    public static func buildSnapshot(
        raw: RawPowerStats,
        monotonicNs: UInt64,
        wallUnixSeconds: Double?
    ) -> PowerSnapshot {
        struct DedupKey: Hashable {
            let pid: Int32
            let scope: SleepAssertionScope
            let name: String
        }
        let assertionsAvailable = raw.assertions != nil
        var seen: [DedupKey: SleepAssertionRow] = [:]
        for item in raw.assertions ?? [] {
            guard let scope = classifyAssertionType(item.assertionType) else { continue }
            let proc = sanitize(item.processName)
            let name = sanitize(item.assertionName)
            if proc == "powerd" && name.hasPrefix("Powerd - Prevent sleep while display is on") {
                continue
            }
            let age: Double?
            if let now = wallUnixSeconds, let start = item.startUnixSeconds, now.isFinite, start.isFinite {
                age = max(0, now - start)
            } else {
                age = nil
            }
            let displayProc = proc.isEmpty ? "pid \(item.pid)" : proc
            let displayName = name.isEmpty ? item.assertionType : name
            let row = SleepAssertionRow(
                pid: item.pid,
                processName: displayProc,
                assertionType: item.assertionType,
                assertionName: displayName,
                scope: scope,
                ageSeconds: age
            )
            let key = DedupKey(pid: item.pid, scope: scope, name: displayName)
            if let existing = seen[key] {
                if (row.ageSeconds ?? -1) > (existing.ageSeconds ?? -1) {
                    seen[key] = row
                }
            } else {
                seen[key] = row
            }
        }
        let sortedAssertions = seen.values.sorted { a, b in
            if a.scope.severity != b.scope.severity { return a.scope.severity > b.scope.severity }
            let ageA = a.ageSeconds ?? -1, ageB = b.ageSeconds ?? -1
            if ageA != ageB { return ageA > ageB }
            if a.pid != b.pid { return a.pid < b.pid }
            return a.assertionName < b.assertionName
        }

        func finiteUnit(_ v: Double?) -> Double? {
            guard let v, v.isFinite else { return nil }
            return min(1, max(0, v))
        }
        func finiteNonNeg(_ v: Double?) -> Double? {
            guard let v, v.isFinite, v >= 0 else { return nil }
            return v
        }
        func finiteSigned(_ v: Double?) -> Double? {
            guard let v, v.isFinite else { return nil }
            return v
        }

        return PowerSnapshot(
            source: raw.source,
            hasBattery: raw.hasBattery,
            isCharging: raw.isCharging,
            isCharged: raw.isCharged,
            isLowPowerMode: raw.isLowPowerMode,
            batteryFraction: finiteUnit(raw.batteryFraction),
            batteryHealthFraction: finiteUnit(raw.batteryHealthFraction),
            cycleCount: raw.cycleCount.flatMap { $0 >= 0 ? $0 : nil },
            timeRemainingSeconds: finiteNonNeg(raw.timeRemainingSeconds),
            batteryWatts: finiteSigned(raw.batteryWatts),
            systemWatts: finiteNonNeg(raw.systemWatts),
            adapterWatts: finiteNonNeg(raw.adapterWatts),
            thermalLevel: raw.thermalLevel,
            sleepAssertions: Array(sortedAssertions.prefix(32)),
            totalSleepAssertionCount: sortedAssertions.count,
            assertionsAvailable: assertionsAvailable,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: monotonicNs)
        )
    }
}

public enum DarwinPowerProbe {
    private static let registerThermalObserverOnce: Void = {
        _ = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in }
    }()

    public static func readRawPower() -> RawPowerStats {
        _ = registerThermalObserverOnce
        let thermal: ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .nominal
        }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        var source: PowerSourceKind = .unknown
        var hasBattery = false
        var isCharging = false
        var isCharged = false
        var batteryFraction: Double?
        var batteryHealthFraction: Double?
        var cycleCount: Int?
        var timeRemainingSeconds: Double?
        var batteryWatts: Double?
        var systemWatts: Double?
        var adapterWatts: Double?

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            if let typeRef = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? {
                if typeRef == kIOPSACPowerValue { source = .ac }
                else if typeRef == kIOPSBatteryPowerValue { source = .battery }
                else if typeRef == kIOPSUPSType || typeRef == "UPS Power" { source = .ups }
            }
            if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
                var selectedDesc: [String: Any]?
                for item in list {
                    guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any] else { continue }
                    let kind = desc[kIOPSTypeKey as String] as? String
                    if kind == kIOPSInternalBatteryType {
                        selectedDesc = desc
                        break
                    }
                    if selectedDesc == nil, desc[kIOPSCurrentCapacityKey as String] != nil {
                        selectedDesc = desc
                    }
                }
                if let desc = selectedDesc {
                    let isPresent = (desc[kIOPSIsPresentKey as String] as? Bool) ?? true
                    if isPresent {
                        hasBattery = true
                        if let cur = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.doubleValue,
                           let maxCap = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.doubleValue,
                           maxCap > 0 {
                            batteryFraction = min(1, max(0, cur / maxCap))
                        }
                        if let ch = desc[kIOPSIsChargingKey as String] as? Bool { isCharging = ch }
                        if let full = desc[kIOPSIsChargedKey as String] as? Bool { isCharged = full }
                        if isCharging {
                            if let mins = (desc[kIOPSTimeToFullChargeKey as String] as? NSNumber)?.intValue, mins > 0 {
                                timeRemainingSeconds = Double(mins) * 60.0
                            }
                        } else if source == .battery || source == .ups {
                            if let mins = (desc[kIOPSTimeToEmptyKey as String] as? NSNumber)?.intValue, mins > 0 {
                                timeRemainingSeconds = Double(mins) * 60.0
                            }
                        }
                    }
                }
            }
        }
        if timeRemainingSeconds == nil && hasBattery && (source == .battery || source == .ups) && !isCharging {
            let est = IOPSGetTimeRemainingEstimate()
            if est > 0 && est != kIOPSTimeRemainingUnknown && est != kIOPSTimeRemainingUnlimited {
                timeRemainingSeconds = est
            }
        }

        // Enrich with AppleSmartBattery telemetry (Watts, health, cycle count, fallback ETA) without TCC or subprocesses.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = propsRef?.takeRetainedValue() as? [String: Any] {
                func signed64(_ value: Any?) -> Int64? {
                    guard let n = value as? NSNumber else { return nil }
                    return Int64(bitPattern: n.uint64Value)
                }
                if let installed = dict["BatteryInstalled"] as? Bool {
                    hasBattery = hasBattery || installed
                }
                let externalConnected = (dict["ExternalConnected"] as? Bool) ?? (source == .ac)
                if source == .unknown { source = externalConnected ? .ac : .battery }
                if let ch = dict["IsCharging"] as? Bool { isCharging = isCharging || ch }
                if let full = dict["FullyCharged"] as? Bool { isCharged = isCharged || full }
                if let cycles = (dict["CycleCount"] as? NSNumber)?.intValue, cycles >= 0 {
                    cycleCount = cycles
                }
                if batteryFraction == nil,
                   let cur = (dict["CurrentCapacity"] as? NSNumber)?.doubleValue,
                   let maxCap = (dict["MaxCapacity"] as? NSNumber)?.doubleValue,
                   maxCap > 0 {
                    batteryFraction = min(1, max(0, cur / maxCap))
                }

                let batteryData = dict["BatteryData"] as? [String: Any]
                let design = signed64(batteryData?["DesignCapacity"] ?? dict["DesignCapacity"])
                let nominal = signed64(batteryData?["NominalChargeCapacity"] ?? dict["NominalChargeCapacity"])
                    ?? signed64(batteryData?["AppleRawMaxCapacity"] ?? dict["AppleRawMaxCapacity"])
                    ?? signed64(batteryData?["FullChargeCapacity"] ?? dict["FullChargeCapacity"])
                if let nominal, let design, nominal > 0, design > 0 {
                    batteryHealthFraction = min(1, max(0, Double(nominal) / Double(design)))
                }

                if let telemetry = dict["PowerTelemetryData"] as? [String: Any] {
                    if let battMw = signed64(telemetry["BatteryPower"]) {
                        let w = Double(battMw) / 1000.0
                        if abs(w) <= 500 { batteryWatts = w }
                    }
                    if let loadMw = signed64(telemetry["SystemLoad"]), loadMw >= 0 {
                        let w = Double(loadMw) / 1000.0
                        if w <= 500 { systemWatts = w }
                    }
                    if let inMw = signed64(telemetry["SystemPowerIn"]), inMw >= 0 {
                        let w = Double(inMw) / 1000.0
                        if w <= 500 { adapterWatts = w }
                    }
                }
                if batteryWatts == nil,
                   let voltageMv = signed64(dict["Voltage"]),
                   let ampMa = signed64(dict["InstantAmperage"] ?? dict["Amperage"]),
                   voltageMv > 0 {
                    let w = (Double(voltageMv) * Double(ampMa)) / 1_000_000.0
                    if abs(w) <= 500 { batteryWatts = w }
                }
                if systemWatts == nil {
                    if let ad = adapterWatts, let bw = batteryWatts, externalConnected {
                        systemWatts = max(0, ad - bw)
                    } else if let bw = batteryWatts, !externalConnected {
                        systemWatts = abs(bw)
                    }
                }
                if timeRemainingSeconds == nil {
                    if isCharging {
                        if let mins = (dict["AvgTimeToFull"] as? NSNumber)?.intValue, mins > 0, mins < 65_535 {
                            timeRemainingSeconds = Double(mins) * 60.0
                        }
                    } else if !externalConnected {
                        if let mins = (dict["AvgTimeToEmpty"] as? NSNumber)?.intValue, mins > 0, mins < 65_535 {
                            timeRemainingSeconds = Double(mins) * 60.0
                        }
                    }
                }
            }
        }

        let assertions = readSleepAssertions()
        return RawPowerStats(
            source: source,
            hasBattery: hasBattery,
            isCharging: isCharging,
            isCharged: isCharged,
            isLowPowerMode: lowPower,
            batteryFraction: batteryFraction,
            batteryHealthFraction: batteryHealthFraction,
            cycleCount: cycleCount,
            timeRemainingSeconds: timeRemainingSeconds,
            batteryWatts: batteryWatts,
            systemWatts: systemWatts,
            adapterWatts: adapterWatts,
            thermalLevel: thermal,
            assertions: assertions
        )
    }

    private static func readSleepAssertions() -> [RawSleepAssertion]? {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess else {
            return nil
        }
        guard let cfDict = unmanaged?.takeRetainedValue() else {
            return []
        }
        guard let dict = cfDict as? [NSNumber: [[String: Any]]] else {
            return nil
        }
        var result: [RawSleepAssertion] = []
        for (pidNum, list) in dict {
            for item in list {
                if let level = (item["AssertLevel"] as? NSNumber)?.intValue, level == 0 {
                    continue
                }
                guard let type = item["AssertType"] as? String else { continue }
                let pid = (item["AssertPID"] as? NSNumber)?.int32Value ?? pidNum.int32Value
                let procName = (item["Process Name"] as? String) ?? ""
                let assertName = (item["AssertName"] as? String) ?? ""
                let startUnix = (item["AssertStartWhen"] as? Date)?.timeIntervalSince1970
                result.append(RawSleepAssertion(
                    pid: pid,
                    processName: procName,
                    assertionType: type,
                    assertionName: assertName,
                    startUnixSeconds: startUnix
                ))
            }
        }
        return result
    }
}
