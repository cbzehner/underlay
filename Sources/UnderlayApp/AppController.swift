import AppKit
import Darwin
import Foundation
import IOKit.ps
import UnderlayRuntime
import TelemetryCore

struct CLIOptions {
    var configURL = UnderlayConfig.defaultConfigURL()
    var layout: DisplayLayout?
    var duration: Double?
    var json = false
    static let help = """
    Usage: Underlay [--config PATH] [--layout off|horizon|canvas] [--duration-s SECONDS] [--json] [--help]
    """
    init(arguments: [String]) {
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--json": json = true
            case "--config", "--layout", "--duration-s":
                guard index + 1 < arguments.count else { fputs("Missing value for \(argument)\n", stderr); exit(2) }
                index += 1
                let value = arguments[index]
                switch argument {
                case "--config": configURL = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
                case "--layout":
                    guard let parsed = DisplayLayout(rawValue: value) else { fputs("Invalid layout\n", stderr); exit(2) }; layout = parsed
                default:
                    guard let parsed = Double(value), parsed.isFinite, parsed >= 0 else { fputs("Invalid duration\n", stderr); exit(2) }; duration = parsed
                }
            default: fputs("Unknown option: \(argument)\n", stderr); exit(2)
            }
            index += 1
        }
    }
}

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let options: CLIOptions
    let configURL: URL
    var config: UnderlayConfig
    var layoutOverride: DisplayLayout?
    var state = RuntimeState()
    let tickQueue = DispatchQueue(label: "com.cbzehner.underlay.tick", qos: .utility)
    let engine: TelemetryEngine
    var watcher: ConfigDirectoryWatcher?
    var controllers: [DisplaySurfaceController] = []
    var renderedDisplayIDs: Set<CGDirectDisplayID> = []
    var statusItem: NSStatusItem?
    let menu = NSMenu()
    var timer: DispatchSourceTimer?
    var decision: ScheduleDecision?
    var powerSource: CFRunLoopSource?
    var screenWork: DispatchWorkItem?
    var lastFrame: RenderFrame?
    var ticks = 0, blits = 0, skipped = 0
    var renderTimes: [Double] = []
    let started = ProcessInfo.processInfo.systemUptime
    var lastCPU: (time: Double, cpu: Double)?
    var generation = 0

    init(options: CLIOptions) {
        self.options = options; configURL = options.configURL; layoutOverride = options.layout
        let config = UnderlayConfig.load(from: options.configURL)
        self.config = config
        engine = TelemetryEngine(probe: DarwinSystemProbe(), maxSampleGapSeconds: max(300, Double(max(config.intervalAcMs, config.intervalBatteryMs)) / 1000 * 2.5))
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            for (y, width) in [(12.0, 14.0), (8.0, 10.0), (4.0, 6.0)] { NSRect(x: 2, y: y, width: width, height: 2).fill() }
            return true
        }
        image.isTemplate = true; item.button?.image = image; menu.delegate = self; item.menu = menu; statusItem = item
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
        center.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        watcher = ConfigDirectoryWatcher(configURL: configURL) { [weak self] config in
            DispatchQueue.main.async {
                guard let self, config != self.config else { return }
                let needsRebuild = config.builtInLayout != self.config.builtInLayout || config.externalLayout != self.config.externalLayout || config.displayLayouts != self.config.displayLayouts || config.hideInScreenCapture != self.config.hideInScreenCapture
                self.config = config
                if needsRebuild { self.rebuildDisplays() } else { self.reschedule() }
            }
        }
        watcher?.start()
        rebuildDisplays()
        if let duration = options.duration { DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.quit() } }
    }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.cancel(); timer = nil; watcher?.stop()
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
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            return (source as String) == kIOPSBatteryPowerValue
        }
        return state.isOnBattery
    }
    func updatePower() {
        state.isOnBattery = readIsOnBattery()
        reschedule()
    }
    @objc func sleeping() { state.isSleeping = true; reschedule() }
    @objc func waking() { state.isSleeping = false; reschedule() }
    @objc func locked() { state.isScreenLocked = true; reschedule() }
    @objc func unlocked() { state.isScreenLocked = false; reschedule() }
    @objc func powerModeChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            self.reschedule()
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
        reschedule()
        if !state.allSurfacesOccluded, let frame = lastFrame, let controller = controllers.first(where: { $0.window === window && !$0.isOccluded }) { record(controller.render(frame: frame, force: true), for: controller) }
    }
    func rebuildDisplays() {
        controllers.forEach { $0.teardown() }; controllers.removeAll()
        if !state.isHidden {
            for screen in NSScreen.screens {
                guard let identity = DisplayIdentity(screen: screen) else { continue }
                let layout = layoutOverride ?? config.resolveLayout(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
                if let controller = DisplaySurfaceController(screen: screen, layout: layout, hideInScreenCapture: config.hideInScreenCapture) { controllers.append(controller) }
            }
        }
        state.hasActiveDisplays = !controllers.isEmpty
        state.allSurfacesOccluded = !controllers.isEmpty && controllers.allSatisfy(\.isOccluded)
        if let frame = lastFrame { for controller in controllers { record(controller.render(frame: frame, force: true), for: controller) } }
        reschedule()
    }
    func reschedule() {
        let next = PowerPolicy.decide(state: state, config: config)
        guard next != decision else { return }
        decision = next; generation += 1
        timer?.cancel(); timer = nil
        guard case let .active(interval, leeway) = next else { return }
        let generation = generation
        let timer = DispatchSource.makeTimerSource(queue: tickQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(interval), leeway: .milliseconds(leeway))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let snapshot = self.engine.sample(at: DarwinSystemProbe.monotonicContinuousNanoseconds())
            let frame = RenderFrame(snapshot: snapshot, cpuHistory: self.engine.cpuHistory.orderedElements(), memoryHistory: self.engine.memoryHistory.orderedElements(), netRxHistory: self.engine.netRxHistory.orderedElements(), netTxHistory: self.engine.netTxHistory.orderedElements())
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                self.lastFrame = frame; self.ticks += 1
                for controller in self.controllers where !controller.isOccluded { self.record(controller.render(frame: frame), for: controller) }
            }
        }
        self.timer = timer; timer.resume()
    }
    func record(_ duration: Double?, for controller: DisplaySurfaceController) {
        guard let duration else { skipped += 1; return }
        renderedDisplayIDs.insert(controller.identity.displayID)
        blits += 1; if renderTimes.count < 10_000 { renderTimes.append(duration) }
    }
    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        add(state.isHidden ? "Show Underlay" : "Hide Underlay", #selector(toggleHidden))
        let status: String
        if case let .paused(reason) = PowerPolicy.decide(state: state, config: config) { status = reason.label }
        else if let q = lastFrame?.snapshot.quantized { status = "CPU \(q.cpuPercent)% · MEM \(q.memoryPercent)%" }
        else { status = "Waiting for telemetry" }
        add(status, nil)
        let impact = selfImpact(sinceLaunch: false)
        add(String(format: "Self: %.1f MiB · %.1f%% CPU", impact.0, impact.1), nil)
        menu.addItem(.separator())
        for screen in NSScreen.screens {
            guard let identity = DisplayIdentity(screen: screen) else { continue }
            let item = NSMenuItem(title: identity.name, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: identity.name)
            let selected = layoutOverride ?? config.resolveLayout(displayUUID: identity.uuid, isBuiltIn: identity.isBuiltIn)
            for layout in DisplayLayout.allCases {
                let option = NSMenuItem(title: layout.label, action: #selector(selectLayout(_:)), keyEquivalent: "")
                option.target = self; option.representedObject = [identity.uuid ?? "", identity.isBuiltIn ? "1" : "0", layout.rawValue]; option.state = selected == layout ? .on : .off
                submenu.addItem(option)
            }
            item.submenu = submenu; menu.addItem(item)
        }
        menu.addItem(.separator())
        add("Pause on Low Power Mode", #selector(toggleLowPower), checked: config.pauseOnLowPower)
        add("Exclude from Screen Capture (Best Effort)", #selector(toggleCapture), checked: config.hideInScreenCapture, toolTip: "Uses NSWindow.sharingType = .none (best effort on macOS). Use Hide Underlay to completely remove desktop surfaces.")
        add("Open Config File…", #selector(openConfig))
        menu.addItem(.separator()); add("Quit Underlay", #selector(quit), key: "q")
    }
    func add(_ title: String, _ action: Selector?, checked: Bool = false, key: String = "", toolTip: String? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; item.isEnabled = action != nil; item.state = checked ? .on : .off; item.toolTip = toolTip; menu.addItem(item)
    }
    func save() { do { try config.saveAtomically(to: configURL) } catch { NSLog("Cannot save Underlay config: %@", error.localizedDescription) } }
    @objc func selectLayout(_ sender: NSMenuItem) {
        guard let values = sender.representedObject as? [String], values.count == 3, let layout = DisplayLayout(rawValue: values[2]) else { return }
        layoutOverride = nil
        if !values[0].isEmpty { config.setLayout(layout, forDisplayUUID: values[0]) }
        else if values[1] == "1" { config.builtInLayout = layout } else { config.externalLayout = layout }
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
    @objc func quit() {
        timer?.cancel(); timer = nil; generation += 1
        if options.json {
            let impact = selfImpact(sinceLaunch: true), sorted = renderTimes.sorted()
            let quantized: Any = lastFrame.flatMap { try? JSONEncoder().encode($0.snapshot.quantized) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
            let summary: [String: Any] = ["physFootprintMB": impact.0, "avgCpuPct": impact.1, "configuredDisplays": controllers.count, "displaysRendered": renderedDisplayIDs.count, "ticks": ticks, "blits": blits, "skippedUnchanged": skipped, "avgRenderUs": sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count), "p95RenderUs": sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], "lastQuantized": quantized]
            if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) { print(text); fflush(stdout) }
        }
        NSApp.terminate(nil)
    }
}
