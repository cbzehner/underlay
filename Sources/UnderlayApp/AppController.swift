import AppKit
import Darwin
import Foundation
import IOKit.ps
import ServiceManagement
import SystemConfiguration
import TelemetryCore
import UnderlayRuntime

struct CLIOptions {
    var configURL = UnderlayConfig.defaultConfigURL()
    var assignmentOverride: DisplayAssignment?
    var themeOverride: ThemeSpec?
    var demoScreenshotPath: String?
    var replayTracePath: String?
    var duration: Double?
    var json = false
    static let help = """
    Usage: Underlay [--config PATH] [--pack ID] [--theme ID|light:X,dark:Y] [--mode full|compact] [--layout off|horizon|canvas] [--replay TRACE] [--duration-s SECONDS] [--demo-screenshot PATH] [--json] [--help]
    """
    init(arguments: [String]) {
        var packID: String?
        var packMode: PackMode?
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--json": json = true
            case "--config", "--layout", "--pack", "--theme", "--mode", "--duration-s", "--demo-screenshot", "--replay":
                guard index + 1 < arguments.count else { fputs("Missing value for \(argument)\n", stderr); exit(2) }
                index += 1
                let value = arguments[index]
                switch argument {
                case "--config": configURL = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
                case "--layout":
                    guard let parsed = DisplayAssignment.parse(value) else { fputs("Invalid layout\n", stderr); exit(2) }
                    assignmentOverride = parsed
                case "--pack": packID = value.lowercased()
                case "--theme":
                    guard let parsed = ThemeSpec.parse(value) else { fputs("Invalid theme\n", stderr); exit(2) }
                    themeOverride = parsed
                case "--mode":
                    guard let parsed = PackMode(rawValue: value.lowercased()) else { fputs("Invalid mode\n", stderr); exit(2) }
                    packMode = parsed
                case "--demo-screenshot":
                    demoScreenshotPath = (value as NSString).expandingTildeInPath
                case "--replay":
                    replayTracePath = (value as NSString).expandingTildeInPath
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
            assignmentOverride = .pack(id: BuiltInPacks.defaultID, mode: packMode)
        }
    }
}

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let options: CLIOptions
    let configURL: URL
    var config: UnderlayConfig
    var assignmentOverride: DisplayAssignment?
    var themeOverride: ThemeSpec?
    var state = RuntimeState()
    let tickQueue = DispatchQueue(label: "com.cbzehner.underlay.tick", qos: .utility)
    let engine: TelemetryEngine
    let packStore: PackStore
    let themeStore: ThemeStore
    private var appearanceObservation: NSKeyValueObservation?
    private var lastDarkAppearance = true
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
    var lastStatusAttention: AttentionLevel = .nominal
    private var lastStatusTitle: String?
    private var lastStatusFormatTemplate: String?
    private struct PackEvalKey: Hashable {
        let packID: String
        let themeKey: String
        init(_ pack: CompiledPack) {
            self.packID = pack.id
            self.themeKey = pack.themeStyle.themeKey
        }
    }
    private var packEvaluators: [PackEvalKey: RuleEvaluator] = [:]
    private var lastEvaluatedByPack: [PackEvalKey: EvaluatedRules] = [:]
    private var eventJournal = EventJournal(capacity: EventJournal.defaultCapacity)
    private var currentAssessment = AttentionAssessment()
    private var pauseStartedMonotonicNs: UInt64?
    private var pauseStartedReason: PauseReason?
    private var pendingResumeInfo: (gapSeconds: Double, reason: PauseReason)?
    private var pendingPostPauseHoldExpiry = false
    private let hotkeyMonitor = HotkeyMonitor()
    private let peekController = PeekHUDController()
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var routeStore: SCDynamicStore?
    private var routeRunLoopSource: CFRunLoopSource?
    private var lastSentinelTriggerNs: UInt64 = 0
    private var pendingSentinelWork: DispatchWorkItem?
    private var pendingSentinelSource: String?
    private var sentinelFollowUpWork: DispatchWorkItem?
    private var sentinelTouchedEngine = false
    private var lastFrameObservedGroups: MetricGroup? = nil
    private var feedsWatcherSource: DispatchSourceFileSystemObject?
    private var feedsParentWatcherSource: DispatchSourceFileSystemObject?
    private var feedsWatcherDebounce: DispatchWorkItem?
    private var lastAgentEventsFingerprint: FeedFileFingerprint?
    private var lastDemandSignature: String?
    private let feedsDirectoryURL: URL
    private let demandURL: URL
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
    // Owned exclusively by `tickQueue` for coalesced CacheDelete purgeable refresh cadence and trace replay.
    private var purgeableNextDueNs: UInt64 = 0
    private var lastPurgeableRunNs: UInt64 = 0
    private var lastPurgeableFreeBytes: UInt64?
    private var aiQuotasNextDueNs: UInt64 = 0
    private var replaySnapshots: [TelemetrySnapshot]?
    private var replayReplayer = TelemetryTraceReplayer(historyCapacity: 256)
    private var replayIndex = 0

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
        self.themeOverride = options.themeOverride
        let loaded = UnderlayConfig.load(from: options.configURL)
        self.config = loaded
        let themesDir = UnderlayConfig.defaultThemesDirectoryURL(configURL: options.configURL)
        let tStore = ThemeStore(themesDirectory: themesDir)
        self.themeStore = tStore
        let darkNow = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        self.lastDarkAppearance = darkNow
        let initialThemeKey = (options.themeOverride ?? loaded.themeSpec).resolve(isDarkAppearance: darkNow)
        let initialTheme = tStore.resolveTheme(forKey: initialThemeKey)
        let packsDir = UnderlayConfig.defaultPacksDirectoryURL(configURL: options.configURL)
        let store = PackStore(packsDirectory: packsDir, sentinelDirectory: options.configURL.deletingLastPathComponent(), theme: initialTheme)
        self.packStore = store
        if store.hadUncleanUserPackBoot() {
            self.bootFallbackTriggered = true
            store.clearLoadingSentinel()
        }
        let tb = DarwinProcessProbe.timebase()
        let gap = max(300, Double(max(loaded.intervalAcMs, loaded.intervalBatteryMs)) / 1000 * 2.5)
        let procSampler = ProcessSampler(probe: DarwinProcessProbe(), timebaseNumer: tb.numer, timebaseDenom: tb.denom, maxSampleGapSeconds: gap, topLimit: 16)
        let feedsDir = UnderlayConfig.defaultFeedsDirectoryURL(configURL: options.configURL)
        self.feedsDirectoryURL = feedsDir
        self.demandURL = FeedDemandStore.defaultDemandURL(configURL: options.configURL)
        self.engine = TelemetryEngine(probe: DarwinSystemProbe(feedsDirectory: feedsDir), historyCapacity: 256, maxSampleGapSeconds: gap, processSampler: procSampler)
        if let tracePath = options.replayTracePath {
            do {
                self.replaySnapshots = try TelemetryTraceCodec.loadNDJSON(from: URL(fileURLWithPath: tracePath))
            } catch {
                fputs("Trace replay error: \(error.localizedDescription)\n", stderr)
                exit(2)
            }
        }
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
        workspace.addObserver(self, selector: #selector(accessibilityDisplayOptionsChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(locked), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        distributed.addObserver(self, selector: #selector(unlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        distributed.addObserver(self, selector: #selector(systemAppearanceChanged), name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
        lastDarkAppearance = isDarkAppearance
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.handleAppearanceChange() }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(powerModeChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        center.addObserver(self, selector: #selector(thermalStateChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        installSentinelPushListeners()
        configurePeekHUD()

        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: feedsDirectoryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        installFeedsEventWatcher()
        watcher = ConfigDirectoryWatcher(configURL: configURL) { [weak self] next in
            DispatchQueue.main.async {
                guard let self, next != self.config else { return }
                let needsRebuild = next.builtInAssignment != self.config.builtInAssignment
                    || next.externalAssignment != self.config.externalAssignment
                    || next.displayAssignments != self.config.displayAssignments
                    || next.hideInScreenCapture != self.config.hideInScreenCapture
                    || next.themeSpec != self.config.themeSpec
                    || next.builtInTheme != self.config.builtInTheme
                    || next.externalTheme != self.config.externalTheme
                    || next.displayThemes != self.config.displayThemes
                let needsRepaint = next.aiQuotasDisplay != self.config.aiQuotasDisplay
                    || next.quietMode != self.config.quietMode
                let menubarChanged = next.menubarFormat != self.config.menubarFormat
                let hotkeyChanged = next.peekHotkey != self.config.peekHotkey
                let captureChanged = next.hideInScreenCapture != self.config.hideInScreenCapture
                self.config = next
                if hotkeyChanged {
                    _ = self.hotkeyMonitor.register(next.peekHotkey)
                }
                if captureChanged {
                    self.peekController.hideInScreenCapture = next.hideInScreenCapture
                }
                if menubarChanged {
                    self.updateActiveCapabilities()
                    self.updateStatusTitle(frame: self.lastFrame)
                }
                let targetTheme = self.defaultResolvedTheme()
                if self.packStore.activeTheme != targetTheme {
                    self.packStore.setTheme(targetTheme)
                }
                if needsRebuild {
                    self.rebuildDisplays()
                    self.peekController.invalidateCanvas()
                } else {
                    self.reschedule()
                    if needsRepaint { self.rerenderLastFrame() }
                }
            }
        }
        watcher?.start()
        packStore.startWatching { [weak self] in
            DispatchQueue.main.async {
                self?.rebuildDisplays()
                self?.peekController.invalidateCanvas()
            }
        }
        themeStore.startWatching { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.packStore.setTheme(self.defaultResolvedTheme())
                self.rebuildDisplays()
                self.peekController.invalidateCanvas()
            }
        }
        rebuildDisplays()
        if let duration = options.duration {
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.quit() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        initialBurstWork?.cancel(); initialBurstWork = nil
        pendingSentinelWork?.cancel(); pendingSentinelWork = nil; pendingSentinelSource = nil
        sentinelFollowUpWork?.cancel(); sentinelFollowUpWork = nil
        timer?.cancel(); timer = nil
        memoryPressureSource?.cancel(); memoryPressureSource = nil
        if let routeRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), routeRunLoopSource, .defaultMode)
            CFRunLoopSourceInvalidate(routeRunLoopSource)
            self.routeRunLoopSource = nil
        }
        routeStore = nil
        stopFeedsEventWatcher()
        writeShutdownFeedDemand()
        hotkeyMonitor.unregister()
        peekController.teardown()
        appearanceObservation?.invalidate(); appearanceObservation = nil
        watcher?.stop(); packStore.stopWatching(); themeStore.stopWatching()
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

    private var isDarkAppearance: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func defaultResolvedTheme() -> PackTheme {
        let key = (themeOverride ?? config.themeSpec).resolve(isDarkAppearance: isDarkAppearance)
        return themeStore.resolveTheme(forKey: key)
    }

    private func resolvedTheme(for identity: DisplayIdentity?) -> PackTheme {
        let dark = isDarkAppearance
        if let override = themeOverride {
            return themeStore.resolveTheme(forKey: override.resolve(isDarkAppearance: dark))
        }
        let key = config.resolveThemeKey(
            displayUUID: identity?.uuid,
            isBuiltIn: identity?.isBuiltIn ?? true,
            isDarkAppearance: dark
        )
        return themeStore.resolveTheme(forKey: key)
    }

    @objc private func systemAppearanceChanged() {
        DispatchQueue.main.async { [weak self] in self?.handleAppearanceChange() }
    }

    private func handleAppearanceChange() {
        let dark = isDarkAppearance
        guard dark != lastDarkAppearance else { return }
        lastDarkAppearance = dark
        guard (themeOverride?.isAdaptive == true) || config.hasAnyAdaptiveTheme else { return }
        let targetDefault = defaultResolvedTheme()
        if packStore.activeTheme != targetDefault {
            packStore.setTheme(targetDefault)
        }
        rebuildDisplays()
        peekController.invalidateCanvas()
    }

    private var effectiveQuietMode: Bool {
        config.quietMode && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private func evaluator(for pack: CompiledPack) -> RuleEvaluator {
        let key = PackEvalKey(pack)
        if let existing = packEvaluators[key] { return existing }
        let created = RuleEvaluator()
        packEvaluators[key] = created
        return created
    }

    private func configurePeekHUD() {
        peekController.hideInScreenCapture = config.hideInScreenCapture
        peekController.resolvePackForScreen = { [weak self] screen in
            guard let self else {
                let fallback = (try? PackCompiler.compileTarget("builtin:\(BuiltInPacks.defaultID)", theme: .default))
                    ?? PackStore(packsDirectory: FileManager.default.temporaryDirectory, sentinelDirectory: FileManager.default.temporaryDirectory).fallbackPack
                return (fallback, .compact, fallback)
            }
            if let identity = DisplayIdentity(screen: screen) {
                let displayTheme = self.resolvedTheme(for: identity)
                let fallback = self.packStore.fallbackPack(theme: displayTheme)
                if let matched = self.controllers.first(where: { $0.identity.displayID == identity.displayID }) {
                    return (matched.pack, matched.mode, fallback)
                }
                let assignment = self.assignmentOverride ?? self.config.resolveAssignment(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
                if case .pack(let packID, let mode) = assignment {
                    let resolved = self.packStore.resolvePack(for: packID, theme: displayTheme, bootFallback: self.bootFallbackTriggered).pack
                    return (resolved, mode, fallback)
                }
                // Display assigned `.off`: mirror an active display's pack & mode with this screen's theme.
                if let first = self.controllers.first {
                    let mirrored = self.packStore.resolvePack(for: first.pack.id, theme: displayTheme, bootFallback: self.bootFallbackTriggered).pack
                    return (mirrored, first.mode, fallback)
                }
                return (fallback, .compact, fallback)
            }
            let fallback = self.packStore.fallbackPack(theme: self.defaultResolvedTheme())
            if let first = self.controllers.first {
                return (first.pack, first.mode, fallback)
            }
            return (fallback, .compact, fallback)
        }
        peekController.aggregateDesktopBudget = { [weak self] in
            guard let self else { return ResourceEstimate() }
            return PackCompiler.aggregateResources(self.controllers.map(\.plan))
        }
        peekController.onCanvasChanged = { [weak self] in
            self?.updateActiveCapabilities()
        }
        peekController.onVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            self.state.isPeeking = visible
            self.updateActiveCapabilities()
            self.reschedule()
            if visible {
                self.pushUpdateToPeek(frame: self.lastFrame)
            }
        }
        peekController.onExecuteAction = { [weak self] action in
            self?.executePeekAction(action)
        }
        hotkeyMonitor.onKeyDown = { [weak self] in
            self?.peekController.handleHotkeyDown()
        }
        hotkeyMonitor.onKeyUp = { [weak self] in
            self?.peekController.handleHotkeyUp()
        }
        _ = hotkeyMonitor.register(config.peekHotkey)
    }

    private func pushUpdateToPeek(frame: RenderFrame?) {
        guard peekController.isVisible else { return }
        let eval: EvaluatedRules
        if let pack = peekController.activePack, let found = lastEvaluatedByPack[PackEvalKey(pack)] {
            eval = found
        } else {
            eval = EvaluatedRules()
        }
        peekController.update(
            frame: frame,
            evaluated: eval,
            journalEvents: eventJournal.events,
            quietMode: effectiveQuietMode
        )
    }

    private func executePeekAction(_ action: PeekAction) -> String? {
        switch action {
        case .copy(_, let text):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return "Copied: \(text.prefix(48))"
        case .openLocalURL(_, let urlString):
            guard let url = PeekAction.validatedLocalURL(from: urlString) else {
                return "Blocked non-local URL"
            }
            NSWorkspace.shared.open(url)
            return "Opened \(url.absoluteString)"
        case .revealPath(_, let path):
            guard let validPath = PeekAction.validatedRevealPath(from: path),
                  FileManager.default.fileExists(atPath: validPath) else {
                return "Path not found"
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: validPath)])
            return "Revealed in Finder"
        case .ignoreRunaway(let key, let name):
            ignoreRunaway(key: key)
            return "Ignored \(name) for this run"
        case .terminateProcess(let key, let name):
            // Resolve the live ProcessRow and verify safety BEFORE dismissing Peek, because
            // dismissing Peek over an occluded/hidden desktop clears lastFrame process snapshots.
            guard let row = resolveProcessRow(for: key, fallbackName: name) else {
                return "\(name) no longer active"
            }
            let canSignal = Self.canSafelySignal(row: row)
            peekController.dismissForModalAction()
            guard canSignal else {
                let info = NSAlert()
                info.alertStyle = .informational
                info.messageText = "Cannot quit \"\(row.name)\""
                info.informativeText = "Owned by another user or protected macOS system process."
                info.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                info.runModal()
                return nil
            }
            presentQuitConfirmation(for: row)
            return nil
        }
    }

    private func resolveProcessRow(for key: ProcessKey, fallbackName: String) -> ProcessRow? {
        let livePath = DarwinProcessProbe().executablePath(pid: key.pid)
        if let procs = lastFrame?.snapshot.processes {
            let pools = [procs.runaways, procs.topCpu, procs.topMem, procs.topWakeups, procs.topDisk]
            for pool in pools {
                if var match = pool.first(where: { $0.key == key }) {
                    if let livePath, !livePath.isEmpty { match.executablePath = livePath }
                    return match
                }
            }
        }
        if let agent = lastFrame?.snapshot.codingAgents?.agents.first(where: { $0.key == key }) {
            let liveName = DarwinProcessProbe().name(pid: key.pid) ?? agent.agent.displayName
            return ProcessRow(
                key: agent.key,
                name: liveName,
                cpuPercent: agent.cpuPercent,
                footprintBytes: agent.footprintBytes,
                flag: agent.state == .stalled ? .highCpu : .none,
                executablePath: livePath
            )
        }
        return nil
    }

    private func installSentinelPushListeners() {
        let memSource = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: tickQueue)
        memSource.setEventHandler { [weak self, weak memSource] in
            let event = memSource?.data ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let isRecoveryOnly = event.contains(.normal) && !event.contains(.warning) && !event.contains(.critical)
                if isRecoveryOnly && self.currentAssessment.level == .nominal { return }
                self.triggerOccludedSentinelProbe(source: "memory")
            }
        }
        self.memoryPressureSource = memSource
        memSource.resume()

        var scCtx = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            let controller = Unmanaged<AppController>.fromOpaque(info).takeUnretainedValue()
            controller.triggerOccludedSentinelProbe(source: "route")
        }
        if let store = SCDynamicStoreCreate(nil, "com.cbzehner.underlay.sentinel" as CFString, callback, &scCtx) {
            let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] as CFArray
            if SCDynamicStoreSetNotificationKeys(store, keys, nil),
               let rlSource = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
                CFRunLoopAddSource(CFRunLoopGetMain(), rlSource, .defaultMode)
                self.routeStore = store
                self.routeRunLoopSource = rlSource
            }
        }
    }

    private static func sentinelPriority(_ source: String) -> Int {
        switch source {
        case "memory", "agent-events": return 3
        case "thermal": return 2
        default: return 1
        }
    }

    private func installFeedsEventWatcher(preserveLastFingerprint: Bool = false) {
        stopFeedsEventWatcher()
        let path = feedsDirectoryURL.path
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        if fd >= 0 {
            if !preserveLastFingerprint {
                lastAgentEventsFingerprint = currentAgentEventsFingerprint()
            }
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: tickQueue
            )
            src.setEventHandler { [weak self] in
                self?.scheduleAgentEventsCheck()
            }
            src.setCancelHandler { close(fd) }
            feedsWatcherSource = src
            src.resume()
            return
        }
        // Feeds directory does not exist yet: watch its parent until created.
        let parentPath = feedsDirectoryURL.deletingLastPathComponent().path
        let pfd = open(parentPath, O_EVTONLY | O_CLOEXEC)
        guard pfd >= 0 else { return }
        let psrc = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: pfd,
            eventMask: [.write, .rename],
            queue: tickQueue
        )
        psrc.setEventHandler { [weak self] in
            guard let self else { return }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: self.feedsDirectoryURL.path, isDirectory: &isDir), isDir.boolValue {
                DispatchQueue.main.async { [weak self] in
                    // Keep the prior fingerprint (nil) so the initial agent-events.json write is not skipped.
                    self?.installFeedsEventWatcher(preserveLastFingerprint: true)
                    self?.scheduleAgentEventsCheck()
                }
            }
        }
        psrc.setCancelHandler { close(pfd) }
        feedsParentWatcherSource = psrc
        psrc.resume()
    }

    private func stopFeedsEventWatcher() {
        feedsWatcherDebounce?.cancel()
        feedsWatcherDebounce = nil
        feedsWatcherSource?.cancel()
        feedsWatcherSource = nil
        feedsParentWatcherSource?.cancel()
        feedsParentWatcherSource = nil
    }

    private func currentAgentEventsFingerprint() -> FeedFileFingerprint? {
        let dirFd = open(feedsDirectoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard dirFd >= 0 else { return nil }
        defer { close(dirFd) }
        var st = stat()
        guard fstatat(dirFd, DarwinAgentEventFeedProbe.feedFilename, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            return nil
        }
        return FeedFileFingerprint(stat: st)
    }

    private func scheduleAgentEventsCheck() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.feedsWatcherDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let nextFp = self.currentAgentEventsFingerprint()
                guard nextFp != self.lastAgentEventsFingerprint else { return }
                self.lastAgentEventsFingerprint = nextFp
                let currentDecision = PowerPolicy.decide(state: self.state, config: self.config)
                if case .active = currentDecision, self.getActiveCapabilities().contains(.codingAgents) {
                    let gen = self.generation
                    let onBattery = self.state.isOnBattery
                    self.tickQueue.async { [weak self] in
                        self?.emitSample(runProcNow: true, allowPurgeable: false, gen: gen, onBattery: onBattery)
                    }
                } else if case .paused(.occluded) = currentDecision {
                    self.triggerOccludedSentinelProbe(source: "agent-events")
                }
            }
            self.feedsWatcherDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
        }
    }

    private func updateFeedDemand(decisionOverride: ScheduleDecision? = nil) {
        guard replaySnapshots == nil else { return }
        let dec = decisionOverride ?? PowerPolicy.decide(state: state, config: config)
        let isPaused: Bool
        if case .active = dec { isPaused = false } else { isPaused = true }
        var caps = getActiveCapabilities()
        // When active, report strictly visible-display + Peek capabilities so occluded displays
        // do not trigger unneeded companion polling. When paused, report all configured displays
        // alongside `isPaused: true`.
        if isPaused {
            for c in controllers {
                let g = c.requiredGroups
                if g.contains(.codingAgents) { caps.insert(.codingAgents) }
                if g.contains(.aiQuotas) { caps.insert(.aiQuotas) }
                if g.contains(.devPulse) { caps.insert(.devPulse) }
                if g.contains(.networkRoute) { caps.insert(.networkRoute) }
            }
        }
        let feeds = FeedDemand.activeFeeds(for: caps)
        let demand = FeedDemand(
            updatedAtUnixSeconds: Date().timeIntervalSince1970,
            activeFeeds: feeds,
            activeDisplayCount: controllers.count,
            isPeeking: state.isPeeking,
            isPaused: isPaused
        )
        let sig = demand.signature()
        guard sig != lastDemandSignature else { return }
        lastDemandSignature = sig
        let targetURL = demandURL
        tickQueue.async {
            try? FeedDemandStore.writeAtomically(demand, to: targetURL)
        }
    }

    private func writeShutdownFeedDemand() {
        guard replaySnapshots == nil else { return }
        let demand = FeedDemand(
            updatedAtUnixSeconds: Date().timeIntervalSince1970,
            activeFeeds: [],
            activeDisplayCount: 0,
            isPeeking: false,
            isPaused: true
        )
        let targetURL = demandURL
        tickQueue.sync {
            try? FeedDemandStore.writeAtomically(demand, to: targetURL)
        }
    }

    private func triggerOccludedSentinelProbe(source: String) {
        guard replaySnapshots == nil,
              case .paused(.occluded) = PowerPolicy.decide(state: state, config: config) else { return }
        let nowNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
        let cooldownNs: UInt64 = 5_000_000_000
        if lastSentinelTriggerNs > 0 && nowNs > lastSentinelTriggerNs {
            let elapsed = nowNs - lastSentinelTriggerNs
            if elapsed < cooldownNs {
                // Coalesce burst notifications into one trailing probe instead of dropping late critical alerts.
                if let existing = pendingSentinelSource {
                    if Self.sentinelPriority(source) >= Self.sentinelPriority(existing) {
                        pendingSentinelSource = source
                    }
                } else {
                    pendingSentinelSource = source
                }
                if pendingSentinelWork == nil {
                    let remainingMs = max(50, Int((cooldownNs - elapsed) / 1_000_000))
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        let nextSource = self.pendingSentinelSource ?? source
                        self.pendingSentinelWork = nil
                        self.pendingSentinelSource = nil
                        self.triggerOccludedSentinelProbe(source: nextSource)
                    }
                    pendingSentinelWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(remainingMs), execute: work)
                }
                return
            }
        }
        pendingSentinelWork?.cancel()
        pendingSentinelWork = nil
        pendingSentinelSource = nil
        lastSentinelTriggerNs = nowNs
        runOccludedSentinelSample(source: source, allowCpuFollowUp: source == "thermal")
    }

    private func runOccludedSentinelSample(source: String, allowCpuFollowUp: Bool) {
        let onBattery = state.isOnBattery
        let gen = generation
        var sentinelCaps: SampleCapabilities = [.coreFast, .processes, .power, .networkRoute]
        var sentinelGroups: MetricGroup = [.coreFast, .processes, .power, .networkRoute]
        if source == "agent-events" {
            sentinelCaps.insert(.codingAgents)
            sentinelGroups.insert(.codingAgents)
        }
        sentinelTouchedEngine = true
        tickQueue.async { [weak self] in
            guard let self else { return }
            let sampleNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
            let snapshot = self.engine.sample(
                at: sampleNs,
                wallUnixSeconds: Date().timeIntervalSince1970,
                capabilities: sentinelCaps,
                isOnBattery: onBattery
            )
            let rawFrame = RenderFrame(
                snapshot: snapshot,
                cpuHistory: self.engine.cpuHistory.orderedElements(),
                memoryHistory: self.engine.memoryHistory.orderedElements(),
                netRxHistory: self.engine.netRxHistory.orderedElements(),
                netTxHistory: self.engine.netTxHistory.orderedElements(),
                powerWattsHistory: self.engine.powerWattsHistory.orderedElements(),
                powerSystemWattsHistory: self.engine.powerSystemWattsHistory.orderedElements(),
                diskReadHistory: self.engine.diskReadHistory.orderedElements(),
                diskWriteHistory: self.engine.diskWriteHistory.orderedElements(),
                netRttHistory: self.engine.netRttHistory.orderedElements(),
                packError: self.packStore.lastErrorSummary()
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                let frame = self.frameWithIgnored(rawFrame)
                self.lastFrame = frame
                self.lastFrameObservedGroups = sentinelGroups
                // When thermal sentinel runs right after occlusion reset process baselines,
                // schedule one 350ms delta sample so CPU% culprits (e.g. swift-frontend 612%) resolve accurately.
                if allowCpuFollowUp, snapshot.processes?.isBaseline == true {
                    self.sentinelFollowUpWork?.cancel()
                    let followUp = DispatchWorkItem { [weak self] in
                        guard let self, self.generation == gen else { return }
                        self.sentinelFollowUpWork = nil
                        self.runOccludedSentinelSample(source: source, allowCpuFollowUp: false)
                    }
                    self.sentinelFollowUpWork = followUp
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: followUp)
                    return
                }
                let combined = self.evaluatePacksAndFoldJournal(
                    frame: frame,
                    sentinelSource: source,
                    observedGroups: sentinelGroups
                )
                self.currentAssessment = combined
                self.updateStatusIcon()
            }
        }
    }

    @objc func accessibilityDisplayOptionsChanged() {
        rerenderLastFrame()
    }

    func readIsOnBattery() -> Bool {
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            return (source as String) == kIOPSBatteryPowerValue
        }
        return state.isOnBattery
    }
    func updatePower() { state.isOnBattery = readIsOnBattery(); reschedule() }
    @objc func sleeping() { peekController.dismiss(); state.isSleeping = true; reschedule() }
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
    @objc func locked() { peekController.dismiss(); state.isScreenLocked = true; reschedule() }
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
            guard let self else { return }
            let currentDecision = PowerPolicy.decide(state: self.state, config: self.config)
            if case .active = currentDecision, self.getActiveCapabilities().contains(.power) {
                let gen = self.generation
                let onBattery = self.state.isOnBattery
                self.tickQueue.async { [weak self] in
                    self?.emitSample(runProcNow: false, allowPurgeable: false, gen: gen, onBattery: onBattery)
                }
            } else if case .paused(.occluded) = currentDecision {
                let thermal = ProcessInfo.processInfo.thermalState
                if thermal == .serious || thermal == .critical || self.currentAssessment.level != .nominal {
                    self.triggerOccludedSentinelProbe(source: "thermal")
                }
            }
        }
    }
    @objc func screensChanged() {
        screenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.rebuildDisplays()
            self?.peekController.invalidateCanvas()
        }
        screenWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    @objc func occlusionChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, controllers.contains(where: { $0.window === window }) else { return }
        state.allSurfacesOccluded = !controllers.isEmpty && controllers.allSatisfy(\.isOccluded)
        updateActiveCapabilities()
        reschedule()
        if !state.allSurfacesOccluded, let frame = lastFrame,
           let controller = controllers.first(where: { $0.window === window && !$0.isOccluded }) {
            let evaluated = lastEvaluatedByPack[PackEvalKey(controller.pack)]
            record(controller.render(frame: frame, evaluated: evaluated, quietMode: effectiveQuietMode, force: true), for: controller)
        }
    }

    private func updateActiveCapabilities() {
        var caps: SampleCapabilities = [.coreFast]
        func absorb(_ g: MetricGroup) {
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
        var hasVisibleSurface = false
        for c in controllers where !c.isOccluded {
            hasVisibleSurface = true
            absorb(c.requiredGroups)
        }
        if peekController.isVisible {
            hasVisibleSurface = true
            absorb(peekController.requiredGroups)
        }
        if hasVisibleSurface, let fmt = config.menubarFormat {
            absorb(fmt.requiredGroups)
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
        updateFeedDemand()
    }

    private func replaceLastFrameSnapshot(_ mutate: (inout TelemetrySnapshot) -> Void) {
        guard let existing = lastFrame else { return }
        var snap = existing.snapshot
        mutate(&snap)
        lastFrame = RenderFrame(
            snapshot: snap,
            cpuHistory: existing.cpuHistory, memoryHistory: existing.memoryHistory,
            netRxHistory: existing.netRxHistory, netTxHistory: existing.netTxHistory,
            powerWattsHistory: existing.powerWattsHistory, powerSystemWattsHistory: existing.powerSystemWattsHistory,
            diskReadHistory: existing.diskReadHistory, diskWriteHistory: existing.diskWriteHistory,
            netRttHistory: existing.netRttHistory,
            packError: existing.packError, ignoredProcessKeys: ignoredRunaways,
            aiQuotasDisplay: config.aiQuotasDisplay
        )
    }

    private func rerenderLastFrame() {
        guard let existing = lastFrame else { return }
        let updated = frameWithIgnored(existing)
        lastFrame = updated
        let quiet = effectiveQuietMode
        for ctrl in controllers where !ctrl.isOccluded {
            let evaluated = lastEvaluatedByPack[PackEvalKey(ctrl.pack)]
            record(ctrl.render(frame: updated, evaluated: evaluated, quietMode: quiet, force: true), for: ctrl)
        }
        pushUpdateToPeek(frame: updated)
    }

    private func clearStaleProcessSnapshot() {
        if lastFrame?.snapshot.processes != nil {
            replaceLastFrameSnapshot { $0.processes = nil }
        }
    }

    private func clearStalePowerSnapshot() {
        if lastFrame?.snapshot.power != nil {
            replaceLastFrameSnapshot { $0.power = nil }
        }
    }

    private func clearStaleStorageSnapshot() {
        if lastFrame?.snapshot.storage != nil {
            replaceLastFrameSnapshot { $0.storage = nil }
        }
    }

    private func clearStaleAIQuotasSnapshot() {
        if lastFrame?.snapshot.aiQuotas != nil {
            replaceLastFrameSnapshot { $0.aiQuotas = nil }
        }
    }

    private func clearStaleNetworkRouteSnapshot() {
        if lastFrame?.snapshot.networkRoute != nil {
            replaceLastFrameSnapshot { $0.networkRoute = nil }
        }
    }

    private func clearStaleCodingAgentsSnapshot() {
        if lastFrame?.snapshot.codingAgents != nil {
            replaceLastFrameSnapshot { $0.codingAgents = nil }
        }
    }

    private func clearStaleDevPulseSnapshot() {
        if lastFrame?.snapshot.devPulse != nil {
            replaceLastFrameSnapshot { $0.devPulse = nil }
        }
    }

    private func clearStaleDevPortsSnapshot() {
        if lastFrame?.snapshot.devPorts != nil {
            replaceLastFrameSnapshot { $0.devPorts = nil }
        }
    }

    private func clearStaleEgressAtlasSnapshot() {
        if lastFrame?.snapshot.egressAtlas != nil {
            replaceLastFrameSnapshot { $0.egressAtlas = nil }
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
                let displayTheme = resolvedTheme(for: identity)
                let displayFallback = packStore.fallbackPack(theme: displayTheme)
                let resolvedEntry = packStore.resolvePack(for: packID, theme: displayTheme, bootFallback: bootFallbackTriggered)
                if resolvedEntry.isUserPack {
                    packStore.markLoadingUserPack()
                    loadedAnyUserPack = true
                }
                let resolvedPack = resolvedEntry.pack
                func buildIfFits(_ pack: CompiledPack, _ requestedMode: PackMode) -> Result<DisplaySurfaceController, DisplaySurfaceController.InitFailure> {
                    let prevHidden = priorHiddenByController[ControllerKey(displayID: identity.displayID, packID: pack.id, mode: requestedMode)] ?? []
                    let hidden = lastFrame?.hiddenPanels(for: pack, preserving: prevHidden) ?? prevHidden
                    switch DisplaySurfaceController.resolvePlan(screen: screen, pack: pack, mode: requestedMode, aggregateBudgetUsed: aggregate, hiddenPanels: hidden) {
                    case .failure(let reason):
                        return .failure(reason)
                    case .success(let plan):
                        let eval = self.evaluator(for: pack)
                        if let ctrl = DisplaySurfaceController(screen: screen, pack: pack, mode: requestedMode, hideInScreenCapture: config.hideInScreenCapture, plan: plan, hiddenPanels: hidden, evaluator: eval) {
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
                    } else if case .success(let fallbackCompact) = buildIfFits(displayFallback, .compact) {
                        budgetDowngradedDisplays += 1
                        NSLog("Underlay downgraded display %@ to fallback compact mode to stay within aggregate multi-display raster budget", identity.name)
                        aggregate = aggregate.adding(fallbackCompact.plan.resources)
                        controllers.append(fallbackCompact)
                    } else {
                        budgetSkippedDisplays += 1
                        NSLog("Underlay skipped display %@ because aggregate multi-display raster budget is exhausted", identity.name)
                    }
                case .failure(.invalidLayout):
                    if case .success(let fallback) = buildIfFits(displayFallback, mode) {
                        aggregate = aggregate.adding(fallback.plan.resources)
                        controllers.append(fallback)
                    } else if mode == .full, case .success(let fallbackCompact) = buildIfFits(displayFallback, .compact) {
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
        var activeEvalKeys = Set(controllers.map { PackEvalKey($0.pack) })
        if peekController.isVisible, let peekPack = peekController.activePack {
            activeEvalKeys.insert(PackEvalKey(peekPack))
        }
        packEvaluators = packEvaluators.filter { activeEvalKeys.contains($0.key) }
        lastEvaluatedByPack = lastEvaluatedByPack.filter { activeEvalKeys.contains($0.key) }
        if let existing = lastFrame {
            let frame = frameWithIgnored(existing)
            lastFrame = frame
            let quiet = effectiveQuietMode
            for controller in controllers {
                let evaluated = lastEvaluatedByPack[PackEvalKey(controller.pack)]
                record(controller.render(frame: frame, evaluated: evaluated, quietMode: quiet, force: true), for: controller)
            }
            pushUpdateToPeek(frame: frame)
        }
        reschedule()
    }

    private func activeRunaways(verifyAlive: Bool = false) -> [ProcessRow] {
        let rows = (lastFrame?.snapshot.processes?.runaways ?? []).filter { !ignoredRunaways.contains($0.key) }
        guard verifyAlive else { return rows }
        return rows.filter { DarwinProcessProbe.verifyStartAbstime(pid: $0.key.pid, expected: $0.key.startAbstime) }
    }

    private func removeRunawayFromLastFrame(_ key: ProcessKey) {
        if lastFrame?.snapshot.processes != nil {
            replaceLastFrameSnapshot { snap in
                snap.processes?.runaways.removeAll { $0.key == key }
            }
            if let frame = lastFrame {
                currentAssessment = evaluatePacksAndFoldJournal(
                    frame: frame,
                    observedGroups: lastFrameObservedGroups
                )
            }
        }
        updateStatusIcon()
    }

    private func evaluatePacksAndFoldJournal(
        frame: RenderFrame,
        sentinelSource: String? = nil,
        observedGroups: MetricGroup? = nil
    ) -> AttentionAssessment {
        let resumeInfo = (sentinelSource == nil) ? pendingResumeInfo : nil
        let shouldExpireHolds = (sentinelSource == nil) ? pendingPostPauseHoldExpiry : false
        if sentinelSource == nil {
            pendingResumeInfo = nil
            pendingPostPauseHoldExpiry = false
        }
        let isLongPauseResume = (resumeInfo != nil)

        var seenEvalKeys = Set<PackEvalKey>()
        var seenProvenancePackIDs = Set<String>()
        var combinedProvenance: [RuleProvenance] = []
        var combinedPanelAttention: [String: AttentionLevel] = [:]
        var combinedGlobal = RuleOverride()
        var combinedPerPanel: [String: RuleOverride] = [:]
        var maxEvalLevel: AttentionLevel = .nominal

        var packsToEvaluate: [CompiledPack] = controllers.map(\.pack)
        if peekController.isVisible, let peekPack = peekController.activePack {
            packsToEvaluate.append(peekPack)
        }

        for pack in packsToEvaluate {
            let evalKey = PackEvalKey(pack)
            guard seenEvalKeys.insert(evalKey).inserted else { continue }
            // Advance each (packID, themeKey) evaluator independently so per-display themed
            // RuleOverride colors never bleed across displays running the same pack ID.
            let eval = evaluator(for: pack).evaluate(
                rules: pack.rules,
                sampleMonotonicNs: frame.snapshot.monotonicNs,
                wallUnixSeconds: frame.snapshot.wallUnixSeconds,
                isPostPauseResume: isLongPauseResume,
                expireHolds: shouldExpireHolds,
                observedGroups: observedGroups
            ) { frame.resolveMetric($0) }
            lastEvaluatedByPack[evalKey] = eval
            if seenProvenancePackIDs.insert(pack.id).inserted {
                combinedProvenance.append(contentsOf: eval.provenance)
            }
            for (panelID, level) in eval.panelAttention {
                combinedPanelAttention[panelID] = max(combinedPanelAttention[panelID] ?? .nominal, level)
            }
            if eval.global != RuleOverride() { combinedGlobal = eval.global }
            for (panelID, ov) in eval.perPanel { combinedPerPanel[panelID] = ov }
            maxEvalLevel = max(maxEvalLevel, eval.maxAttention)
        }

        let mergedEval = EvaluatedRules(
            global: combinedGlobal,
            perPanel: combinedPerPanel,
            provenance: combinedProvenance,
            panelAttention: combinedPanelAttention,
            maxAttention: maxEvalLevel
        )
        _ = eventJournal.fold(
            frame: frame,
            evaluated: mergedEval,
            isPostPauseResume: isLongPauseResume,
            pauseGapSeconds: resumeInfo?.gapSeconds,
            pauseReason: resumeInfo?.reason,
            sentinelSource: sentinelSource,
            observedGroups: observedGroups
        )
        let assessment = AttentionAssessment.assess(
            frame: frame,
            evaluated: mergedEval,
            isPostPauseResume: isLongPauseResume
        )
        if observedGroups != nil {
            let activeSignals = eventJournal.currentActiveSignals
            let activeMax = activeSignals.map(\.level).max() ?? .nominal
            return AttentionAssessment(
                level: max(assessment.level, activeMax),
                signals: activeSignals,
                panelLevels: assessment.panelLevels,
                provenance: assessment.provenance
            )
        }
        return assessment
    }

    private func updateStatusIcon(force: Bool = false) {
        let attentionLevel = currentAssessment.level
        let topSignalTitle = currentAssessment.signals.first?.title
        statusItem?.button?.toolTip = (attentionLevel == .needsYou && topSignalTitle != nil)
            ? "Underlay — \(topSignalTitle!)"
            : "Underlay"
        guard force || attentionLevel != lastStatusAttention else { return }
        lastStatusAttention = attentionLevel
        let image: NSImage
        if attentionLevel != .needsYou {
            image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.black.setFill()
                for (y, width) in [(12.0, 14.0), (8.0, 10.0), (4.0, 6.0)] { NSRect(x: 2, y: y, width: width, height: 2).fill() }
                return true
            }
            image.isTemplate = true
        } else {
            let dotColor = NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1.0)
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

    private func updateStatusTitle(frame: RenderFrame?) {
        guard let item = statusItem, let button = item.button else { return }
        let isActive: Bool
        if case .active = PowerPolicy.decide(state: state, config: config) {
            isActive = true
        } else {
            isActive = false
        }
        guard isActive, let format = config.menubarFormat, let frame else {
            if lastStatusTitle != nil || lastStatusFormatTemplate != nil {
                button.attributedTitle = NSAttributedString()
                button.imagePosition = .imageOnly
                item.length = NSStatusItem.squareLength
                lastStatusTitle = nil
                lastStatusFormatTemplate = nil
            }
            return
        }
        let rendered = format.renderFixedWidth { frame.resolveMetric($0) }
        guard rendered != lastStatusTitle || lastStatusFormatTemplate != format.rawTemplate else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .baselineOffset: 0.5,
        ]
        if lastStatusFormatTemplate != format.rawTemplate {
            let sample = " " + format.sampleWidthString()
            let textWidth = (sample as NSString).size(withAttributes: attrs).width.rounded(.up)
            // Fixed status-item width prevents neighboring menu-bar icons from shifting between ticks.
            item.length = max(NSStatusItem.squareLength, 24 + textWidth + 6)
            button.imagePosition = .imageLeading
            lastStatusFormatTemplate = format.rawTemplate
        }
        button.attributedTitle = NSAttributedString(string: " " + rendered, attributes: attrs)
        lastStatusTitle = rendered
    }

    private func frameWithIgnored(_ frame: RenderFrame) -> RenderFrame {
        RenderFrame(
            snapshot: frame.snapshot,
            cpuHistory: frame.cpuHistory, memoryHistory: frame.memoryHistory,
            netRxHistory: frame.netRxHistory, netTxHistory: frame.netTxHistory,
            powerWattsHistory: frame.powerWattsHistory, powerSystemWattsHistory: frame.powerSystemWattsHistory,
            diskReadHistory: frame.diskReadHistory, diskWriteHistory: frame.diskWriteHistory,
            netRttHistory: frame.netRttHistory,
            packError: frame.packError, ignoredProcessKeys: ignoredRunaways,
            aiQuotasDisplay: config.aiQuotasDisplay
        )
    }

    private func emitSample(runProcNow: Bool, allowPurgeable: Bool = true, gen: Int, onBattery: Bool) {
        let rawFrame: RenderFrame
        if let trace = replaySnapshots, !trace.isEmpty {
            let snap = trace[replayIndex % trace.count]
            replayIndex += 1
            rawFrame = replayReplayer.ingest(snap, packError: packStore.lastErrorSummary())
        } else {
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
            rawFrame = RenderFrame(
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
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen else { return }
            let frame = self.frameWithIgnored(rawFrame)
            self.lastFrame = frame; self.lastFrameObservedGroups = nil; self.ticks += 1
            self.currentAssessment = self.evaluatePacksAndFoldJournal(frame: frame)
            self.updateStatusIcon()
            self.updateStatusTitle(frame: frame)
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
            let quiet = self.effectiveQuietMode
            for controller in self.controllers where !controller.isOccluded {
                let evaluated = self.lastEvaluatedByPack[PackEvalKey(controller.pack)]
                self.record(controller.render(frame: frame, evaluated: evaluated, quietMode: quiet), for: controller)
            }
            self.pushUpdateToPeek(frame: frame)
        }
    }

    func reschedule() {
        let next = PowerPolicy.decide(state: state, config: config)
        guard next != decision || state.isOnBattery != scheduledOnBattery else { return }
        let prevDecision = decision
        decision = next; scheduledOnBattery = state.isOnBattery; generation += 1
        updateFeedDemand(decisionOverride: next)
        initialBurstWork?.cancel(); initialBurstWork = nil
        pendingSentinelWork?.cancel(); pendingSentinelWork = nil; pendingSentinelSource = nil
        sentinelFollowUpWork?.cancel(); sentinelFollowUpWork = nil
        timer?.cancel(); timer = nil
        guard case let .active(interval, leeway) = next else {
            updateStatusTitle(frame: nil)
            if case let .paused(reason) = next {
                if pauseStartedMonotonicNs == nil {
                    pauseStartedMonotonicNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
                }
                pauseStartedReason = reason
            }
            clearStaleProcessSnapshot()
            clearStalePowerSnapshot()
            clearStaleStorageSnapshot()
            clearStaleAIQuotasSnapshot()
            clearStaleNetworkRouteSnapshot()
            clearStaleCodingAgentsSnapshot()
            clearStaleDevPulseSnapshot()
            clearStaleDevPortsSnapshot()
            clearStaleEgressAtlasSnapshot()
            if case .paused(let reason) = next, reason != .occluded {
                // Immediately reset persistent evaluators on entering any non-occluded pause so a
                // screenLocked -> occluded -> active transition never carries stale pre-lock hold state.
                packEvaluators.values.forEach { $0.reset() }
                lastEvaluatedByPack.removeAll()
                currentAssessment = AttentionAssessment()
                updateStatusIcon()
            }
            return
        }
        if case .paused(let prevReason) = prevDecision {
            if prevReason != .occluded {
                // Non-occluded pauses (sleep/lock/LPM/hidden) invalidate pre-pause rule hold state.
                packEvaluators.values.forEach { $0.reset() }
                lastEvaluatedByPack.removeAll()
            }
            pendingPostPauseHoldExpiry = true
            if sentinelTouchedEngine {
                sentinelTouchedEngine = false
                let activeCaps = getActiveCapabilities()
                let anyProcActive = !activeCaps.intersection([.processes, .codingAgents, .devPulse]).isEmpty
                tickQueue.async { [weak self] in
                    guard let self else { return }
                    if !anyProcActive {
                        self.engine.resetProcessBaselines()
                    } else if !activeCaps.contains(.processes) {
                        self.engine.clearLastProcessSnapshot()
                    }
                    if !activeCaps.contains(.codingAgents) { self.engine.resetCodingAgentsBaselines() }
                    if !activeCaps.contains(.power) { self.engine.resetPowerBaselines() }
                    if !activeCaps.contains(.networkRoute) { self.engine.resetNetworkRouteBaselines() }
                }
            }
            if let startedNs = pauseStartedMonotonicNs, let reason = pauseStartedReason {
                let nowNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
                if nowNs > startedNs {
                    let gap = Double(nowNs - startedNs) / 1e9
                    if gap >= EventJournal.minRecordedPauseSeconds {
                        pendingResumeInfo = (gapSeconds: gap, reason: reason)
                    }
                }
            }
        }
        pauseStartedMonotonicNs = nil
        pauseStartedReason = nil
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
        if replaySnapshots == nil {
            // Follow initial baseline with a quick 400ms delta so CPU, NET, DISK, and PROC populate immediately without duplicating CacheDelete XPC.
            let burst = DispatchWorkItem { [weak self] in
                self?.emitSample(runProcNow: true, allowPurgeable: false, gen: gen, onBattery: onBattery)
            }
            self.initialBurstWork = burst
            tickQueue.asyncAfter(deadline: .now() + .milliseconds(400), execute: burst)
        }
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
        let peekTitle: String
        let peekTip: String
        switch hotkeyMonitor.status {
        case .registered(let spec):
            peekTitle = peekController.isVisible ? "Hide Peek HUD (\(spec.displayString))" : "Peek HUD (\(spec.displayString))"
            peekTip = "Hold \(spec.displayString) to glance without stealing focus; tap \(spec.displayString) to lock open with keyboard navigation and Rewind."
        case .conflict(let spec, let status):
            peekTitle = peekController.isVisible ? "Hide Peek HUD (Shortcut Unavailable)" : "Peek HUD (Shortcut Unavailable: \(spec.displayString))"
            peekTip = "Could not register \(spec.displayString) (OSStatus \(status)). Change peek_hotkey in ~/.config/underlay/config."
        case .disabled:
            peekTitle = peekController.isVisible ? "Hide Peek HUD" : "Peek HUD"
            peekTip = "Global shortcut disabled (peek_hotkey = off). Click to open interactive HUD."
        }
        add(peekTitle, #selector(togglePeekHUD), toolTip: peekTip)
        if let err = packStore.lastErrorSummary() {
            add("⚠ Pack Error: \(err.prefix(64))", nil)
        }
        if let themeErr = themeStore.lastErrorSummary() {
            add("⚠ Theme Error: \(themeErr.prefix(64))", nil)
        }
        if bootFallbackTriggered {
            add("Recovered to built-in Workstation after unclean exit", nil)
        }

        let cachedRunaways = activeRunaways(verifyAlive: false)
        let culprits = activeRunaways(verifyAlive: true)
        if cachedRunaways.count != culprits.count {
            let aliveKeys = Set(culprits.map(\.key))
            for stale in cachedRunaways where !aliveKeys.contains(stale.key) {
                removeRunawayFromLastFrame(stale.key)
            }
        }
        let nonRunawaySignals = currentAssessment.signals.filter { $0.sourceKey != "sys:runaway" && $0.sourceKey != "sys:wakeups" }
        if !culprits.isEmpty || !nonRunawaySignals.isEmpty {
            menu.addItem(.separator())
            add(currentAssessment.level == .needsYou ? "Needs Attention" : "Active Highlights", nil)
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
            } else if culprits.count > 1 {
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
            for sig in nonRunawaySignals.prefix(4) {
                let marker = sig.level == .needsYou ? "●" : "◦"
                let item = NSMenuItem(title: "\(marker) \(sig.title)", action: #selector(copyTextItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = "\(sig.title) — \(sig.detail)"
                item.toolTip = "Why: \(sig.detail)\nClick to copy."
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())

        let recentCount = eventJournal.events.count
        let recentTitle = recentCount > 0 ? "Recent Events (\(recentCount))" : "Recent Events"
        let recentItem = NSMenuItem(title: recentTitle, action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Recent Events")
        if eventJournal.events.isEmpty {
            addTo(recentMenu, "No notable events yet", nil)
        } else {
            for event in eventJournal.events.suffix(12).reversed() {
                let line = event.formattedLine()
                let item = NSMenuItem(title: line, action: #selector(copyTextItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = event.detail.map { "\(line) — \($0)" } ?? line
                var tipParts: [String] = []
                if let detail = event.detail, !detail.isEmpty { tipParts.append("Why: \(detail)") }
                if let bm = event.bookmark {
                    var snap = "CPU \(bm.cpuPercent)% · MEM \(bm.memoryPercent)% (\(bm.memoryPressure.label))"
                    if let name = bm.topCulpritName, let cpu = bm.topCulpritCpuPct {
                        snap += " · Top: \(name) \(Int(cpu.rounded()))%"
                    }
                    tipParts.append(snap)
                }
                tipParts.append("Click to copy.")
                item.toolTip = tipParts.joined(separator: "\n")
                recentMenu.addItem(item)
            }
            recentMenu.addItem(.separator())
            addTo(recentMenu, "Clear Recent Events", #selector(clearEventJournal))
        }
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)
        menu.addItem(.separator())

        let descriptors = packStore.allDescriptors()
        let screens = NSScreen.screens.compactMap { DisplayIdentity(screen: $0) }

        func populateDisplayMenu(_ targetMenu: NSMenu, identity: DisplayIdentity) {
            let current = assignmentOverride ?? config.resolveAssignment(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
            let activePackID: String
            let activeMode: PackMode?
            switch current {
            case .pack(let id, let mode):
                activePackID = packStore.resolveDescriptor(for: id, bootFallback: bootFallbackTriggered).id
                activeMode = mode
            case .off:
                activePackID = BuiltInPacks.defaultID
                activeMode = nil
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
            let userPacks = descriptors.filter { $0.isUserPack }
            for desc in builtIns {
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
            // Single display: zero submenus — 1-click mode toggle + 1-click view switching!
            populateDisplayMenu(menu, identity: only)
        } else {
            // Multiple displays: 1-level submenu per display with live view/mode inline.
            for identity in screens {
                let current = assignmentOverride ?? config.resolveAssignment(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
                let summary: String
                switch current {
                case .off: summary = "Off"
                case .pack(let id, let mode):
                    let packName = packStore.resolveDescriptor(for: id, bootFallback: bootFallbackTriggered).name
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
        let hasPerDisplayThemeOverrides = themeOverride == nil
            && (config.builtInTheme != nil || config.externalTheme != nil || !config.displayThemes.isEmpty)
        let activeSpec = themeOverride ?? config.themeSpec
        let activeThemeKey = activeSpec.resolve(isDarkAppearance: isDarkAppearance)
        let activeTheme = themeStore.resolveTheme(forKey: activeThemeKey)
        let themeLabel: String
        if hasPerDisplayThemeOverrides {
            themeLabel = "Theme — Per-Display"
        } else if activeSpec.isAdaptive {
            themeLabel = "Theme — \(activeTheme.name) (Auto)"
        } else {
            themeLabel = "Theme — \(activeTheme.name)"
        }
        let themeItem = NSMenuItem(title: themeLabel, action: nil, keyEquivalent: "")
        let themeMenu = NSMenu(title: "Theme")
        if hasPerDisplayThemeOverrides {
            addTo(themeMenu, "Per-display theme overrides active (selecting a theme applies to all)", nil)
            themeMenu.addItem(.separator())
        }
        let builtInThemes = PackTheme.all
        let customThemes = themeStore.userThemeList()
        for theme in builtInThemes {
            let item = NSMenuItem(title: theme.name, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme.themeKey
            item.state = (!hasPerDisplayThemeOverrides && theme.themeKey == activeTheme.themeKey) ? .on : .off
            item.toolTip = theme.description
            themeMenu.addItem(item)
        }
        if !customThemes.isEmpty {
            themeMenu.addItem(.separator())
            for theme in customThemes {
                let item = NSMenuItem(title: "\(theme.name) (Custom)", action: #selector(selectTheme(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = theme.themeKey
                item.state = (!hasPerDisplayThemeOverrides && theme.themeKey == activeTheme.themeKey) ? .on : .off
                item.toolTip = theme.description.isEmpty ? "Custom theme in ~/.config/underlay/themes" : theme.description
                themeMenu.addItem(item)
            }
        }
        themeItem.submenu = themeMenu
        menu.addItem(themeItem)

        let customItem = NSMenuItem(title: "Customize", action: nil, keyEquivalent: "")
        let customMenu = NSMenu(title: "Customize")
        addTo(customMenu, "Duplicate & Edit Current View…", #selector(duplicateCurrentPack))
        addTo(customMenu, "Open Packs Folder…", #selector(openPacksFolder))
        addTo(customMenu, "Open Themes Folder…", #selector(openThemesFolder))
        customMenu.addItem(.separator())
        addTo(customMenu, "Restore Default (Workstation · Terminal)", #selector(restoreDefaultPack))
        customItem.submenu = customMenu
        menu.addItem(customItem)

        let settingsItem = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let settingsMenu = NSMenu(title: "Settings")
        addTo(settingsMenu, "Calm Mode (Dim Nominal Panels)", #selector(toggleQuietMode), checked: config.quietMode, toolTip: "Softens nominal panels via leaf colors while keeping alerts vivid. Automatically bypassed when macOS Increase Contrast is enabled.")
        addTo(settingsMenu, "Pause on Low Power Mode", #selector(toggleLowPower), checked: config.pauseOnLowPower)
        addTo(settingsMenu, "Show AI Quotas as Remaining (% Left)", #selector(toggleAIQuotasDisplay), checked: config.aiQuotasDisplay == .remaining, toolTip: "Switch AI Quotas table bars and percentages between % Used and % Left.")
        addTo(settingsMenu, "Exclude from Screen Capture (Best Effort)", #selector(toggleCapture), checked: config.hideInScreenCapture, toolTip: "Uses NSWindow.sharingType = .none (best effort on macOS). Use Hide Underlay to completely remove desktop surfaces.")

        let mbItem = NSMenuItem(title: "Menu Bar Telemetry", action: nil, keyEquivalent: "")
        let mbMenu = NSMenu(title: "Menu Bar Telemetry")
        let offMB = NSMenuItem(title: "Off (Icon Only)", action: #selector(selectMenuBarFormat(_:)), keyEquivalent: "")
        offMB.target = self
        offMB.representedObject = ""
        offMB.state = (config.menubarFormat == nil) ? .on : .off
        mbMenu.addItem(offMB)
        mbMenu.addItem(.separator())
        var matchedPreset = false
        for preset in MenuBarFormatSpec.presets {
            let item = NSMenuItem(title: preset.label, action: #selector(selectMenuBarFormat(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.template
            let isSelected = (config.menubarFormat?.rawTemplate == preset.template)
            if isSelected { matchedPreset = true }
            item.state = isSelected ? .on : .off
            item.toolTip = preset.template
            mbMenu.addItem(item)
        }
        if let custom = config.menubarFormat, !matchedPreset {
            mbMenu.addItem(.separator())
            let customMB = NSMenuItem(title: "Custom: \(custom.rawTemplate)", action: nil, keyEquivalent: "")
            customMB.state = .on
            mbMenu.addItem(customMB)
        }
        mbItem.submenu = mbMenu
        settingsMenu.addItem(mbItem)

        let isBundledApp = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
        let loginStatus = isBundledApp ? SMAppService.mainApp.status : .notFound
        let loginEnabled = (loginStatus == .enabled)
        let loginTitle = (loginStatus == .requiresApproval)
            ? "Launch at Login (Approve in System Settings…)"
            : "Launch at Login"
        let loginItem = NSMenuItem(
            title: loginTitle,
            action: isBundledApp ? #selector(toggleLaunchAtLogin) : nil,
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.isEnabled = isBundledApp
        loginItem.state = loginEnabled ? .on : .off
        if !isBundledApp {
            loginItem.toolTip = "Launch at Login is available when running from Underlay.app."
        } else if loginStatus == .requiresApproval {
            loginItem.toolTip = "Click to open System Settings -> General -> Login Items to re-enable Underlay."
        } else {
            loginItem.toolTip = "Uses macOS ServiceManagement (SMAppService.mainApp) with zero background helpers or TCC prompts."
        }
        settingsMenu.addItem(loginItem)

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
        save(); rebuildDisplays(); peekController.invalidateCanvas()
    }

    @objc func selectTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              ThemeSpec.isValidThemeKey(raw) else { return }
        themeOverride = nil
        config.themeSpec = .fixed(raw)
        config.builtInTheme = nil
        config.externalTheme = nil
        config.displayThemes.removeAll()
        packStore.setTheme(themeStore.resolveTheme(forKey: raw))
        save()
        rebuildDisplays()
        peekController.invalidateCanvas()
    }

    @objc func duplicateCurrentPack() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let identity = screen.flatMap { DisplayIdentity(screen: $0) }
        let matched = identity.flatMap { id in controllers.first { $0.identity.displayID == id.displayID } } ?? controllers.first
        let activeID = matched?.pack.id ?? BuiltInPacks.defaultID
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
            peekController.invalidateCanvas()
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

    @objc func openThemesFolder() {
        try? FileManager.default.createDirectory(at: themeStore.themesDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(themeStore.themesDirectory)
    }

    @objc func restoreDefaultPack() {
        assignmentOverride = nil; themeOverride = nil; bootFallbackTriggered = false
        config.themeSpec = .default
        config.builtInTheme = nil
        config.externalTheme = nil
        config.displayThemes.removeAll()
        config.builtInAssignment = .pack(id: BuiltInPacks.defaultID, mode: .full)
        config.externalAssignment = .pack(id: BuiltInPacks.defaultID, mode: .full)
        config.displayAssignments.removeAll()
        packStore.setTheme(.default)
        save(); rebuildDisplays(); peekController.invalidateCanvas()
    }

    @objc func toggleHidden() { state.isHidden.toggle(); rebuildDisplays() }
    @objc func togglePeekHUD() { peekController.toggleLatched() }
    @objc func toggleLowPower() { config.pauseOnLowPower.toggle(); save(); reschedule() }
    @objc func toggleQuietMode() {
        config.quietMode.toggle()
        save()
        rerenderLastFrame()
    }
    @objc func clearEventJournal() {
        eventJournal.clearHistory()
    }
    @objc func copyTextItem(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
    @objc func toggleAIQuotasDisplay() {
        config.aiQuotasDisplay = (config.aiQuotasDisplay == .used) ? .remaining : .used
        save()
        rerenderLastFrame()
    }
    @objc func toggleCapture() {
        config.hideInScreenCapture.toggle()
        peekController.hideInScreenCapture = config.hideInScreenCapture
        save()
        rebuildDisplays()
    }
    @objc func selectMenuBarFormat(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        config.menubarFormat = raw.isEmpty ? nil : MenuBarFormatSpec.parse(raw)
        save()
        updateActiveCapabilities()
        updateStatusTitle(frame: lastFrame)
    }
    @objc func toggleLaunchAtLogin() {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else { return }
        let status = SMAppService.mainApp.status
        if status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            if status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Cannot toggle Launch at Login: %@", error.localizedDescription)
        }
    }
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
        guard let owner = DarwinProcessProbe.ownerUID(pid: row.key.pid), owner == getuid() else { return false }
        guard DarwinProcessProbe.verifyStartAbstime(pid: row.key.pid, expected: row.key.startAbstime) else { return false }
        // Fail closed: always verify the live executable path so unflagged rows without a
        // cached path cannot bypass `/System/Library/CoreServices/` or basename protection.
        guard let livePath = DarwinProcessProbe().executablePath(pid: row.key.pid), !livePath.isEmpty else {
            return false
        }
        for path in [livePath, row.executablePath].compactMap({ $0 }) {
            let base = (path as NSString).lastPathComponent
            if protectedProcessNames.contains(base) || path.hasPrefix("/System/Library/CoreServices/") {
                return false
            }
        }
        return true
    }

    @objc func confirmQuitProcess(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? ProcessRow else { return }
        presentQuitConfirmation(for: row)
    }

    private func presentQuitConfirmation(for row: ProcessRow) {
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
        ignoreRunaway(key: row.key)
    }

    private func ignoreRunaway(key: ProcessKey) {
        ignoredRunaways.insert(key)
        if ignoredRunaways.count > 64 {
            ignoredRunaways = ignoredRunaways.filter { DarwinProcessProbe.verifyStartAbstime(pid: $0.pid, expected: $0.startAbstime) }
        }
        if let existing = lastFrame {
            let updated = frameWithIgnored(existing)
            lastFrame = updated
            currentAssessment = evaluatePacksAndFoldJournal(
                frame: updated,
                observedGroups: lastFrameObservedGroups
            )
            updateStatusIcon()
            let quiet = effectiveQuietMode
            for controller in controllers where !controller.isOccluded {
                let evaluated = lastEvaluatedByPack[PackEvalKey(controller.pack)]
                record(controller.render(frame: updated, evaluated: evaluated, quietMode: quiet, force: true), for: controller)
            }
            pushUpdateToPeek(frame: updated)
        } else {
            updateStatusIcon()
        }
    }

    @objc func quit() {
        initialBurstWork?.cancel(); initialBurstWork = nil
        timer?.cancel(); timer = nil; generation += 1
        if options.json {
            let impact = selfImpact(sinceLaunch: true), sorted = renderTimes.sorted()
            let quantized: Any = lastFrame.flatMap { try? JSONEncoder().encode($0.snapshot.quantized) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
            let aggregate = PackCompiler.aggregateResources(controllers.map(\.plan))
            let peekBytes = peekController.retainedRasterBytes
            let totalRasterBytes = aggregate.ownedRasterBytes + peekBytes
            let summary: [String: Any] = [
                "physFootprintMB": impact.0, "avgCpuPct": impact.1,
                "ownedRasterBytes": totalRasterBytes,
                "ownedRasterMB": Double(totalRasterBytes) / 1_048_576.0,
                "peekRasterMB": Double(peekBytes) / 1_048_576.0,
                "budgetDowngradedDisplays": budgetDowngradedDisplays,
                "budgetSkippedDisplays": budgetSkippedDisplays,
                "configuredDisplays": controllers.count, "displaysRendered": renderedDisplayIDs.count,
                "activePacks": controllers.map { "\($0.pack.id):\($0.mode.rawValue)" },
                "ticks": ticks, "blits": blits, "skippedUnchanged": skipped,
                "avgRenderUs": sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count),
                "p95RenderUs": nearestRankPercentile(sorted, fraction: 0.95),
                "attention": currentAssessment.level.shortKey,
                "journalEvents": eventJournal.events.count,
                "quietMode": effectiveQuietMode,
                "peekHotkey": {
                    switch hotkeyMonitor.status {
                    case .registered(let s): return "registered:\(s.serialized)"
                    case .conflict(let s, let st): return "conflict:\(s.serialized):\(st)"
                    case .disabled: return "disabled"
                    }
                }(),
                "lastQuantized": quantized
            ]
            if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) { print(text); fflush(stdout) }
        }
        NSApp.terminate(nil)
    }
}
