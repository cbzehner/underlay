import AppKit
import Carbon.HIToolbox
import Darwin
import Foundation
import QuartzCore

private enum PeekMode: String {
    case bounded
    case reparent
}

private struct SpikeConfig {
    var mode: PeekMode = .bounded
    var cycles: Int = 20
    var interactiveSeconds: Double? = nil
    var json: Bool = false

    static func parse(_ args: [String]) -> SpikeConfig {
        var cfg = SpikeConfig()
        var i = 1
        while i < args.count {
            let a = args[i]; i += 1
            switch a {
            case "--json": cfg.json = true
            case "--mode":
                guard i < args.count, let m = PeekMode(rawValue: args[i]) else {
                    fputs("Invalid --mode (bounded|reparent)\n", stderr); exit(2)
                }
                cfg.mode = m; i += 1
            case "--cycles":
                guard i < args.count, let n = Int(args[i]), n >= 0 else {
                    fputs("Invalid --cycles\n", stderr); exit(2)
                }
                cfg.cycles = n; i += 1
            case "--interactive-s":
                guard i < args.count, let d = Double(args[i]), d > 0 else {
                    fputs("Invalid --interactive-s\n", stderr); exit(2)
                }
                cfg.interactiveSeconds = d; i += 1
            case "--help":
                print("Usage: PeekSpike [--mode bounded|reparent] [--cycles N] [--interactive-s SEC] [--json]")
                exit(0)
            default:
                fputs("Unknown option: \(a)\n", stderr); exit(2)
            }
        }
        return cfg
    }
}

private func physFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576.0 : 0.0
}

private func makeDemoLayer(size: CGSize) -> CALayer {
    let root = CALayer()
    root.frame = CGRect(origin: .zero, size: size)
    root.isOpaque = false
    root.allowsGroupOpacity = false
    root.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "sublayers": NSNull()]

    let bg = CALayer()
    bg.frame = CGRect(origin: .zero, size: size)
    bg.backgroundColor = CGColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 0.88)
    bg.borderColor = CGColor(red: 0.29, green: 0.87, blue: 0.50, alpha: 0.72)
    bg.borderWidth = 1.0
    bg.cornerRadius = 8
    root.addSublayer(bg)

    // 4 mock panel cards with solid backing-free layers (matching Underlay's architecture).
    let pad: CGFloat = 14
    let cols = 2, rows = 2
    let cardW = (size.width - pad * CGFloat(cols + 1)) / CGFloat(cols)
    let cardH = (size.height - pad * CGFloat(rows + 1)) / CGFloat(rows)
    for r in 0..<rows {
        for c in 0..<cols {
            let card = CALayer()
            card.frame = CGRect(
                x: pad + CGFloat(c) * (cardW + pad),
                y: pad + CGFloat(r) * (cardH + pad),
                width: max(8, cardW),
                height: max(8, cardH)
            )
            card.backgroundColor = CGColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 0.92)
            card.borderColor = CGColor(red: 1, green: 1, blue: 1, alpha: 0.14)
            card.borderWidth = 1
            card.cornerRadius = 6
            root.addSublayer(card)
        }
    }
    return root
}

private final class PeekPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PeekSpikeController: NSObject, NSApplicationDelegate {
    let config: SpikeConfig
    var desktopWindow: NSWindow?
    var desktopHostLayer: CALayer?
    var desktopRootLayer: CALayer?
    var peekPanel: PeekPanel?
    var hotKeyRef: EventHotKeyRef?
    var eventHandlerRef: EventHandlerRef?
    var hotKeyRegistered = false
    var hotKeyPressCount = 0
    var hotKeyReleaseCount = 0

    init(config: SpikeConfig) {
        self.config = config
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            fputs("No display available\n", stderr)
            NSApp.terminate(nil)
            return
        }

        // Register Carbon RegisterEventHotKey (Option+Shift+Space) — zero TCC.
        registerCarbonHotKey()

