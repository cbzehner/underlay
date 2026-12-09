import AppKit
import Darwin
import Foundation
import IOKit.ps
import TelemetryCore
import UnderlayRuntime

struct CLIOptions {
    var configURL = UnderlayConfig.defaultConfigURL()
    var assignmentOverride: DisplayAssignment?
    var duration: Double?
    var json = false
    static let help = """
    Usage: Underlay [--config PATH] [--pack ID] [--mode full|compact] [--layout off|horizon|canvas] [--duration-s SECONDS] [--json] [--help]
    """
    init(arguments: [String]) {
        var packID: String?
        var packMode: PackMode?
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--json": json = true
            case "--config", "--layout", "--pack", "--mode", "--duration-s":
                guard index + 1 < arguments.count else { fputs("Missing value for \(argument)\n", stderr); exit(2) }
                index += 1
                let value = arguments[index]
                switch argument {
                case "--config": configURL = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
                case "--layout":
                    guard let parsed = DisplayAssignment.parse(value) else { fputs("Invalid layout\n", stderr); exit(2) }
                    assignmentOverride = parsed
                case "--pack": packID = value.lowercased()
                case "--mode":
                    guard let parsed = PackMode(rawValue: value.lowercased()) else { fputs("Invalid mode\n", stderr); exit(2) }
                    packMode = parsed
                default:
                    guard let parsed = Double(value), parsed.isFinite, parsed >= 0 else { fputs("Invalid duration\n", stderr); exit(2) }
                    duration = parsed
                }
            default: fputs("Unknown option: \(argument)\n", stderr); exit(2)
            }
            index += 1
        }
        if let packID {
            assignmentOverride = .pack(id: packID, mode: packMode ?? .full)
        } else if let packMode {
            assignmentOverride = .pack(id: "ricer", mode: packMode)
        }
    }
}

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let options: CLIOptions
    let configURL: URL
    var config: UnderlayConfig
    var assignmentOverride: DisplayAssignment?
    var state = RuntimeState()
    let tickQueue = DispatchQueue(label: "com.cbzehner.underlay.tick", qos: .utility)
    let engine: TelemetryEngine
    let packStore: PackStore
    var watcher: ConfigDirectoryWatcher?
    var controllers: [DisplaySurfaceController] = []
    var renderedDisplayIDs: Set<CGDirectDisplayID> = []
    var statusItem: NSStatusItem?
    let menu = NSMenu()
    var timer: DispatchSourceTimer?
    var initialBurstWork: DispatchWorkItem?
    var decision: ScheduleDecision?
    var scheduledOnBattery: Bool?
    var powerSource: CFRunLoopSource?
    var screenWork: DispatchWorkItem?
    var lastFrame: RenderFrame?
    var ignoredRunaways: Set<ProcessKey> = []
    var lastStatusDot: ProcessFlag = .none
    var ticks = 0, blits = 0, skipped = 0
    var renderTimes: [Double] = []
    let started = ProcessInfo.processInfo.systemUptime
    var lastCPU: (time: Double, cpu: Double)?
    var generation = 0
    var bootFallbackTriggered = false
    var sentinelTicksRemaining = 0
    var budgetDowngradedDisplays = 0
    var budgetSkippedDisplays = 0
    private let capLock = NSLock()
    private var _activeCapabilities: SampleCapabilities = [.coreFast, .perCore, .network]
    // Owned exclusively by `tickQueue` for coalesced CacheDelete purgeable refresh cadence.
    private var purgeableNextDueNs: UInt64 = 0
    private var lastPurgeableRunNs: UInt64 = 0
    private var lastPurgeableFreeBytes: UInt64?
    private var aiQuotasNextDueNs: UInt64 = 0

    private func getActiveCapabilities() -> SampleCapabilities {
        capLock.lock(); defer { capLock.unlock() }
        return _activeCapabilities
    }
    private func setActiveCapabilities(_ caps: SampleCapabilities) -> SampleCapabilities {
        capLock.lock(); defer { capLock.unlock() }
        let old = _activeCapabilities
        _activeCapabilities = caps
        return old
    }

    init(options: CLIOptions) {
        self.options = options
        self.configURL = options.configURL
        self.assignmentOverride = options.assignmentOverride
        let loaded = UnderlayConfig.load(from: options.configURL)
        self.config = loaded
        let packsDir = UnderlayConfig.defaultPacksDirectoryURL(configURL: options.configURL)
        let store = PackStore(packsDirectory: packsDir, sentinelDirectory: options.configURL.deletingLastPathComponent())
        self.packStore = store
        if store.hadUncleanUserPackBoot() {
            self.bootFallbackTriggered = true
            store.clearLoadingSentinel()
        }
        let tb = DarwinProcessProbe.timebase()
        let gap = max(300, Double(max(loaded.intervalAcMs, loaded.intervalBatteryMs)) / 1000 * 2.5)
        let procSampler = ProcessSampler(probe: DarwinProcessProbe(), timebaseNumer: tb.numer, timebaseDenom: tb.denom, maxSampleGapSeconds: gap, topLimit: 16)
        let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: options.configURL)
        self.engine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: feedsDir), historyCapacity: 256, maxSampleGapSeconds: gap, processSampler: procSampler)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menu.delegate = self; item.menu = menu; statusItem = item
        updateStatusIcon(force: true)

        state.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        state.isOnBattery = readIsOnBattery()
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<AppController>.fromOpaque(context).takeUnretainedValue().updatePower()
        }, context)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .defaultMode) }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(locked), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(unlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(powerModeChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        center.addObserver(self, selector: #selector(thermalStateChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)

        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        watcher = ConfigDirectoryWatcher(configURL: configURL) { [weak self] next in
            DispatchQueue.main.async {
                guard let self, next != self.config else { return }
                let needsRebuild = next.builtInAssignment != self.config.builtInAssignment
                    || next.externalAssignment != self.config.externalAssignment
                    || next.displayAssignments != self.config.displayAssignments
                    || next.hideInScreenCapture != self.config.hideInScreenCapture
                self.config = next
                if needsRebuild { self.rebuildDisplays() } else { self.reschedule() }
            }
        }
        watcher?.start()
        packStore.startWatching { [weak self] in
            DispatchQueue.main.async { self?.rebuildDisplays() }
        }
        rebuildDisplays()
        if let duration = options.duration {
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.quit() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        initialBurstWork?.cancel(); initialBurstWork = nil
        timer?.cancel(); timer = nil
        watcher?.stop(); packStore.stopWatching()
        packStore.clearLoadingSentinel()
        if let powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode)
            CFRunLoopSourceInvalidate(powerSource)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        controllers.forEach { $0.teardown() }
    }

    func readIsOnBattery() -> Bool {
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            return (source as String) == kIOPSBatteryPowerValue
        }
        return state.isOnBattery
    }
    func updatePower() { state.isOnBattery = readIsOnBattery(); reschedule() }
    @objc func sleeping() { state.isSleeping = true; reschedule() }
    @objc func waking() {
        state.isSleeping = false
        tickQueue.async { [weak self] in
            self?.engine.resetProcessBaselines()
            self?.engine.resetPowerBaselines()
            self?.engine.resetStorageBaselines()
            self?.engine.resetAIQuotasBaselines()
            self?.engine.resetNetworkRouteBaselines()
            self?.engine.resetDevPortsBaselines()
            self?.engine.resetEgressAtlasBaselines()
            self?.purgeableNextDueNs = 0
            self?.lastPurgeableRunNs = 0
            self?.lastPurgeableFreeBytes = nil
            self?.aiQuotasNextDueNs = 0
        }
        reschedule()
    }
    @objc func locked() { state.isScreenLocked = true; reschedule() }
    @objc func unlocked() {
        state.isScreenLocked = false
        tickQueue.async { [weak self] in
            self?.engine.resetProcessBaselines()
            self?.engine.resetPowerBaselines()
            self?.engine.resetStorageBaselines()
            self?.engine.resetAIQuotasBaselines()
            self?.engine.resetNetworkRouteBaselines()
            self?.engine.resetDevPortsBaselines()
            self?.engine.resetEgressAtlasBaselines()
            self?.purgeableNextDueNs = 0
            self?.lastPurgeableRunNs = 0
            self?.lastPurgeableFreeBytes = nil
            self?.aiQuotasNextDueNs = 0
        }
        reschedule()
    }
    @objc func powerModeChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            self.reschedule()
        }
    }
    @objc func thermalStateChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.getActiveCapabilities().contains(.power),
                  case .active = PowerPolicy.decide(state: self.state, config: self.config) else { return }
            let gen = self.generation
            let onBattery = self.state.isOnBattery
            self.tickQueue.async { [weak self] in
                self?.emitSample(runProcNow: false, allowPurgeable: false, gen: gen, onBattery: onBattery)
            }
        }
    }
    @objc func screensChanged() {
        screenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuildDisplays() }
        screenWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    @objc func occlusionChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, controllers.contains(where: { $0.window === window }) else { return }
        state.allSurfacesOccluded = !controllers.isEmpty && controllers.allSatisfy(\.isOccluded)
        updateActiveCapabilities()
        reschedule()
        if !state.allSurfacesOccluded, let frame = lastFrame,
           let controller = controllers.first(where: { $0.window === window && !$0.isOccluded }) {
            record(controller.render(frame: frame, force: true), for: controller)
        }
    }

    private func updateActiveCapabilities() {
        var caps: SampleCapabilities = [.coreFast]
        for c in controllers where !c.isOccluded {
            let g = c.requiredGroups
            if g.contains(.perCore) { caps.insert(.perCore) }
            if g.contains(.network) { caps.insert(.network) }
            if g.contains(.processes) { caps.insert(.processes) }
            if g.contains(.power) { caps.insert(.power) }
            if g.contains(.storage) { caps.insert(.storage) }
            if g.contains(.storagePurgeable) { caps.insert(.storage); caps.insert(.storagePurgeable) }
            if g.contains(.aiQuotas) { caps.insert(.aiQuotas) }
            if g.contains(.networkRoute) { caps.insert(.networkRoute) }
            if g.contains(.codingAgents) { caps.insert(.codingAgents) }
            if g.contains(.devPulse) { caps.insert(.devPulse) }
            if g.contains(.devPorts) { caps.insert(.devPorts) }
            if g.contains(.egressAtlas) { caps.insert(.egressAtlas) }
        }
        let prev = setActiveCapabilities(caps)
        let anyProcDomainActive = !caps.intersection([.processes, .codingAgents, .devPulse]).isEmpty
        if prev.contains(.processes) && !caps.contains(.processes) {
            clearStaleProcessSnapshot()
            tickQueue.async { [weak self] in
                if !anyProcDomainActive {
                    self?.engine.resetProcessBaselines()
                } else {
                    self?.engine.clearLastProcessSnapshot()
                }
            }
        }
        if prev.contains(.codingAgents) && !caps.contains(.codingAgents) {
            clearStaleCodingAgentsSnapshot()
            tickQueue.async { [weak self] in
                self?.engine.resetCodingAgentsBaselines()
                if !anyProcDomainActive {
                    self?.engine.resetProcessBaselines()
                }
            }
        }
        if prev.contains(.devPulse) && !caps.contains(.devPulse) {
            clearStaleDevPulseSnapshot()
            tickQueue.async { [weak self] in
                self?.engine.resetDevPulseBaselines()
                if !anyProcDomainActive {
                    self?.engine.resetProcessBaselines()
                }
            }
        }
        if prev.contains(.devPorts) && !caps.contains(.devPorts) {
            clearStaleDevPortsSnapshot()
            tickQueue.async { [weak self] in self?.engine.resetDevPortsBaselines() }
        }
        if prev.contains(.egressAtlas) && !caps.contains(.egressAtlas) {
            clearStaleEgressAtlasSnapshot()
            tickQueue.async { [weak self] in self?.engine.resetEgressAtlasBaselines() }
        }
        if prev.contains(.power) && !caps.contains(.power) {
            clearStalePowerSnapshot()
            tickQueue.async { [weak self] in self?.engine.resetPowerBaselines() }
        }
        if prev.contains(.storage) && !caps.contains(.storage) {
            clearStaleStorageSnapshot()
            tickQueue.async { [weak self] in
                self?.engine.resetStorageBaselines()
                self?.purgeableNextDueNs = 0
                self?.lastPurgeableRunNs = 0
                self?.lastPurgeableFreeBytes = nil
            }
        } else if prev.contains(.storagePurgeable) && !caps.contains(.storagePurgeable) {
            tickQueue.async { [weak self] in
                self?.engine.clearPurgeableCache()
                self?.purgeableNextDueNs = 0
                self?.lastPurgeableRunNs = 0
                self?.lastPurgeableFreeBytes = nil
            }
        } else if !prev.contains(.storagePurgeable) && caps.contains(.storagePurgeable) {
            tickQueue.async { [weak self] in
                self?.purgeableNextDueNs = 0
            }
        }
        if prev.contains(.aiQuotas) && !caps.contains(.aiQuotas) {
            clearStaleAIQuotasSnapshot()
            tickQueue.async { [weak self] in
                self?.engine.resetAIQuotasBaselines()
                self?.aiQuotasNextDueNs = 0
            }
        } else if !prev.contains(.aiQuotas) && caps.contains(.aiQuotas) {
            tickQueue.async { [weak self] in
                self?.aiQuotasNextDueNs = 0
            }
        }
        if prev.contains(.networkRoute) && !caps.contains(.networkRoute) {
            clearStaleNetworkRouteSnapshot()
            tickQueue.async { [weak self] in self?.engine.resetNetworkRouteBaselines() }
        }
    }

    private func clearStaleProcessSnapshot() {
        if let existing = lastFrame, existing.snapshot.processes != nil {
            var snap = existing.snapshot
            snap.processes = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
        updateStatusIcon()
    }

    private func clearStalePowerSnapshot() {
        if let existing = lastFrame, existing.snapshot.power != nil {
            var snap = existing.snapshot
            snap.power = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleStorageSnapshot() {
        if let existing = lastFrame, existing.snapshot.storage != nil {
            var snap = existing.snapshot
            snap.storage = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleAIQuotasSnapshot() {
        if let existing = lastFrame, existing.snapshot.aiQuotas != nil {
            var snap = existing.snapshot
            snap.aiQuotas = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleNetworkRouteSnapshot() {
        if let existing = lastFrame, existing.snapshot.networkRoute != nil {
            var snap = existing.snapshot
            snap.networkRoute = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleCodingAgentsSnapshot() {
        if let existing = lastFrame, existing.snapshot.codingAgents != nil {
            var snap = existing.snapshot
            snap.codingAgents = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleDevPulseSnapshot() {
        if let existing = lastFrame, existing.snapshot.devPulse != nil {
            var snap = existing.snapshot
            snap.devPulse = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleDevPortsSnapshot() {
        if let existing = lastFrame, existing.snapshot.devPorts != nil {
            var snap = existing.snapshot
            snap.devPorts = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    private func clearStaleEgressAtlasSnapshot() {
        if let existing = lastFrame, existing.snapshot.egressAtlas != nil {
            var snap = existing.snapshot
            snap.egressAtlas = nil
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
    }

    func rebuildDisplays() {
        struct ControllerKey: Hashable { let displayID: CGDirectDisplayID; let packID: String; let mode: PackMode }
        var priorHiddenByController: [ControllerKey: Set<String>] = [:]
        for ctrl in controllers {
            priorHiddenByController[ControllerKey(displayID: ctrl.identity.displayID, packID: ctrl.pack.id, mode: ctrl.mode)] = ctrl.hiddenPanels
        }
        controllers.forEach { $0.teardown() }; controllers.removeAll()
        var loadedAnyUserPack = false
        var aggregate = ResourceEstimate()
        budgetDowngradedDisplays = 0
        budgetSkippedDisplays = 0
        if !state.isHidden {
            for screen in NSScreen.screens {
                guard let identity = DisplayIdentity(screen: screen) else { continue }
                let assignment = assignmentOverride ?? config.resolveAssignment(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
                guard case .pack(let packID, let mode) = assignment else { continue }
                let desc = bootFallbackTriggered ? nil : packStore.pack(id: packID)
                let resolvedPack: CompiledPack
                if let desc {
                    if desc.isUserPack {
                        packStore.markLoadingUserPack()
                        loadedAnyUserPack = true
                    }
                    resolvedPack = desc.pack
                } else {
                    resolvedPack = packStore.fallbackPack
                }
                func buildIfFits(_ pack: CompiledPack, _ requestedMode: PackMode) -> Result<DisplaySurfaceController, DisplaySurfaceController.InitFailure> {
                    let prevHidden = priorHiddenByController[ControllerKey(displayID: identity.displayID, packID: pack.id, mode: requestedMode)] ?? []
                    let hidden = lastFrame?.hiddenPanels(for: pack, preserving: prevHidden) ?? prevHidden
                    switch DisplaySurfaceController.resolvePlan(screen: screen, pack: pack, mode: requestedMode, aggregateBudgetUsed: aggregate, hiddenPanels: hidden) {
                    case .failure(let reason):
                        return .failure(reason)
                    case .success(let plan):
                        if let ctrl = DisplaySurfaceController(screen: screen, pack: pack, mode: requestedMode, hideInScreenCapture: config.hideInScreenCapture, plan: plan, hiddenPanels: hidden) {
                            return .success(ctrl)
                        }
                        return .failure(.invalidLayout)
                    }
                }
                switch buildIfFits(resolvedPack, mode) {
                case .success(let controller):
                    aggregate = aggregate.adding(controller.plan.resources)
                    controllers.append(controller)
                case .failure(.budgetExceeded):
                    if mode == .full, case .success(let compact) = buildIfFits(resolvedPack, .compact) {
                        budgetDowngradedDisplays += 1
                        NSLog("Underlay downgraded display %@ to compact mode to stay within aggregate multi-display raster budget", identity.name)
                        aggregate = aggregate.adding(compact.plan.resources)
                        controllers.append(compact)
                    } else if case .success(let fallbackCompact) = buildIfFits(packStore.fallbackPack, .compact) {
                        budgetDowngradedDisplays += 1
                        NSLog("Underlay downgraded display %@ to fallback compact mode to stay within aggregate multi-display raster budget", identity.name)
                        aggregate = aggregate.adding(fallbackCompact.plan.resources)
                        controllers.append(fallbackCompact)
                    } else {
                        budgetSkippedDisplays += 1
                        NSLog("Underlay skipped display %@ because aggregate multi-display raster budget is exhausted", identity.name)
                    }
                case .failure(.invalidLayout):
                    if case .success(let fallback) = buildIfFits(packStore.fallbackPack, mode) {
                        aggregate = aggregate.adding(fallback.plan.resources)
                        controllers.append(fallback)
                    } else if mode == .full, case .success(let fallbackCompact) = buildIfFits(packStore.fallbackPack, .compact) {
                        budgetDowngradedDisplays += 1
                        aggregate = aggregate.adding(fallbackCompact.plan.resources)
                        controllers.append(fallbackCompact)
                    }
                }
            }
        }
        if loadedAnyUserPack { sentinelTicksRemaining = 2 } else { sentinelTicksRemaining = 0; packStore.clearLoadingSentinel() }
        state.hasActiveDisplays = !controllers.isEmpty
        state.allSurfacesOccluded = !controllers.isEmpty && controllers.allSatisfy(\.isOccluded)
        updateActiveCapabilities()
        if let frame = lastFrame {
            for controller in controllers { record(controller.render(frame: frame, force: true), for: controller) }
        }
        reschedule()
    }

    private func activeRunaways(verifyAlive: Bool = false) -> [ProcessRow] {
        let rows = (lastFrame?.snapshot.processes?.runaways ?? []).filter { !ignoredRunaways.contains($0.key) }
        guard verifyAlive else { return rows }
        return rows.filter { DarwinProcessProbe.verifyStartAbstime(pid: $0.key.pid, expected: $0.key.startAbstime) }
    }

    private func removeRunawayFromLastFrame(_ key: ProcessKey) {
        if let existing = lastFrame, var procs = existing.snapshot.processes {
            procs.runaways.removeAll { $0.key == key }
            var snap = existing.snapshot
            snap.processes = procs
            lastFrame = RenderFrame(
                snapshot: snap,
                cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
                netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
                powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
                diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
                netRttHistory: existing.netRttHistory,
                packError: existing.packError, ignoredProcessKeys: ignoredRunaways
            )
        }
        updateStatusIcon()
    }

    private func updateStatusIcon(force: Bool = false) {
        let topFlag = activeRunaways().first?.flag ?? .none
        guard force || topFlag != lastStatusDot else { return }
        lastStatusDot = topFlag
        let image: NSImage
        if topFlag == .none {
            image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.black.setFill()
                for (y, width) in [(12.0, 14.0), (8.0, 10.0), (4.0, 6.0)] { NSRect(x: 2, y: y, width: width, height: 2).fill() }
                return true
            }
            image.isTemplate = true
        } else {
            let dotColor: NSColor = topFlag == .wakeups
                ? NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1.0)
                : NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1.0)
            image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.labelColor.setFill()
                for (y, width) in [(12.0, 10.0), (8.0, 10.0), (4.0, 6.0)] { NSRect(x: 2, y: y, width: width, height: 2).fill() }
                dotColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12.5, y: 11.5, width: 5, height: 5)).fill()
                return true
            }
            image.isTemplate = false
        }
        statusItem?.button?.image = image
    }

    private func frameWithIgnored(_ frame: RenderFrame) -> RenderFrame {
        RenderFrame(
            snapshot: frame.snapshot,
            cpuHistory: frame.cpuHistory, memoryHistory: frame.memoryHistory,
            netRxHistory: frame.netRxHistory, netTxHistory: frame.netTxHistory,
            powerWattsHistory: frame.powerWattsHistory, powerSystemWattsHistory: frame.powerSystemWattsHistory,
            diskReadHistory: frame.diskReadHistory, diskWriteHistory: frame.diskWriteHistory,
            netRttHistory: frame.netRttHistory,
            packError: frame.packError, ignoredProcessKeys: ignoredRunaways
        )
    }

    private func emitSample(runProcNow: Bool, allowPurgeable: Bool = true, gen: Int, onBattery: Bool) {
        var caps = getActiveCapabilities()
        if !runProcNow { caps.remove(.processes); caps.remove(.codingAgents); caps.remove(.devPulse); caps.remove(.devPorts); caps.remove(.egressAtlas) }
        let nowNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
        var ranPurgeable = false
        if caps.contains(.storagePurgeable) {
            if allowPurgeable && caps.contains(.storage) && (purgeableNextDueNs == 0 || nowNs >= purgeableNextDueNs) {
                ranPurgeable = true
            } else {
                caps.remove(.storagePurgeable)
            }
        }
        var ranAIQuotas = false
        if caps.contains(.aiQuotas) {
            if aiQuotasNextDueNs == 0 || nowNs >= aiQuotasNextDueNs {
                ranAIQuotas = true
            } else {
                caps.remove(.aiQuotas)
            }
        }
        let snapshot = engine.sample(
            at: nowNs,
            wallUnixSeconds: Date().timeIntervalSince1970,
            capabilities: caps,
            isOnBattery: onBattery
        )
        if ranAIQuotas {
            let cadenceNs: UInt64 = onBattery ? 30_000_000_000 : 10_000_000_000
            aiQuotasNextDueNs = nowNs &+ cadenceNs
        }
        if ranPurgeable {
            let cadenceNs: UInt64 = onBattery ? 120_000_000_000 : 60_000_000_000
            lastPurgeableRunNs = nowNs
            purgeableNextDueNs = nowNs &+ cadenceNs
            lastPurgeableFreeBytes = (snapshot.storage?.spaceAvailable == true) ? snapshot.storage?.freeBytes : nil
        } else if let prevFree = lastPurgeableFreeBytes, let st = snapshot.storage, st.spaceAvailable, st.totalBytes > 0 {
            let delta = st.freeBytes > prevFree ? (st.freeBytes - prevFree) : (prevFree - st.freeBytes)
            let triggerBytes = min(UInt64(1_073_741_824), max(UInt64(64 * 1_048_576), st.totalBytes / 100))
            if delta >= triggerBytes {
                // Bound delta-triggered CacheDelete refreshes to at most once per 10 seconds during sustained writes.
                let minDue = lastPurgeableRunNs &+ 10_000_000_000
                purgeableNextDueNs = min(purgeableNextDueNs, minDue)
            }
        }
        let rawFrame = RenderFrame(
            snapshot: snapshot,
            cpuHistory: engine.cpuHistory.orderedElements(),
            memoryHistory: engine.memoryHistory.orderedElements(),
            netRxHistory: engine.netRxHistory.orderedElements(),
            netTxHistory: engine.netTxHistory.orderedElements(),
            powerWattsHistory: engine.powerWattsHistory.orderedElements(),
            powerSystemWattsHistory: engine.powerSystemWattsHistory.orderedElements(),
            diskReadHistory: engine.diskReadHistory.orderedElements(),
            diskWriteHistory: engine.diskWriteHistory.orderedElements(),
            netRttHistory: engine.netRttHistory.orderedElements(),
            packError: packStore.lastErrorSummary()
        )
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen else { return }
            let frame = self.frameWithIgnored(rawFrame)
            self.lastFrame = frame; self.ticks += 1
            self.updateStatusIcon()
            if self.sentinelTicksRemaining > 0 {
                self.sentinelTicksRemaining -= 1
                if self.sentinelTicksRemaining == 0 { self.packStore.clearLoadingSentinel() }
            }
            let collapseChanged = self.controllers.contains { ctrl in
                guard !ctrl.isOccluded else { return false }
                let nextHidden = frame.hiddenPanels(
                    for: ctrl.pack,
                    among: ctrl.plan.collapsiblePanelIDs,
                    preserving: ctrl.hiddenPanels
                )
                return nextHidden != ctrl.hiddenPanels
            }
            if collapseChanged {
                self.rebuildDisplays()
                return
            }
            for controller in self.controllers where !controller.isOccluded {
                self.record(controller.render(frame: frame), for: controller)
            }
        }
    }

    func reschedule() {
        let next = PowerPolicy.decide(state: state, config: config)
        guard next != decision || state.isOnBattery != scheduledOnBattery else { return }
        decision = next; scheduledOnBattery = state.isOnBattery; generation += 1
        initialBurstWork?.cancel(); initialBurstWork = nil
        timer?.cancel(); timer = nil
        guard case let .active(interval, leeway) = next else {
            clearStaleProcessSnapshot()
            clearStalePowerSnapshot()
            clearStaleStorageSnapshot()
            clearStaleAIQuotasSnapshot()
            clearStaleNetworkRouteSnapshot()
            clearStaleCodingAgentsSnapshot()
            clearStaleDevPulseSnapshot()
            clearStaleDevPortsSnapshot()
            clearStaleEgressAtlasSnapshot()
            return
        }
        let gen = generation
        let onBattery = state.isOnBattery
        let procMod = onBattery ? max(1, 9_000 / max(1, interval)) : max(1, 4_000 / max(1, interval))
        var tickIndex = 0
        let timer = DispatchSource.makeTimerSource(queue: tickQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(interval), leeway: .milliseconds(leeway))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let runProcNow = (tickIndex == 0 || tickIndex % procMod == 0)
            tickIndex += 1
            self.emitSample(runProcNow: runProcNow, allowPurgeable: true, gen: gen, onBattery: onBattery)
        }
        self.timer = timer; timer.resume()
        // Follow initial baseline with a quick 400ms delta so CPU, NET, DISK, and PROC populate immediately without duplicating CacheDelete XPC.
        let burst = DispatchWorkItem { [weak self] in
            self?.emitSample(runProcNow: true, allowPurgeable: false, gen: gen, onBattery: onBattery)
        }
        self.initialBurstWork = burst
        tickQueue.asyncAfter(deadline: .now() + .milliseconds(400), execute: burst)
    }

    func record(_ duration: Double?, for controller: DisplaySurfaceController) {
        guard let duration else { skipped += 1; return }
        renderedDisplayIDs.insert(controller.identity.displayID)
        blits += 1; if renderTimes.count < 10_000 { renderTimes.append(duration) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        let impact = selfImpact(sinceLaunch: false)
        let statusLine: String
        if case let .paused(reason) = PowerPolicy.decide(state: state, config: config) {
            statusLine = String(format: "%@ · %.0f MiB", reason.label, impact.0)
        } else if let q = lastFrame?.snapshot.quantized {
            statusLine = String(format: "CPU %d%% · MEM %d%% (%@) · %.0f MiB", q.cpuPercent, q.memoryPercent, q.memoryPressure.label, impact.0)
        } else {
            statusLine = String(format: "Starting telemetry · %.0f MiB", impact.0)
        }
        add(statusLine, nil)
        if let err = packStore.lastErrorSummary() {
            add("⚠ Pack Error: \(err.prefix(64))", nil)
        }
        if bootFallbackTriggered {
            add("Recovered to built-in Ricer after unclean exit", nil)
        }

        let culprits = activeRunaways(verifyAlive: true)
        if culprits.isEmpty && lastStatusDot != .none {
            clearStaleProcessSnapshot()
        }
        if !culprits.isEmpty {
            menu.addItem(.separator())
            add("Needs Attention", nil)
            let cores = Double(lastFrame?.logicalCoreCount ?? max(1, ProcessInfo.processInfo.processorCount))
            func populateCulpritActions(_ target: NSMenu, row: ProcessRow) {
                let canQuit = Self.canSafelySignal(row: row)
                let quitItem = NSMenuItem(
                    title: "Quit \(row.name) (SIGTERM)…",
                    action: canQuit ? #selector(confirmQuitProcess(_:)) : nil,
                    keyEquivalent: ""
                )
                quitItem.target = self
                quitItem.isEnabled = canQuit
                quitItem.representedObject = row
                if !canQuit { quitItem.toolTip = "Owned by another user or protected macOS system process" }
                target.addItem(quitItem)

                let copyItem = NSMenuItem(title: "Copy \"kill \(row.key.pid)\"", action: #selector(copyKillCommand(_:)), keyEquivalent: "")
                copyItem.target = self
                copyItem.representedObject = row
                target.addItem(copyItem)

                let ignoreItem = NSMenuItem(title: "Ignore for This Run", action: #selector(ignoreRunawayProcess(_:)), keyEquivalent: "")
                ignoreItem.target = self
                ignoreItem.representedObject = row
                target.addItem(ignoreItem)
            }
            if culprits.count == 1, let row = culprits.first {
                let macPct = row.cpuPercent / cores
                let coresVal = row.cpuPercent / 100.0
                let memStr = formatBytes(Double(row.footprintBytes))
                add("● \(row.name) · \(formatRunawayTag(row))", nil)
                add(String(format: "   PID %d · %.2fc (%.1f%% Mac) · %@", row.key.pid, coresVal, macPct, memStr), nil)
                populateCulpritActions(menu, row: row)
            } else {
                for row in culprits.prefix(3) {
                    let macPct = row.cpuPercent / cores
                    let title = String(format: "● %@ · %@ (%.1f%% Mac)", row.name, formatRunawayTag(row), macPct)
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    let sub = NSMenu(title: row.name)
                    addTo(sub, String(format: "PID %d · %.2fc · %@", row.key.pid, row.cpuPercent / 100.0, formatBytes(Double(row.footprintBytes))), nil)
                    sub.addItem(.separator())
                    populateCulpritActions(sub, row: row)
                    item.submenu = sub
                    menu.addItem(item)
                }
            }
        }
        menu.addItem(.separator())

        let descriptors = packStore.allDescriptors()
        let screens = NSScreen.screens.compactMap { DisplayIdentity(screen: $0) }

        func populateDisplayMenu(_ targetMenu: NSMenu, identity: DisplayIdentity) {
            let current = assignmentOverride ?? config.resolveAssignment(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
            let activePackID: String
            let activeMode: PackMode?
            switch current {
            case .pack(let id, let mode): activePackID = id; activeMode = mode
            case .off: activePackID = "ricer"; activeMode = nil
            }
            for mode in PackMode.allCases {
                let item = NSMenuItem(title: mode.label, action: #selector(selectAssignment(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [identity.uuid ?? "", identity.isBuiltIn ? "1" : "0", "\(activePackID):\(mode.rawValue)"]
                item.state = (activeMode == mode) ? .on : .off
                targetMenu.addItem(item)
            }
            let offItem = NSMenuItem(title: "Off", action: #selector(selectAssignment(_:)), keyEquivalent: "")
            offItem.target = self
            offItem.representedObject = [identity.uuid ?? "", identity.isBuiltIn ? "1" : "0", "off"]
            offItem.state = (current == .off) ? .on : .off
            targetMenu.addItem(offItem)
            targetMenu.addItem(.separator())

            let modeForPack = activeMode ?? .full
            let builtIns = descriptors.filter { !$0.isUserPack }
            let cockpits = builtIns.filter { BuiltInPacks.curatedCockpitIDs.contains($0.id) }
            let themes = builtIns.filter { !BuiltInPacks.curatedCockpitIDs.contains($0.id) }
            let userPacks = descriptors.filter { $0.isUserPack }
            for desc in cockpits {
                let item = NSMenuItem(title: desc.name, action: #selector(selectAssignment(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [identity.uuid ?? "", identity.isBuiltIn ? "1" : "0", "\(desc.id):\(modeForPack.rawValue)"]
                item.state = (activeMode != nil && activePackID == desc.id) ? .on : .off
                targetMenu.addItem(item)
            }
            if !cockpits.isEmpty && !themes.isEmpty {
                targetMenu.addItem(.separator())
            }
            for desc in themes {
                let item = NSMenuItem(title: desc.name, action: #selector(selectAssignment(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [identity.uuid ?? "", identity.isBuiltIn ? "1" : "0", "\(desc.id):\(modeForPack.rawValue)"]
                item.state = (activeMode != nil && activePackID == desc.id) ? .on : .off
                targetMenu.addItem(item)
            }
            if !userPacks.isEmpty {
                targetMenu.addItem(.separator())
                for desc in userPacks {
                    let item = NSMenuItem(title: "\(desc.name) (Custom)", action: #selector(selectAssignment(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = [identity.uuid ?? "", identity.isBuiltIn ? "1" : "0", "\(desc.id):\(modeForPack.rawValue)"]
                    item.state = (activeMode != nil && activePackID == desc.id) ? .on : .off
                    targetMenu.addItem(item)
                }
            }
        }

        if screens.count == 1, let only = screens.first {
            // Single display: zero submenus — 1-click mode toggle + 1-click pack switching!
            populateDisplayMenu(menu, identity: only)
        } else {
            // Multiple displays: 1-level submenu per display with live pack/mode inline.
            for identity in screens {
                let current = assignmentOverride ?? config.resolveAssignment(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
                let summary: String
                switch current {
                case .off: summary = "Off"
                case .pack(let id, let mode):
                    let packName = descriptors.first { $0.id == id }?.name ?? id
                    summary = "\(packName) · \(mode == .full ? "Full" : "Compact")"
                }
                let item = NSMenuItem(title: "\(identity.name) — \(summary)", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: identity.name)
                populateDisplayMenu(sub, identity: identity)
                item.submenu = sub
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let customItem = NSMenuItem(title: "Customize", action: nil, keyEquivalent: "")
        let customMenu = NSMenu(title: "Customize")
        addTo(customMenu, "Duplicate & Edit Current Pack…", #selector(duplicateCurrentPack))
        addTo(customMenu, "Open Packs Folder…", #selector(openPacksFolder))
        customMenu.addItem(.separator())
        addTo(customMenu, "Restore Built-in Default (Ricer)", #selector(restoreDefaultPack))
        customItem.submenu = customMenu
        menu.addItem(customItem)

        let settingsItem = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let settingsMenu = NSMenu(title: "Settings")
        addTo(settingsMenu, "Pause on Low Power Mode", #selector(toggleLowPower), checked: config.pauseOnLowPower)
        addTo(settingsMenu, "Exclude from Screen Capture (Best Effort)", #selector(toggleCapture), checked: config.hideInScreenCapture, toolTip: "Uses NSWindow.sharingType = .none (best effort on macOS). Use Hide Underlay to completely remove desktop surfaces.")
        settingsMenu.addItem(.separator())
        addTo(settingsMenu, "Open Config File…", #selector(openConfig))
        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        add(state.isHidden ? "Show Underlay" : "Hide Underlay", #selector(toggleHidden), key: "h")
        add("Quit Underlay", #selector(quit), key: "q")
    }

    func add(_ title: String, _ action: Selector?, checked: Bool = false, key: String = "", toolTip: String? = nil) {
        addTo(menu, title, action, checked: checked, key: key, toolTip: toolTip)
    }
    func addTo(_ targetMenu: NSMenu, _ title: String, _ action: Selector?, checked: Bool = false, key: String = "", toolTip: String? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self; item.isEnabled = action != nil; item.state = checked ? .on : .off; item.toolTip = toolTip
        targetMenu.addItem(item)
    }

    func save() { do { try config.saveAtomically(to: configURL) } catch { NSLog("Cannot save Underlay config: %@", error.localizedDescription) } }

    @objc func selectAssignment(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], values.count == 3,
              let parsed = DisplayAssignment.parse(values[2]) else { return }
        assignmentOverride = nil; bootFallbackTriggered = false
        if !values[0].isEmpty { config.setAssignment(parsed, forDisplayUUID: values[0]) }
        else if values[1] == "1" { config.builtInAssignment = parsed }
        else { config.externalAssignment = parsed }
        save(); rebuildDisplays()
    }

    @objc func duplicateCurrentPack() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let identity = screen.flatMap { DisplayIdentity(screen: $0) }
        let matched = identity.flatMap { id in controllers.first { $0.identity.displayID == id.displayID } } ?? controllers.first
        let activeID = matched?.pack.id ?? "ricer"
        let activeMode = matched?.mode ?? .full
        do {
            let (newID, url) = try packStore.duplicatePack(id: activeID)
            assignmentOverride = nil; bootFallbackTriggered = false
            if let identity {
                if let uuid = identity.uuid { config.setAssignment(.pack(id: newID, mode: activeMode), forDisplayUUID: uuid) }
                else if identity.isBuiltIn { config.builtInAssignment = .pack(id: newID, mode: activeMode) }
                else { config.externalAssignment = .pack(id: newID, mode: activeMode) }
                save()
            }
            rebuildDisplays()
            NSWorkspace.shared.activateFileViewerSelecting([url])
            NSWorkspace.shared.open(url)
        } catch {
            NSLog("Cannot duplicate Underlay pack: %@", error.localizedDescription)
        }
    }

    @objc func openPacksFolder() {
        try? FileManager.default.createDirectory(at: packStore.packsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(packStore.packsDirectory)
    }

    @objc func restoreDefaultPack() {
        assignmentOverride = nil; bootFallbackTriggered = false
        config.builtInAssignment = .pack(id: "ricer", mode: .full)
        config.externalAssignment = .pack(id: "ricer", mode: .full)
        config.displayAssignments.removeAll()
        save(); rebuildDisplays()
    }

    @objc func toggleHidden() { state.isHidden.toggle(); rebuildDisplays() }
    @objc func toggleLowPower() { config.pauseOnLowPower.toggle(); save(); reschedule() }
    @objc func toggleCapture() { config.hideInScreenCapture.toggle(); save(); rebuildDisplays() }
    @objc func openConfig() { if !FileManager.default.fileExists(atPath: configURL.path) { save() }; NSWorkspace.shared.open(configURL) }

    func selfImpact(sinceLaunch: Bool = false) -> (Double, Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        let now = ProcessInfo.processInfo.systemUptime
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ns = Double(usage.ri_user_time &+ usage.ri_system_time) * Double(tb.numer) / Double(tb.denom)
        let cpu = status == 0 ? ns / 1e9 : 0
        let previous = sinceLaunch ? (time: started, cpu: 0.0) : (lastCPU ?? (started, 0))
        let percent = max(0, cpu - previous.cpu) / max(0.001, now - previous.time) * 100
        if !sinceLaunch { lastCPU = (now, cpu) }
        return (result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0, percent)
    }

    private static let protectedProcessNames: Set<String> = [
        "WindowServer", "loginwindow", "Finder", "Dock", "SystemUIServer", "launchd", "kernel_task", "Underlay"
    ]

    private static func canSafelySignal(row: ProcessRow) -> Bool {
        guard row.key.pid > 1, row.key.pid != getpid() else { return false }
        if protectedProcessNames.contains(row.name) { return false }
        if let path = row.executablePath {
            let base = (path as NSString).lastPathComponent
            if protectedProcessNames.contains(base) || path.hasPrefix("/System/Library/CoreServices/") { return false }
        }
        guard let owner = DarwinProcessProbe.ownerUID(pid: row.key.pid), owner == getuid() else { return false }
        return true
    }

    @objc func confirmQuitProcess(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? ProcessRow else { return }
        let cores = Double(lastFrame?.logicalCoreCount ?? max(1, ProcessInfo.processInfo.processorCount))
        let macPct = row.cpuPercent / cores
        let coresVal = row.cpuPercent / 100.0
        var details = [
            String(format: "PID %d%@ · %.2fc (%.1f%% Mac) · %@",
                   row.key.pid,
                   row.parentPid.map { " · PPID \($0)" } ?? "",
                   coresVal, macPct, formatBytes(Double(row.footprintBytes))),
            "Flag: \(formatRunawayTag(row))"
        ]
        if let path = row.executablePath, !path.isEmpty {
            details.append("Path: \(path)")
        }
        details.append("\nSends SIGTERM so the process can exit cleanly.")

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit \"\(row.name)\"?"
        alert.informativeText = details.joined(separator: "\n")
        alert.addButton(withTitle: "Cancel")
        let quitBtn = alert.addButton(withTitle: "Quit Process")
        quitBtn.hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        guard Self.canSafelySignal(row: row),
              DarwinProcessProbe.verifyStartAbstime(pid: row.key.pid, expected: row.key.startAbstime) else {
            removeRunawayFromLastFrame(row.key)
            let info = NSAlert()
            info.alertStyle = .informational
            info.messageText = "\"\(row.name)\" already exited or changed."
            info.informativeText = "No signal was sent."
            info.addButton(withTitle: "OK")
            info.runModal()
            return
        }

        if Darwin.kill(row.key.pid, SIGTERM) != 0 {
            let err = errno
            NSLog("Failed to SIGTERM pid %d: errno=%d", row.key.pid, err)
            let fail = NSAlert()
            fail.alertStyle = .informational
            fail.messageText = "Could not quit \"\(row.name)\"."
            fail.informativeText = String(cString: strerror(err))
            fail.addButton(withTitle: "OK")
            fail.runModal()
            return
        }
        if getActiveCapabilities().contains(.processes), case .active = PowerPolicy.decide(state: state, config: config) {
            let gen = generation
            let onBattery = state.isOnBattery
            tickQueue.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
                self?.emitSample(runProcNow: true, gen: gen, onBattery: onBattery)
            }
        } else {
            removeRunawayFromLastFrame(row.key)
        }
    }

    @objc func copyKillCommand(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? ProcessRow else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("kill \(row.key.pid)", forType: .string)
    }

    @objc func ignoreRunawayProcess(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? ProcessRow else { return }
        ignoredRunaways.insert(row.key)
        if ignoredRunaways.count > 64 {
            ignoredRunaways = ignoredRunaways.filter { DarwinProcessProbe.verifyStartAbstime(pid: $0.pid, expected: $0.startAbstime) }
        }
        updateStatusIcon()
        if let existing = lastFrame {
            let updated = frameWithIgnored(existing)
            lastFrame = updated
            for controller in controllers where !controller.isOccluded {
                record(controller.render(frame: updated, force: true), for: controller)
            }
        }
    }

    @objc func quit() {
        initialBurstWork?.cancel(); initialBurstWork = nil
        timer?.cancel(); timer = nil; generation += 1
        if options.json {
            let impact = selfImpact(sinceLaunch: true), sorted = renderTimes.sorted()
            let quantized: Any = lastFrame.flatMap { try? JSONEncoder().encode($0.snapshot.quantized) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
            let aggregate = PackCompiler.aggregateResources(controllers.map(\.plan))
            let summary: [String: Any] = [
                "physFootprintMB": impact.0, "avgCpuPct": impact.1,
                "ownedRasterBytes": aggregate.ownedRasterBytes,
                "ownedRasterMB": Double(aggregate.ownedRasterBytes) / 1_048_576.0,
                "budgetDowngradedDisplays": budgetDowngradedDisplays,
                "budgetSkippedDisplays": budgetSkippedDisplays,
                "configuredDisplays": controllers.count, "displaysRendered": renderedDisplayIDs.count,
                "activePacks": controllers.map { "\($0.pack.id):\($0.mode.rawValue)" },
                "ticks": ticks, "blits": blits, "skippedUnchanged": skipped,
                "avgRenderUs": sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count),
                "p95RenderUs": sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
                "lastQuantized": quantized
            ]
            if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) { print(text); fflush(stdout) }
        }
        NSApp.terminate(nil)
    }
}
