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

extension PeekHotkeySpec {
    var menuKeyEquivalent: String {
        switch keyName {
        case "space": return " "
        case "tab": return "\t"
        case "grave": return "`"
        case "minus": return "-"
        case "equal": return "="
        default:
            if keyName.hasPrefix("f"), let index = Int(keyName.dropFirst()), (1...12).contains(index),
               let scalar = UnicodeScalar(Int(NSEvent.SpecialKey.f1.rawValue) + index - 1) {
                return String(scalar)
            }
            return keyName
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
    private var quotaMenuPanel: QuotaMenuPanel?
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
    private var currentAlerts: [PeekInspection] = []
    private var pauseStartedMonotonicNs: UInt64?
    private var pauseStartedReason: PauseReason?
    private var pendingResumeInfo: (gapSeconds: Double, reason: PauseReason)?
    private var pendingPostPauseHoldExpiry = false
    private let hotkeyMonitor = HotkeyMonitor()
    let peekController = PeekHUDController()
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var routeStore: SCDynamicStore?
    private var routeRunLoopSource: CFRunLoopSource?
    private var lastSentinelTriggerNs: UInt64 = 0
    private var pendingSentinelWork: DispatchWorkItem?
    private var pendingSentinelSources: Set<String> = []
    // Updated on main after a sample is accepted. Clearing a hidden surface's rows
    // must not discard the evidence needed to clear an outstanding alert.
    private(set) var lastHookStates: [String: AgentHookEventState] = [:]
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
        pendingSentinelWork?.cancel(); pendingSentinelWork = nil; pendingSentinelSources.removeAll()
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
        let fd = open(path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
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
                if !src.data.intersection([.delete, .rename]).isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.installFeedsEventWatcher(preserveLastFingerprint: true)
                    }
                }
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
                let gen = self.generation
                let currentDecision = PowerPolicy.decide(state: self.state, config: self.config)
                if case .active = currentDecision, self.getActiveCapabilities().contains(.codingAgents) {
                    let onBattery = self.state.isOnBattery
                    self.tickQueue.async { [weak self] in
                        self?.emitSample(runProcNow: true, allowPurgeable: false, gen: gen, onBattery: onBattery)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == gen else { return }
                            self.lastAgentEventsFingerprint = nextFp
                        }
                    }
                } else if case .paused(.occluded) = currentDecision {
                    let feeds = self.feedsDirectoryURL
                    self.tickQueue.async { [weak self] in
                        let feed = DarwinAgentEventFeedProbe(directoryURL: feeds).readRawAgentEventFeed()
                        let states = CodingAgentProbeLogic.notableHookStates(
                            sample: feed, wallUnixSeconds: Date().timeIntervalSince1970
                        )
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == gen,
                                  self.currentAgentEventsFingerprint() == nextFp else { return }
                            self.lastAgentEventsFingerprint = nextFp
                            if states != self.lastHookStates {
                                self.triggerOccludedSentinelProbe(source: "agent-events")
                            }
                        }
                    }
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
        triggerOccludedSentinelProbe(sources: [source])
    }

    private func triggerOccludedSentinelProbe(sources: Set<String>) {
        guard !sources.isEmpty,
              replaySnapshots == nil,
              case .paused(.occluded) = PowerPolicy.decide(state: state, config: config) else { return }
        let nowNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
        let cooldownNs: UInt64 = 5_000_000_000
        if lastSentinelTriggerNs > 0 && nowNs > lastSentinelTriggerNs {
            let elapsed = nowNs - lastSentinelTriggerNs
            if elapsed < cooldownNs {
                // Coalesce burst notifications by unioning sources so e.g. agent-events never drops thermal follow-up.
                pendingSentinelSources.formUnion(sources)
                if pendingSentinelWork == nil {
                    let remainingMs = max(50, Int((cooldownNs - elapsed) / 1_000_000))
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        let nextSources = self.pendingSentinelSources
                        self.pendingSentinelWork = nil
                        self.pendingSentinelSources.removeAll()
                        self.triggerOccludedSentinelProbe(sources: nextSources)
                    }
                    pendingSentinelWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(remainingMs), execute: work)
                }
                return
            }
        }
        let allSources = pendingSentinelSources.union(sources)
        pendingSentinelWork?.cancel()
        pendingSentinelWork = nil
        pendingSentinelSources.removeAll()
        lastSentinelTriggerNs = nowNs
        let primarySource = allSources.max { a, b in
            let pa = Self.sentinelPriority(a), pb = Self.sentinelPriority(b)
            return pa != pb ? pa < pb : a > b
        } ?? "thermal"
        runOccludedSentinelSample(
            primarySource: primarySource,
            includeCodingAgents: allSources.contains("agent-events"),
            allowCpuFollowUp: allSources.contains("thermal")
        )
    }

    private func runOccludedSentinelSample(primarySource: String, includeCodingAgents: Bool, allowCpuFollowUp: Bool) {
        let onBattery = state.isOnBattery
        let gen = generation
        var sentinelCaps: SampleCapabilities = [.coreFast, .processes, .power, .networkRoute]
        var sentinelGroups: MetricGroup = [.coreFast, .processes, .power, .networkRoute]
        if includeCodingAgents {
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
            let hookStates = self.engine.sampledHookStates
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
                        self.runOccludedSentinelSample(
                            primarySource: primarySource,
                            includeCodingAgents: includeCodingAgents,
                            allowCpuFollowUp: false
                        )
                    }
                    self.sentinelFollowUpWork = followUp
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: followUp)
                    return
                }
                self.recordAttention(frame: frame, hookStates: hookStates, sentinelSource: primarySource, observedGroups: sentinelGroups)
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
                recordAttention(frame: frame, hookStates: nil, observedGroups: lastFrameObservedGroups)
            }
        }
        updateStatusIcon()
    }

    func recordAttention(
        frame: RenderFrame, hookStates: [String: AgentHookEventState]?,
        sentinelSource: String? = nil, observedGroups: MetricGroup? = nil
    ) {
        if let hookStates { lastHookStates = hookStates }
        currentAssessment = evaluatePacksAndFoldJournal(frame: frame, sentinelSource: sentinelSource, observedGroups: observedGroups)
        // A covered display drops the live tables. Preserve the detail from the
        // observation that produced each alert until its group is sampled again.
        currentAlerts = currentAssessment.signals.map { signal in
            if let observedGroups, let group = signal.metricGroup, !observedGroups.isSuperset(of: group),
               let previous = currentAlerts.first(where: { $0.event.sourceKey == signal.sourceKey }) {
                return previous
            }
            let metric = currentAssessment.provenance.first { $0.sourceKey == signal.sourceKey }?.metric
            return PeekInspection(signal: signal, frame: frame, metric: metric)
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
        let hookStates = engine.sampledHookStates
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen else { return }
            let frame = self.frameWithIgnored(rawFrame)
            self.lastFrame = frame; self.lastFrameObservedGroups = nil; self.ticks += 1
            self.recordAttention(frame: frame, hookStates: hookStates)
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
        if next == .paused(.occluded), decision == next {
            // No sampling timer to change. Preserve queued agent and thermal work.
            scheduledOnBattery = state.isOnBattery
            return
        }
        guard next != decision || state.isOnBattery != scheduledOnBattery else { return }
        let prevDecision = decision
        decision = next; scheduledOnBattery = state.isOnBattery; generation += 1
        updateFeedDemand(decisionOverride: next)
        initialBurstWork?.cancel(); initialBurstWork = nil
        pendingSentinelWork?.cancel(); pendingSentinelWork = nil; pendingSentinelSources.removeAll()
        sentinelFollowUpWork?.cancel(); sentinelFollowUpWork = nil
        timer?.cancel(); timer = nil
        guard case let .active(interval, leeway) = next else {
            updateStatusTitle(frame: nil)
            if case let .paused(reason) = next {
                if pauseStartedMonotonicNs == nil {
                    pauseStartedMonotonicNs = DarwinSystemProbe.monotonicContinuousNanoseconds()
                }
                pauseStartedReason = reason
                if reason == .occluded {
                    // An active feed sample may have been invalidated by this transition.
                    if feedsWatcherSource != nil { scheduleAgentEventsCheck() }
                } else {
                    lastHookStates.removeAll()
                }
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
                currentAlerts.removeAll()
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

    // MARK: - Menu bar

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu !== self.menu {
            populateIntegrations(menu)
            return
        }

        let screens = NSScreen.screens.compactMap(DisplayIdentity.init)
        let allDisabled = !screens.isEmpty && screens.allSatisfy { assignment(for: $0) == .off }
        if allDisabled && !state.isHidden {
            addTo(menu, "Choose a view to show the dashboard", nil)
        } else if case let .paused(reason) = PowerPolicy.decide(state: state, config: config) {
            addTo(menu, reason == .occluded ? "Dashboard covered · Sampling paused" : reason.label, nil)
        } else if let q = lastFrame?.snapshot.quantized {
            addTo(menu, "CPU \(q.cpuPercent)%    Memory \(q.memoryPercent)%", nil)
        } else {
            addTo(menu, "Starting telemetry…", nil)
        }
        let culprits = verifiedRunaways()
        addAlerts(to: menu, culprits: culprits)
        addConfigurationIssues(to: menu, screens: screens)
        addQuotaPanel(to: menu)
        menu.addItem(.separator())
        let peek = addTo(menu, peekController.isVisible ? "Close Peek" : "Peek", #selector(togglePeekHUD))
        if case .registered(let shortcut) = hotkeyMonitor.status {
            peek.keyEquivalent = shortcut.menuKeyEquivalent
            var modifiers: NSEvent.ModifierFlags = []
            if shortcut.modifiers.contains(.control) { modifiers.insert(.control) }
            if shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
            if shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
            if shortcut.modifiers.contains(.command) { modifiers.insert(.command) }
            peek.keyEquivalentModifierMask = modifiers
            peek.toolTip = "Tap \(shortcut.displayString) to inspect. Hold for a quick look."
        }
        let recent = submenu("Recent Activity", in: menu)
        if eventJournal.events.isEmpty {
            addTo(recent, "No recent activity", nil)
        } else {
            for event in eventJournal.events.suffix(12).reversed() {
                addTo(recent, event.formattedLine(), #selector(inspectItem(_:)), toolTip: event.detail, value: PeekInspection(event: event))
            }
            recent.addItem(.separator())
            addTo(recent, "Clear Recent Activity", #selector(clearEventJournal))
        }
        menu.addItem(.separator())
        addDisplayChoices(to: menu, screens: screens)
        populateSettings(submenu("Settings", in: menu), screens: screens, culprits: culprits)
        menu.addItem(.separator())
        if !allDisabled || state.isHidden {
            addTo(menu, state.isHidden ? "Show Underlay" : "Hide Underlay", #selector(toggleHidden), key: "h")
        }
        addTo(menu, "Quit Underlay", #selector(quit), key: "q")
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        quotaMenuPanel?.teardown()
        quotaMenuPanel = nil
    }

    private func addQuotaPanel(to menu: NSMenu) {
        // Sampling stops while the dashboard is covered, so the menu reads the feed itself.
        let raw = DarwinAIQuotaProbe(directoryURL: feedsDirectoryURL).readRawAIQuotas()
        let quotas = AIQuotaProbeLogic.buildSnapshot(raw: raw, monotonicNs: 0, wallUnixSeconds: Date().timeIntervalSince1970)
        guard quotas.status.freshness == .live || quotas.status.freshness == .stale,
              let screen = statusItem?.button?.window?.screen ?? NSScreen.main,
              let panel = QuotaMenuPanel(
                  quotas: quotas, theme: resolvedTheme(for: DisplayIdentity(screen: screen)),
                  display: config.aiQuotasDisplay, screen: screen
              ) else { return }
        quotaMenuPanel = panel
        menu.addItem(.separator())
        let item = NSMenuItem()
        item.view = panel.view
        menu.addItem(item)
    }

    private func verifiedRunaways() -> [ProcessRow] {
        let culprits = activeRunaways(verifyAlive: true)
        let aliveKeys = Set(culprits.map(\.key))
        for stale in activeRunaways() where !aliveKeys.contains(stale.key) {
            removeRunawayFromLastFrame(stale.key)
        }
        return culprits
    }

    func addAlerts(to menu: NSMenu, culprits: [ProcessRow]) {
        var alerts = currentAlerts
        if !culprits.isEmpty {
            alerts.removeAll { alert in
                let key = alert.event.sourceKey
                return key == "sys:runaway" || key == "sys:wakeups"
                    || currentAssessment.provenance.contains { $0.sourceKey == key && $0.metric == .procSentinelState }
            }
        }
        for row in culprits {
            let signal = AttentionSignal(
                sourceKey: "process:\(row.key.pid)", panelID: nil, level: row.flag == .wakeups ? .notice : .needsYou,
                title: "\(row.name) · PID \(row.key.pid) · \(formatRunawayTag(row))",
                detail: "PID \(row.key.pid) · \(formatBytes(Double(row.footprintBytes)))"
            )
            alerts.append(PeekInspection(signal: signal, frame: lastFrame, metric: nil, process: row.key))
        }
        var shown = Set<String>()
        var more: NSMenu?
        for alert in alerts.sorted(by: { $0.event.level > $1.event.level }) {
            let event = alert.event
            guard shown.insert(event.summary).inserted else { continue }
            if shown.count == 4 { more = submenu("More Alerts", in: menu) }
            let mark = event.level == .needsYou ? "●" : "◦"
            addTo(more ?? menu, "\(mark) \(event.summary)", #selector(inspectItem(_:)), toolTip: event.detail, value: alert)
        }
    }

    @objc func inspectItem(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? PeekInspection else { return }
        peekController.inspect(selection)
    }

    private func assignment(for display: DisplayIdentity) -> DisplayAssignment {
        assignmentOverride ?? config.resolveAssignment(displayUUID: display.uuid, isBuiltIn: display.isBuiltIn)
    }

    private func addConfigurationIssues(to menu: NSMenu, screens: [DisplayIdentity]) {
        if bootFallbackTriggered {
            addTo(menu, "Using Workstation after an interrupted launch", #selector(openPacksFolder))
        }
        var packError: String?
        for screen in screens {
            guard case .pack(let id, _) = assignment(for: screen) else { continue }
            let theme = resolvedTheme(for: screen)
            if let error = packStore.validationError(for: id, theme: theme) {
                packError = "\(id) · \(error)"
                break
            }
            if packStore.pack(id: id, theme: theme) == nil {
                packError = "Missing view “\(id)” · Showing Workstation"
                break
            }
        }
        if let error = packError ?? packStore.lastErrorSummary() {
            addTo(menu, "⚠ \(error.prefix(64))", #selector(openPacksFolder), toolTip: error)
        }
        if let error = themeStore.lastErrorSummary() {
            addTo(menu, "⚠ \(error.prefix(64))", #selector(openThemesFolder), toolTip: error)
        }
        if case .conflict(let spec, _) = hotkeyMonitor.status {
            addTo(menu, "Shortcut \(spec.displayString) unavailable · Edit Config…", #selector(openConfig))
        }
    }

    private struct ViewChoice {
        let display: DisplayIdentity
        let assignment: DisplayAssignment
    }

    private struct ThemeChoice {
        let display: DisplayIdentity?
        let key: String
    }

    private func addDisplayChoices(to menu: NSMenu, screens: [DisplayIdentity]) {
        let several = screens.count > 1
        let views = several ? submenu("View", in: menu) : menu
        let themes = several ? submenu("Theme", in: menu) : menu
        for display in screens {
            let current = assignment(for: display)
            let theme = resolvedTheme(for: display)
            let id: String
            let mode: PackMode?
            let summary: String
            switch current {
            case .pack(let packID, let size):
                id = packID
                mode = size
                let name = packStore.resolveDescriptor(for: id, theme: theme, bootFallback: bootFallbackTriggered).name
                summary = size == .compact ? "\(name) · Compact" : name
            case .off:
                id = BuiltInPacks.defaultID
                mode = nil
                summary = "Off"
            }
            let view = submenu("\(several ? display.name : "View") — \(summary)", in: views)
            func choice(_ title: String, _ assignment: DisplayAssignment, checked: Bool, tip: String? = nil) {
                addTo(view, title, #selector(selectAssignment(_:)), checked: checked, toolTip: tip,
                      value: ViewChoice(display: display, assignment: assignment))
            }
            let descriptors = packStore.allDescriptors(theme: theme)
            for descriptor in descriptors {
                choice(descriptor.name, .pack(id: descriptor.id, mode: mode ?? .full),
                       checked: mode != nil && descriptor.id == id, tip: descriptor.description)
            }
            view.addItem(.separator())
            for size in PackMode.allCases {
                // Size is independent of the effective fallback during a broken or missing edit.
                choice(size.label, .pack(id: id, mode: size), checked: size == mode)
            }
            if several { choice("Off on This Display", .off, checked: current == .off) }

            let spec = themeOverride ?? config.resolveThemeSpec(displayUUID: display.uuid, isBuiltIn: display.isBuiltIn)
            let label = spec.isAdaptive ? "\(theme.name) (Auto)" : theme.name
            let themeMenu = submenu("\(several ? display.name : "Theme") — \(label)", in: themes)
            let hasOverride = display.uuid.flatMap { config.displayThemes[$0.uppercased()] } != nil
                || (display.isBuiltIn ? config.builtInTheme : config.externalTheme) != nil
            for candidate in themeStore.allThemes() {
                addTo(themeMenu, candidate.name, #selector(selectTheme(_:)), checked: candidate.themeKey == theme.themeKey,
                      toolTip: candidate.description, value: ThemeChoice(display: several || hasOverride ? display : nil, key: candidate.themeKey))
            }
        }
    }

    private func populateSettings(_ settingsMenu: NSMenu, screens: [DisplayIdentity], culprits: [ProcessRow]) {
        addTo(settingsMenu, "Dim Quiet Panels", #selector(toggleQuietMode), checked: config.quietMode,
              toolTip: "Keep alerts bright. macOS Increase Contrast overrides this setting.")
        addTo(settingsMenu, "Pause in Low Power Mode", #selector(toggleLowPower), checked: config.pauseOnLowPower)
        addTo(settingsMenu, "Show AI Quota Remaining", #selector(toggleAIQuotasDisplay), checked: config.aiQuotasDisplay == .remaining)
        addTo(settingsMenu, "Exclude from Screen Capture (Best Effort)", #selector(toggleCapture), checked: config.hideInScreenCapture,
              toolTip: "Some capture tools can still show the dashboard. Use Hide Underlay to remove it.")
        let mbMenu = submenu("Menu Bar Telemetry", in: settingsMenu)
        addTo(mbMenu, "Icon Only", #selector(selectMenuBarFormat(_:)), checked: config.menubarFormat == nil, value: "")
        for preset in MenuBarFormatSpec.presets {
            addTo(mbMenu, preset.label, #selector(selectMenuBarFormat(_:)), checked: config.menubarFormat?.rawTemplate == preset.template,
                  toolTip: preset.template, value: preset.template)
        }
        if let custom = config.menubarFormat, !MenuBarFormatSpec.presets.contains(where: { $0.template == custom.rawTemplate }) {
            addTo(mbMenu, "Custom Format…", #selector(openConfig), checked: true, toolTip: custom.rawTemplate)
        }
        let bundled = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
        let status = bundled ? SMAppService.mainApp.status : .notFound
        let loginTitle = status == .requiresApproval ? "Approve Launch at Login…" : "Launch at Login"
        addTo(settingsMenu, loginTitle, bundled ? #selector(toggleLaunchAtLogin) : nil, checked: status == .enabled,
              toolTip: bundled ? nil : "Available when running Underlay.app.")
        settingsMenu.addItem(.separator())
        let integrations = submenu("Integrations", in: settingsMenu)
        integrations.delegate = self
        if !culprits.isEmpty {
            let processes = submenu("Process Actions", in: settingsMenu)
            for row in culprits.prefix(3) {
                let target = submenu("\(row.name) · PID \(row.key.pid)", in: processes)
                addTo(target, "Ignore for This Run", #selector(ignoreRunawayProcess(_:)), value: row)
                addTo(target, "Copy Quit Command", #selector(copyKillCommand(_:)), value: row)
                let canQuit = Self.canSafelySignal(row: row)
                addTo(target, "Quit \(row.name)…", canQuit ? #selector(confirmQuitProcess(_:)) : nil,
                      toolTip: canQuit ? nil : "This process is protected or belongs to another user.", value: row)
            }
        }
        let active = screens.filter { assignment(for: $0) != .off }
        if let only = active.first, active.count == 1 {
            addTo(settingsMenu, "Duplicate & Edit Current View…", #selector(duplicateCurrentPack(_:)), value: only)
        } else if !active.isEmpty {
            let duplicate = submenu("Duplicate & Edit View", in: settingsMenu)
            for screen in active {
                addTo(duplicate, screen.name, #selector(duplicateCurrentPack(_:)), value: screen)
            }
        }
        addTo(settingsMenu, "Open Views Folder…", #selector(openPacksFolder))
        addTo(settingsMenu, "Open Themes Folder…", #selector(openThemesFolder))
        addTo(settingsMenu, "Open Config File…", #selector(openConfig))
        addTo(settingsMenu, "Restore Workstation & Terminal…", #selector(restoreDefaultPack))
        settingsMenu.addItem(.separator())
        let impact = selfImpact(sinceLaunch: false)
        addTo(settingsMenu, String(format: "Underlay uses %.0f MiB", impact.0), nil)
    }

    private func populateIntegrations(_ menu: NSMenu) {
        // Read only when this submenu opens, never on a timer or on every status click.
        for feed in LocalFeed.allCases {
            let report = feed.inspect(in: feedsDirectoryURL)
            let name: String
            switch feed {
            case .agents: name = "Agent Alerts"
            case .quotas: name = "AI Quotas"
            case .builds: name = "Containers & Worktrees"
            case .latency: name = "Network Latency"
            }
            let state: String
            switch report.status {
            case .live: state = "Connected"
            case .missing: state = "No Data"
            case .stale: state = "Out of Date"
            case .permissionDenied: state = "Check Permissions"
            case .tooLarge, .invalid, .ioError: state = "Check File"
            }
            addTo(menu, "\(name) — \(state)…", #selector(showIntegration(_:)), toolTip: report.reason, value: feed)
        }
    }

    @objc private func showIntegration(_ sender: NSMenuItem) {
        guard let feed = sender.representedObject as? LocalFeed else { return }
        let alert = NSAlert()
        alert.messageText = String(sender.title.dropLast())
        let report = feed.inspect(in: feedsDirectoryURL)
        var instructions: String
        switch report.status {
        case .permissionDenied:
            instructions = "Check that you own the feeds folder and can access its parent folders. Use mode 0700 for the folder and 0600 for a regular file. Links are unsupported."
        case .invalid, .tooLarge, .ioError:
            instructions = report.reason ?? "Check the local file."
        case .live, .missing, .stale:
            switch feed {
            case .agents:
                instructions = "Run a preview command in Terminal to see how to connect Claude Code approvals or Codex turn notifications. The preview leaves your settings unchanged."
            case .quotas:
                instructions = "Point your quota exporter at this file. Underlay reads local usage totals and never needs your API key. See Optional local feeds in the README for the file format."
            case .builds:
                instructions = "Use the optional underlay-feeds.py collector with --feeds dev-pulse to report local containers and Git worktrees."
            case .latency:
                instructions = "The optional underlay-feeds.py collector uses --feeds net-rtt to ping 1.1.1.1. Choose a different destination with --rtt-target."
            }
        }
        let file = feedsDirectoryURL.appendingPathComponent(feed.filename)
        alert.informativeText = "\(instructions)\n\n\(file.path)"
        alert.addButton(withTitle: "Done")
        let preview = feed == .agents && report.status != .permissionDenied
        if preview {
            alert.addButton(withTitle: "Copy Claude Preview")
            alert.addButton(withTitle: "Copy Codex Preview")
        } else {
            alert.addButton(withTitle: "Copy File Path")
        }
        let result = alert.runModal()
        guard result == .alertSecondButtonReturn || result == .alertThirdButtonReturn else { return }
        var text = file.path
        if preview {
            let cli = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("underlay-cli").path ?? "underlay-cli"
            let agent = result == .alertSecondButtonReturn ? "claude" : "codex"
            text = "\(AgentHookInstaller.shellQuoted(cli)) agent install \(agent)"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func submenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let menu = NSMenu(title: title)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        parent.addItem(item)
        return menu
    }

    @discardableResult
    private func addTo(_ menu: NSMenu, _ title: String, _ action: Selector?, checked: Bool = false,
                       key: String = "", toolTip: String? = nil, value: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = action != nil
        item.state = checked ? .on : .off
        item.toolTip = toolTip
        item.representedObject = value
        menu.addItem(item)
        return item
    }

    func save() { do { try config.saveAtomically(to: configURL) } catch { NSLog("Cannot save Underlay config: %@", error.localizedDescription) } }

    @objc func selectAssignment(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ViewChoice else { return }
        applyAssignment(choice.assignment, to: choice.display)
    }

    private func applyAssignment(_ assignment: DisplayAssignment, to display: DisplayIdentity) {
        assignmentOverride = nil
        bootFallbackTriggered = false
        if let uuid = display.uuid { config.setAssignment(assignment, forDisplayUUID: uuid) }
        else if display.isBuiltIn { config.builtInAssignment = assignment }
        else { config.externalAssignment = assignment }
        save()
        rebuildDisplays()
        peekController.invalidateCanvas()
    }

    @objc func selectTheme(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ThemeChoice else { return }
        themeOverride = nil
        let spec = ThemeSpec.fixed(choice.key)
        if let display = choice.display {
            if let uuid = display.uuid { config.setTheme(spec, forDisplayUUID: uuid) }
            else if display.isBuiltIn { config.builtInTheme = spec }
            else { config.externalTheme = spec }
        } else {
            config.themeSpec = spec
        }
        packStore.setTheme(defaultResolvedTheme())
        save()
        rebuildDisplays()
        peekController.invalidateCanvas()
    }

    @objc func duplicateCurrentPack(_ sender: NSMenuItem) {
        guard let display = sender.representedObject as? DisplayIdentity else { return }
        do {
            if let url = try duplicateCurrentView(on: display) { NSWorkspace.shared.open(url) }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func duplicateCurrentView(on display: DisplayIdentity) throws -> URL? {
        guard case .pack(let id, let mode) = assignment(for: display) else { return nil }
        let theme = resolvedTheme(for: display)
        let visible = controllers.first { $0.identity.displayID == display.displayID }
        let source = packStore.resolveDescriptor(for: visible?.pack.id ?? id, theme: theme, bootFallback: bootFallbackTriggered)
        let (newID, url) = try packStore.duplicatePack(id: source.id, theme: theme)
        applyAssignment(.pack(id: newID, mode: mode), to: display)
        return url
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
        let alert = NSAlert()
        alert.messageText = "Restore Workstation and Terminal?"
        alert.informativeText = "This resets the view and theme on every display. Your custom files stay in place."
        alert.addButton(withTitle: "Restore Defaults")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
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
        pushUpdateToPeek(frame: lastFrame)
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
            recordAttention(frame: updated, hookStates: nil, observedGroups: lastFrameObservedGroups)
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