        // Create a desktop-level window (same level as Underlay's live surface).
        let vis = screen.visibleFrame
        let dWin = NSWindow(
            contentRect: vis,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        dWin.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        dWin.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        dWin.isOpaque = false
        dWin.backgroundColor = .clear
        dWin.hasShadow = false
        dWin.ignoresMouseEvents = true
        let dView = NSView(frame: CGRect(origin: .zero, size: vis.size))
        let dHost = CALayer()
        dHost.frame = CGRect(origin: .zero, size: vis.size)
        dHost.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        let dRoot = makeDemoLayer(size: vis.size)
        dHost.addSublayer(dRoot)
        dView.layer = dHost
        dView.wantsLayer = true
        dWin.contentView = dView
        dWin.orderFront(nil)
        desktopWindow = dWin
        desktopHostLayer = dHost
        desktopRootLayer = dRoot

        // Create reusable non-activating floating NSPanel configured to join fullscreen Spaces.
        let panelFrame: CGRect
        switch config.mode {
        case .bounded:
            let w: CGFloat = min(760, vis.width - 48)
            let h: CGFloat = min(440, vis.height - 48)
            panelFrame = CGRect(
                x: vis.midX - w * 0.5,
                y: vis.midY - h * 0.5,
                width: w,
                height: h
            )
        case .reparent:
            panelFrame = vis
        }

        let panel = PeekPanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = (config.mode == .bounded)
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        let pView = NSView(frame: CGRect(origin: .zero, size: panelFrame.size))
        let pHost = CALayer()
        pHost.frame = CGRect(origin: .zero, size: panelFrame.size)
        pHost.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        if config.mode == .bounded {
            pHost.addSublayer(makeDemoLayer(size: panelFrame.size))
        }
        pView.layer = pHost
        pView.wantsLayer = true
        panel.contentView = pView
        peekPanel = panel

        if let sec = config.interactiveSeconds {
            fputs("PeekSpike interactive (\(config.mode.rawValue)): hold Option+Shift+Space to peek for \(sec)s...\n", stderr)
            DispatchQueue.main.asyncAfter(deadline: .now() + sec) { [weak self] in
                self?.finishAndPrint(metrics: nil)
            }
            return
        }

        // Let initial desktop window settle briefly, then run automated show/dismiss cycles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.runAutomatedBenchmark()
        }
    }

    private func registerCarbonHotKey() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                let ctrl = Unmanaged<PeekSpikeController>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(event)
                if kind == UInt32(kEventHotKeyPressed) {
                    ctrl.hotKeyPressCount += 1
                    ctrl.showPeek()
                } else if kind == UInt32(kEventHotKeyReleased) {
                    ctrl.hotKeyReleaseCount += 1
                    ctrl.hidePeek()
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            selfPtr,
            &eventHandlerRef
        )
        guard handlerStatus == noErr else { return }

        // Option + Shift + Space (keyCode 49) — unlikely to collide with Spotlight/apps during spike.
        let hotKeyID = EventHotKeyID(signature: OSType(0x554E444C), id: 1) // 'UNDL'
        let regStatus = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        hotKeyRegistered = (regStatus == noErr)
    }

    private func showPeek() {
        guard let panel = peekPanel else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if config.mode == .reparent, let root = desktopRootLayer, let host = panel.contentView?.layer {
            root.removeFromSuperlayer()
            host.addSublayer(root)
        }
        panel.orderFrontRegardless()
        CATransaction.commit()
    }

    private func hidePeek() {
        guard let panel = peekPanel else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.orderOut(nil)
        if config.mode == .reparent, let root = desktopRootLayer, let dHost = desktopHostLayer {
            root.removeFromSuperlayer()
            dHost.addSublayer(root)
        }
        CATransaction.commit()
    }

    private func runAutomatedBenchmark() {
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let baselineMB = physFootprintMB()
        var peakMB = baselineMB
        var showTimesUs: [Double] = []
        var dismissTimesUs: [Double] = []
        var focusPreserved = true

        let total = config.cycles
        var idx = 0

        func stepShow() {
            if idx >= total {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self else { return }
                    let postMB = physFootprintMB()
                    showTimesUs.sort()
                    dismissTimesUs.sort()
                    let avgShow = showTimesUs.isEmpty ? 0 : showTimesUs.reduce(0, +) / Double(showTimesUs.count)
                    let p95Show = showTimesUs.isEmpty ? 0 : showTimesUs[min(showTimesUs.count - 1, Int(Double(showTimesUs.count) * 0.95))]
                    let avgDismiss = dismissTimesUs.isEmpty ? 0 : dismissTimesUs.reduce(0, +) / Double(dismissTimesUs.count)
                    let metrics: [String: Any] = [
                        "mode": self.config.mode.rawValue,
                        "cycles": total,
                        "hotKeyRegistered": self.hotKeyRegistered,
                        "focusPreserved": focusPreserved,
                        "baselineFootprintMB": baselineMB,
                        "peakFootprintMB": peakMB,
                        "postDismissFootprintMB": postMB,
                        "retainedDeltaMB": postMB - baselineMB,
                        "avgShowUs": avgShow,
                        "p95ShowUs": p95Show,
                        "avgDismissUs": avgDismiss,
                    ]
                    self.finishAndPrint(metrics: metrics)
                }
                return
            }

            let t0 = DispatchTime.now().uptimeNanoseconds
            showPeek()
            let t1 = DispatchTime.now().uptimeNanoseconds
            showTimesUs.append(Double(t1 &- t0) / 1000.0)
            peakMB = max(peakMB, physFootprintMB())
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != frontBefore {
                focusPreserved = false
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                let d0 = DispatchTime.now().uptimeNanoseconds
                self.hidePeek()
                let d1 = DispatchTime.now().uptimeNanoseconds
                dismissTimesUs.append(Double(d1 &- d0) / 1000.0)
                idx += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                    stepShow()
                }
            }
        }

        stepShow()
    }

    private func finishAndPrint(metrics: [String: Any]?) {
        if let hk = hotKeyRef { UnregisterEventHotKey(hk); hotKeyRef = nil }
        if let eh = eventHandlerRef { RemoveEventHandler(eh); eventHandlerRef = nil }
        hidePeek()
        desktopWindow?.orderOut(nil)

        if let metrics {
            if config.json {
                if let data = try? JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
            } else {
                print(String(
                    format: "PeekSpike [%@] hotkey=%@ focusPreserved=%@ baseline=%.2f MiB peak=%.2f MiB post=%.2f MiB (delta=%+.2f MiB) show_avg=%.1fµs show_p95=%.1fµs dismiss_avg=%.1fµs",
                    config.mode.rawValue,
                    (metrics["hotKeyRegistered"] as? Bool == true) ? "ok" : "fail",
                    (metrics["focusPreserved"] as? Bool == true) ? "yes" : "no",
                    metrics["baselineFootprintMB"] as? Double ?? 0,
                    metrics["peakFootprintMB"] as? Double ?? 0,
                    metrics["postDismissFootprintMB"] as? Double ?? 0,
                    metrics["retainedDeltaMB"] as? Double ?? 0,
                    metrics["avgShowUs"] as? Double ?? 0,
                    metrics["p95ShowUs"] as? Double ?? 0,
                    metrics["avgDismissUs"] as? Double ?? 0
                ))
            }
        } else {
            print("Interactive ended: presses=\(hotKeyPressCount) releases=\(hotKeyReleaseCount)")
        }
        fflush(stdout)
        NSApp.terminate(nil)
    }
}

private let cfg = SpikeConfig.parse(CommandLine.arguments)
private let app = NSApplication.shared
app.setActivationPolicy(.accessory)
private let controller = PeekSpikeController(config: cfg)
app.delegate = controller
app.run()
