import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import TelemetryCore
import UnderlayRuntime

// MARK: - Non-Activating Reusable Floating Panel

private final class PeekPanel: NSPanel {
    var allowsKeyFocus = false
    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

// MARK: - Interactive Content View (Pure AppKit, Zero SwiftUI)

private final class PeekContentView: NSView {
    var onMouseMoved: ((CGPoint) -> Void)?
    var onMouseDown: ((CGPoint, Int) -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?

    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onMouseMoved?(pt)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onMouseDown?(pt, event.clickCount)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true {
            super.keyDown(with: event)
        }
    }
}

/// The menu captures the exact subject and a read-only fallback at the same instant.
/// Opening Peek never changes the display's saved view.
struct PeekInspection {
    enum Destination {
        case activity
        case agent(CodingAgentRow)
        case process(ProcessKey)
        case panel(String)
        case detail
    }

    let event: JournalEvent
    let destination: Destination

    init(event: JournalEvent) {
        self.event = event
        destination = .activity
    }

    init(signal: AttentionSignal, frame: TelemetryFrame?, metric: MetricID?, process: ProcessKey? = nil) {
        var title = signal.title
        var detail = signal.detail
        if let process {
            destination = .process(process)
        } else if signal.sourceKey == "sys:agents" || metric == .procAgentState {
            let row = frame?.snapshot.codingAgents?.agents
                .filter { [.approval, .error, .stalled, .input].contains($0.state) }
                .max { $0.state.severity < $1.state.severity }
            if let row {
                destination = .agent(row)
                let name = row.agent.displayName.capitalized
                switch row.state {
                case .approval: title = "\(name) needs approval"
                case .error: title = "\(name) reported an error"
                case .stalled: title = "\(name) stalled"
                case .input: title = "\(name) needs input"
                default: break
                }
                if !row.worktree.isEmpty && row.worktree != "--" { title += " · \(row.worktree)" }
                let context = [row.hookToolName, row.hookSummary].compactMap { $0 }.joined(separator: " · ")
                if !context.isEmpty { detail = context }
            } else {
                destination = .detail
            }
        } else if let panelID = signal.panelID {
            destination = .panel(panelID)
        } else {
            destination = .detail
        }
        event = JournalEvent(
            id: 0, monotonicNs: frame?.snapshot.monotonicNs ?? 0,
            wallUnixSeconds: frame?.snapshot.wallUnixSeconds ?? Date().timeIntervalSince1970,
            kind: .attentionEntered, level: signal.level, sourceKey: signal.sourceKey,
            summary: title, detail: detail, bookmark: frame.map(JournalSnapshotBookmark.from)
        )
    }

    func awaitsSample(in frame: TelemetryFrame?, groups: MetricGroup) -> Bool {
        let freshness: SampleFreshness?
        switch destination {
        case .agent where groups.contains(.codingAgents):
            freshness = frame?.snapshot.codingAgents?.status.freshness
        case .process where groups.contains(.processes):
            freshness = frame?.snapshot.processes?.status.freshness
        default:
            return false
        }
        return freshness == nil || freshness == .baseline
    }

    func target(in map: PeekHitMap, frame: TelemetryFrame?, evaluated: EvaluatedRules) -> PeekTarget? {
        switch destination {
        case .agent(let row):
            return map.target(for: row, in: frame?.snapshot.codingAgents)
        case .process(let key):
            guard frame?.snapshot.processes?.status.freshness == .live else { return nil }
            return map.targets.first { target in
                target.actions.contains { action in
                    if case .ignoreRunaway(let subject, _) = action { return subject == key }
                    return false
                }
            }
        case .panel(let panel):
            guard evaluated.provenance.contains(where: { $0.sourceKey == event.sourceKey }) else { return nil }
            return map.targets.first { $0.kind == .panel && $0.panelID == panel }
        case .activity, .detail:
            return nil
        }
    }
}

// MARK: - HUD Peek Controller

/// Reusable zero-TCC floating HUD Peek overlay with hold-to-glance, tap-to-latch,
/// pure `PeekHitMap` focus/hover navigation, closed zero-TCC action pills,
/// and `EventJournal` Peek Rewind.
final class PeekHUDController: NSObject, NSWindowDelegate {
    private static let headerHeight: CGFloat = 34
    private static let footerHeight: CGFloat = 56
    private static let outerPad: CGFloat = 12

    private struct ActionPillHit {
        let rect: CGRect // in panel content view coordinates (bottom-left origin)
        let action: PeekAction
        let index: Int
    }

    private struct HeaderButtonHit {
        enum Kind { case rewindBack, live, rewindForward, close }
        let rect: CGRect // in panel content view coordinates (bottom-left origin)
        let kind: Kind
    }

    private struct CanvasKey: Equatable {
        let displayID: CGDirectDisplayID
        let width: Int
        let height: Int
        let scale: CGFloat
        let packID: String
        let mode: PackMode
        let themeStyle: ThemeStyle
        let hiddenPanels: Set<String>
    }

    private var panel: PeekPanel?
    private var contentView: PeekContentView?
    private var hostLayer: CALayer?
    private var backdropLayer: CALayer?
    private var canvasContainerLayer: CALayer?
    private var hoverRingLayer: CALayer?
    private var selectionRingLayer: CALayer?
    private var headerSlot: SurfaceSlot?
    private var footerSlot: SurfaceSlot?
    private var rewindDimLayer: CALayer?
    private var rewindCardSlot: SurfaceSlot?
    private var debugOverlaySlot: SurfaceSlot?
    private var debugOverlayFallbackLayers: [CALayer] = []
    private var showLayoutDebug = false

    private var surfaceController: DisplaySurfaceController?
    private var canvasKey: CanvasKey?
    private var presentingDisplayID: CGDirectDisplayID?
    private var canvasOrigin: CGPoint = .zero
    private var canvasSize: CGSize = .zero
    private var canvasBackingScale: CGFloat = 2.0

    private var gesture = PeekGestureStateMachine()
    private var hitMap = PeekHitMap()
    private(set) var selectedTargetID: String?
    private var hoveredTargetID: String?
    private(set) var rewindCursor: PeekRewindCursor = .live
    private var inspectedAlert: PeekInspection?

    private var actionHits: [ActionPillHit] = []
    private var headerHits: [HeaderButtonHit] = []
    private var toastMessage: String?
    private var toastClearWork: DispatchWorkItem?

    private var lastFrame: TelemetryFrame?
    private var lastEvaluated: EvaluatedRules = EvaluatedRules()
    private var lastJournalEvents: [JournalEvent] = []
    private var lastQuietMode: Bool = false
    private var activeThemeStyle: ThemeStyle = PackTheme.default.style
    private var activePackName: String = "Workstation"
    private var suppressResignDismiss = false

    var hideInScreenCapture: Bool = false {
        didSet { panel?.sharingType = hideInScreenCapture ? .none : .readOnly }
    }

    var isVisible: Bool { gesture.mode != .closed }
    var presentationMode: PeekPresentationMode { gesture.mode }
    var requiredGroups: MetricGroup { surfaceController?.requiredGroups ?? [] }
    var activePack: CompiledPack? { surfaceController?.pack }

    /// Total owned IOSurface raster bytes retained by the HUD panel (embedded canvas + chrome slots).
    var retainedRasterBytes: Int {
        let canvasBytes = surfaceController?.plan.resources.ownedRasterBytes ?? 0
        let chromeBytes = (headerSlot?.retainedRasterBytes ?? 0)
            + (footerSlot?.retainedRasterBytes ?? 0)
            + (rewindCardSlot?.retainedRasterBytes ?? 0)
            + (debugOverlaySlot?.retainedRasterBytes ?? 0)
        return canvasBytes + chromeBytes
    }

    /// Called when Peek opens or closes (`isVisible`).
    var onVisibilityChanged: ((Bool) -> Void)?
    /// Called whenever Peek's embedded canvas is created or invalidated so sampling capabilities stay in sync.
    var onCanvasChanged: (() -> Void)?
    /// Called to execute a closed zero-TCC action. Returns a brief status toast string (or nil).
    var onExecuteAction: ((PeekAction) -> String?)?
    /// Resolves which compiled pack, preferred mode, and themed fallback pack to render for a given screen.
    var resolvePackForScreen: ((NSScreen) -> (CompiledPack, PackMode, CompiledPack))?
    /// Returns the aggregate resource estimate currently used by desktop surfaces.
    var aggregateDesktopBudget: (() -> ResourceEstimate)?

    // MARK: - Gesture Entry Points

    func handleHotkeyDown(nowNs: UInt64 = DarwinSystemProbe.monotonicContinuousNanoseconds()) {
        let effect = gesture.keyDown(nowNs: nowNs)
        applyGestureEffect(effect)
    }

    func handleHotkeyUp(nowNs: UInt64 = DarwinSystemProbe.monotonicContinuousNanoseconds()) {
        let effect = gesture.keyUp(nowNs: nowNs)
        applyGestureEffect(effect)
    }

    func toggleLatched() {
        let effect = gesture.toggleLatched()
        applyGestureEffect(effect)
    }

    func inspect(_ selection: PeekInspection) {
        if gesture.mode != .latched { toggleLatched() }
        guard isVisible else { return }
        toastMessage = nil
        hoveredTargetID = nil
        showLayoutDebug = false
        if case .activity = selection.destination {
            let event = selection.event
            let cursor = PeekRewindCursor.event(id: event.id)
            showActivity(cursor.selectedEvent(in: lastJournalEvents) != nil ? cursor : .snapshot(event))
        } else {
            rewindCursor = .live
            inspectedAlert = selection
            renderCurrentState(forceCanvas: false)
        }
    }

    private func showActivity(_ cursor: PeekRewindCursor) {
        inspectedAlert = nil
        rewindCursor = cursor
        toastMessage = nil
        updateSelectionLayers()
        drawLayoutDebugOverlay()
        drawRewindOverlay()
        drawHeaderAndFooter()
    }

    func dismiss() {
        let effect = gesture.dismiss()
        applyGestureEffect(effect)
    }

    /// Dismisses Peek cleanly before presenting a modal confirmation alert (`NSAlert`)
    /// so the floating panel does not obscure the dialog.
    func dismissForModalAction() {
        suppressResignDismiss = true
        dismiss()
        suppressResignDismiss = false
    }

    func invalidateCanvas() {
        surfaceController?.teardown()
        surfaceController = nil
        canvasKey = nil
        if isVisible, let screen = activePresentingScreen() {
            ensurePanelAndCanvas(on: screen)
            renderCurrentState(forceCanvas: true)
        } else {
            onCanvasChanged?()
        }
    }

    func update(
        frame: TelemetryFrame?,
        evaluated: EvaluatedRules,
        journalEvents: [JournalEvent],
        quietMode: Bool
    ) {
        self.lastFrame = frame
        self.lastEvaluated = evaluated
        if case .event = rewindCursor, rewindCursor.selectedEvent(in: journalEvents) == nil,
           let prior = rewindCursor.selectedEvent(in: lastJournalEvents), !journalEvents.isEmpty {
            rewindCursor = .snapshot(prior)
        }
        self.lastJournalEvents = journalEvents
        self.lastQuietMode = quietMode
        self.rewindCursor = self.rewindCursor.reconciled(with: journalEvents)
        guard isVisible else { return }
        if let frame, let surfaceController {
            let nextHidden = frame.hiddenPanels(
                for: surfaceController.pack,
                among: surfaceController.plan.collapsiblePanelIDs,
                preserving: surfaceController.hiddenPanels
            )
            if nextHidden != surfaceController.hiddenPanels, let screen = activePresentingScreen() {
                ensurePanelAndCanvas(on: screen)
                renderCurrentState(forceCanvas: true)
                return
            }
        }
        renderCurrentState(forceCanvas: false)
    }

    func teardown() {
        toastClearWork?.cancel()
        toastClearWork = nil
        _ = gesture.dismiss()
        panel?.orderOut(nil)
        surfaceController?.teardown()
        surfaceController = nil
        headerSlot = nil
        footerSlot = nil
        rewindCardSlot = nil
        clearLayoutDebugOverlay()
        showLayoutDebug = false
        panel = nil
        contentView = nil
        hostLayer = nil
        canvasKey = nil
        presentingDisplayID = nil
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard !suppressResignDismiss, gesture.mode == .latched else { return }
        dismiss()
    }

    // MARK: - Gesture Application

    private func applyGestureEffect(_ effect: PeekGestureEffect) {
        switch effect {
        case .none:
            return
        case .showGlancing:
            present(latched: false)
        case .latchInteractive:
            if panel?.isVisible == true {
                transitionToLatched()
            } else {
                present(latched: true)
            }
        case .dismiss:
            hidePanel()
        }
    }

    private func present(latched: Bool) {
        guard let screen = screenUnderCursor() else {
            _ = gesture.dismiss()
            return
        }
        presentingDisplayID = DisplayIdentity(screen: screen)?.displayID
        let wasVisible = panel?.isVisible ?? false
        rewindCursor = .live
        toastMessage = nil
        toastClearWork?.cancel()
        ensurePanelAndCanvas(on: screen)
        guard let panel else {
            _ = gesture.dismiss()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.allowsKeyFocus = latched
        panel.ignoresMouseEvents = !latched
        panel.orderFrontRegardless()
        CATransaction.commit()

        if latched {
            panel.makeKey()
            if let contentView { panel.makeFirstResponder(contentView) }
        }

        renderCurrentState(forceCanvas: true)
        if !wasVisible {
            onVisibilityChanged?(true)
        }
    }

    private func transitionToLatched() {
        guard let panel else { return }
        panel.allowsKeyFocus = true
        panel.ignoresMouseEvents = false
        panel.makeKey()
        if let contentView { panel.makeFirstResponder(contentView) }
        drawHeaderAndFooter()
    }

    private func hidePanel() {
        toastClearWork?.cancel()
        toastClearWork = nil
        toastMessage = nil
        hoveredTargetID = nil
        inspectedAlert = nil
        selectedTargetID = nil
        rewindCursor = .live
        presentingDisplayID = nil
        showLayoutDebug = false
        clearLayoutDebugOverlay()
        let wasVisible = panel?.isVisible ?? false
        if let panel {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.allowsKeyFocus = false
            panel.ignoresMouseEvents = true
            panel.orderOut(nil)
            CATransaction.commit()
        }
        if wasVisible {
            onVisibilityChanged?(false)
        }
    }

    // MARK: - Panel & Canvas Provisioning (Lazy, Single Reusable Panel)

    private func screenUnderCursor() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Keeps an already-open HUD pinned to its presenting monitor during in-place
    /// updates or layout invalidations even if the pointer moves to another display.
    private func activePresentingScreen() -> NSScreen? {
        if let targetID = presentingDisplayID,
           let matched = NSScreen.screens.first(where: { DisplayIdentity(screen: $0)?.displayID == targetID }) {
            return matched
        }
        return screenUnderCursor()
    }

    private func ensurePanelAndCanvas(on screen: NSScreen) {
        let vis = screen.visibleFrame
        let hudW = min(1040, max(540, (vis.width - 72).rounded(.down)))
        let hudH = min(640, max(380, (vis.height - 96).rounded(.down)))
        let panelFrame = CGRect(
            x: (vis.midX - hudW * 0.5).rounded(),
            y: (vis.midY - hudH * 0.5).rounded(),
            width: hudW,
            height: hudH
        )

        let scale = screen.backingScaleFactor
        let (pack, preferredMode, themedFallbackPack): (CompiledPack, PackMode, CompiledPack)
        if let resolved = resolvePackForScreen?(screen) {
            (pack, preferredMode, themedFallbackPack) = resolved
        } else {
            let fallbackPack = (try? PackCompiler.compileTarget("builtin:\(BuiltInPacks.defaultID)", theme: .default))
                ?? PackStore(packsDirectory: FileManager.default.temporaryDirectory, sentinelDirectory: FileManager.default.temporaryDirectory).fallbackPack
            (pack, preferredMode, themedFallbackPack) = (fallbackPack, .compact, fallbackPack)
        }
        activeThemeStyle = pack.themeStyle
        activePackName = pack.name

        let canvasAvailW = max(320, hudW - Self.outerPad * 2)
        let canvasAvailH = max(220, hudH - Self.headerHeight - Self.footerHeight - Self.outerPad * 2)
        let displayID = DisplayIdentity(screen: screen)?.displayID ?? 0
        canvasBackingScale = scale

        if panel == nil {
            let p = PeekPanel(
                contentRect: panelFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            p.animationBehavior = .none // Critical: <1.2ms show/dismiss and zero fade-out RSS leak.
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.sharingType = hideInScreenCapture ? .none : .readOnly
            p.delegate = self

            let cv = PeekContentView(frame: CGRect(origin: .zero, size: panelFrame.size))
            let root = CALayer()
            root.frame = CGRect(origin: .zero, size: panelFrame.size)
            root.isOpaque = false
            root.allowsGroupOpacity = false
            root.actions = Self.noActions
            cv.layer = root
            cv.wantsLayer = true
            cv.layerContentsRedrawPolicy = .never
            p.contentView = cv

            cv.onMouseMoved = { [weak self] pt in self?.handleMouseMoved(pt) }
            cv.onMouseDown = { [weak self] pt, clicks in self?.handleMouseDown(pt, clickCount: clicks) }
            cv.onKeyDown = { [weak self] ev in self?.handleKeyDown(ev) ?? false }

            self.panel = p
            self.contentView = cv
            self.hostLayer = root
        }

        guard let panel, let contentView, let hostLayer else { return }
        if panel.frame != panelFrame {
            panel.setFrame(panelFrame, display: false)
            contentView.frame = CGRect(origin: .zero, size: panelFrame.size)
        }

        let desktopUsed = aggregateDesktopBudget?() ?? ResourceEstimate()
        // Account for Peek's double-buffered header, footer, and rewind inspector slots in the aggregate budget.
        let hudChromeEstimate = Self.estimateChromeResources(hudW: hudW, canvasAvailW: canvasAvailW, canvasAvailH: canvasAvailH, scale: scale)
        let budgetBaseline = desktopUsed.adding(hudChromeEstimate)

        let priorHidden = surfaceController?.hiddenPanels ?? []
        let resolvedHidden = lastFrame?.hiddenPanels(for: pack, preserving: priorHidden) ?? priorHidden
        let desiredMode: PackMode = (preferredMode == .full && canvasAvailW >= 880 && canvasAvailH >= 460) ? .full : .compact
        let targetKey = CanvasKey(
            displayID: displayID,
            width: Int(hudW),
            height: Int(hudH),
            scale: scale,
            packID: pack.id,
            mode: desiredMode,
            themeStyle: pack.themeStyle,
            hiddenPanels: resolvedHidden
        )

        let chromeFitsBudget = !PackCompiler.exceedsAggregateBudget(budgetBaseline)
        if canvasKey == targetKey, let existing = surfaceController {
            let cachedFitsBudget = chromeFitsBudget
                && !PackCompiler.exceedsAggregateBudget(budgetBaseline.adding(existing.plan.resources))
                && headerSlot != nil
                && footerSlot != nil
            if cachedFitsBudget {
                return
            }
        }

        // Rebuild layer hierarchy for new theme/pack/size/hiddenPanels or changed desktop budget.
        surfaceController?.teardown()
        surfaceController = nil
        headerSlot = nil
        footerSlot = nil
        rewindCardSlot = nil
        clearLayoutDebugOverlay()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostLayer.frame = CGRect(origin: .zero, size: panelFrame.size)
        hostLayer.sublayers?.forEach { $0.removeFromSuperlayer() }

        let pal = pack.themeStyle.palette
        let accentCol = pal.ok
        let bg = CALayer()
        bg.frame = CGRect(origin: .zero, size: panelFrame.size)
        bg.backgroundColor = Self.cgColor(RGBA8(r: pal.bg.r, g: pal.bg.g, b: pal.bg.b, a: max(226, pal.bg.a)))
        bg.borderColor = Self.cgColor(RGBA8(r: accentCol.r, g: accentCol.g, b: accentCol.b, a: 190))
        bg.borderWidth = 1.25
        bg.cornerRadius = (pack.themeStyle.frameStyle == .lcarsElbow || pack.themeStyle.frameStyle == .terminalBox) ? 8 : 3
        bg.actions = Self.noActions
        hostLayer.addSublayer(bg)
        backdropLayer = bg

        // Resolve pack layout inside the HUD canvas bounds while strictly enforcing the aggregate raster budget.
        let visRect = PackRect(x: 0, y: 0, width: Double(canvasAvailW), height: Double(canvasAvailH))
        let dispSize = PackSize(width: Double(canvasAvailW), height: Double(canvasAvailH))
        func tryResolve(_ candidatePack: CompiledPack, mode candidateMode: PackMode) -> (CompiledPack, PackMode, ResolvedDisplayPlan, Set<String>)? {
            guard chromeFitsBudget else { return nil }
            let hidden = lastFrame?.hiddenPanels(for: candidatePack, preserving: priorHidden) ?? priorHidden
            guard let p = try? PackCompiler.resolveLayout(
                pack: candidatePack,
                mode: candidateMode,
                displaySize: dispSize,
                visibleRect: visRect,
                backingScale: Double(scale),
                hiddenPanels: hidden
            ), !p.panels.isEmpty else { return nil }
            guard !PackCompiler.exceedsAggregateBudget(budgetBaseline.adding(p.resources)) else {
                return nil
            }
            return (candidatePack, candidateMode, p, hidden)
        }

        var chosen = tryResolve(pack, mode: desiredMode)
        if chosen == nil && desiredMode == .full {
            chosen = tryResolve(pack, mode: .compact)
        }
        if chosen == nil {
            chosen = tryResolve(themedFallbackPack, mode: .compact)
        }

        let cContainer = CALayer()
        cContainer.frame = CGRect(
            x: Self.outerPad,
            y: Self.footerHeight + Self.outerPad * 0.5,
            width: canvasAvailW,
            height: canvasAvailH
        )
        cContainer.actions = Self.noActions
        hostLayer.addSublayer(cContainer)
        canvasContainerLayer = cContainer

        if let (resolvedPack, resolvedMode, plan, hidden) = chosen {
            let wb = plan.windowBounds
            let ox = max(0, ((canvasAvailW - CGFloat(wb.width)) * 0.5).rounded())
            let oy = max(0, ((canvasAvailH - CGFloat(wb.height)) * 0.5).rounded())
            canvasOrigin = CGPoint(x: cContainer.frame.minX + ox, y: cContainer.frame.minY + oy)
            canvasSize = CGSize(width: CGFloat(wb.width), height: CGFloat(wb.height))
            surfaceController = DisplaySurfaceController(
                embeddedIn: cContainer,
                origin: CGPoint(x: ox, y: oy),
                screen: screen,
                pack: resolvedPack,
                mode: resolvedMode,
                plan: plan,
                hiddenPanels: hidden
            )
        } else {
            canvasOrigin = cContainer.frame.origin
            canvasSize = cContainer.frame.size
        }

        // Zero-IOSurface CALayer focus & hover outlines mounted over canvas.
        let hoverLayer = CALayer()
        hoverLayer.isHidden = true
        hoverLayer.borderWidth = 1.0
        hoverLayer.cornerRadius = 3
        hoverLayer.backgroundColor = Self.cgColor(RGBA8(r: accentCol.r, g: accentCol.g, b: accentCol.b, a: 18))
        hoverLayer.borderColor = Self.cgColor(RGBA8(r: accentCol.r, g: accentCol.g, b: accentCol.b, a: 120))
        hoverLayer.actions = Self.noActions
        hostLayer.addSublayer(hoverLayer)
        hoverRingLayer = hoverLayer

        let selLayer = CALayer()
        selLayer.isHidden = true
        selLayer.borderWidth = 1.75
        selLayer.cornerRadius = 3
        selLayer.backgroundColor = Self.cgColor(RGBA8(r: accentCol.r, g: accentCol.g, b: accentCol.b, a: 28))
        selLayer.borderColor = Self.cgColor(RGBA8(r: accentCol.r, g: accentCol.g, b: accentCol.b, a: 235))
        selLayer.actions = Self.noActions
        hostLayer.addSublayer(selLayer)
        selectionRingLayer = selLayer

        // Rewind scrim + bookmark inspector card (hidden in LIVE mode).
        let rDim = CALayer()
        rDim.frame = cContainer.frame
        rDim.backgroundColor = CGColor(red: 0.02, green: 0.03, blue: 0.05, alpha: 0.78)
        rDim.cornerRadius = 6
        rDim.isHidden = true
        rDim.actions = Self.noActions
        hostLayer.addSublayer(rDim)
        rewindDimLayer = rDim

        if chromeFitsBudget {
            let cardW = min(640, canvasAvailW - 36)
            let cardH = min(250, canvasAvailH - 36)
            let cardFrame = CGRect(
                x: (cContainer.frame.midX - cardW * 0.5).rounded(),
                y: (cContainer.frame.midY - cardH * 0.5).rounded(),
                width: cardW,
                height: cardH
            )
            if let cardSlot = SurfaceSlot(
                frame: cardFrame,
                pixelWidth: max(1, Int((cardW * scale).rounded())),
                pixelHeight: max(1, Int((cardH * scale).rounded())),
                scale: scale
            ) {
                cardSlot.layer.isHidden = true
                hostLayer.addSublayer(cardSlot.layer)
                rewindCardSlot = cardSlot
            }

            // Top Header & Bottom Action/Provenance SurfaceSlots (tiny raster footprint).
            let hdrFrame = CGRect(x: Self.outerPad, y: hudH - Self.headerHeight - 4, width: hudW - Self.outerPad * 2, height: Self.headerHeight)
            if let hSlot = SurfaceSlot(
                frame: hdrFrame,
                pixelWidth: max(1, Int((hdrFrame.width * scale).rounded())),
                pixelHeight: max(1, Int((hdrFrame.height * scale).rounded())),
                scale: scale
            ) {
                hostLayer.addSublayer(hSlot.layer)
                headerSlot = hSlot
            }

            let ftrFrame = CGRect(x: Self.outerPad, y: 4, width: hudW - Self.outerPad * 2, height: Self.footerHeight)
            if let fSlot = SurfaceSlot(
                frame: ftrFrame,
                pixelWidth: max(1, Int((ftrFrame.width * scale).rounded())),
                pixelHeight: max(1, Int((ftrFrame.height * scale).rounded())),
                scale: scale
            ) {
                hostLayer.addSublayer(fSlot.layer)
                footerSlot = fSlot
            }
        }

        CATransaction.commit()
        canvasKey = targetKey
        onCanvasChanged?()
    }

    // MARK: - Rendering

    private func renderCurrentState(forceCanvas: Bool) {
        if let frame = lastFrame, let surfaceController {
            _ = surfaceController.render(
                frame: frame,
                evaluated: lastEvaluated,
                quietMode: lastQuietMode,
                force: forceCanvas
            )
            let bodyFont = surfaceController.pack.themeStyle.bodyFont
            hitMap = PeekHitMap.build(
                plan: surfaceController.plan,
                frame: frame,
                evaluated: lastEvaluated,
                backingScale: Double(canvasBackingScale),
                tableGlyphHeightsPx: { widget, slotScale in
                    let s = CGFloat(slotScale)
                    let bodyAtlas = GlyphAtlasCache.shared.atlas(size: CGFloat(widget.fontSize), scale: s, fontStyle: bodyFont)
                    let hdrAtlas = GlyphAtlasCache.shared.atlas(size: max(9.5, CGFloat(widget.fontSize) - 1.5), scale: s, fontStyle: bodyFont, bold: true)
                    return (hdrPx: hdrAtlas.cellH, bodyPx: bodyAtlas.cellH)
                }
            )
            if selectedTargetID == nil || hitMap.indexOf(targetID: selectedTargetID) == nil {
                if let defIdx = hitMap.defaultSelectionIndex() {
                    selectedTargetID = hitMap.targets[defIdx].id
                } else {
                    selectedTargetID = nil
                }
            }
        } else {
            hitMap = PeekHitMap()
            selectedTargetID = nil
        }

        if let alert = inspectedAlert {
            if let target = alert.target(in: hitMap, frame: lastFrame, evaluated: lastEvaluated) {
                rewindCursor = .live
                selectedTargetID = target.id
            } else {
                // Resuming a covered dashboard can take two samples. Keep showing
                // captured details until we can check the original subject once.
                if !alert.awaitsSample(in: lastFrame, groups: surfaceController?.requiredGroups ?? []) {
                    inspectedAlert = nil
                }
                selectedTargetID = nil
                rewindCursor = .snapshot(alert.event)
            }
        }
        updateSelectionLayers()
        drawLayoutDebugOverlay()
        drawRewindOverlay()
        drawHeaderAndFooter()
    }

    private func clearLayoutDebugOverlay() {
        debugOverlaySlot?.layer.removeFromSuperlayer()
        debugOverlaySlot = nil
        for layer in debugOverlayFallbackLayers {
            layer.removeFromSuperlayer()
        }
        debugOverlayFallbackLayers.removeAll()
    }

    private func drawLayoutDebugOverlay() {
        guard showLayoutDebug,
              rewindCursor.isLive,
              let surfaceController,
              let hostLayer,
              canvasSize.width > 0,
              canvasSize.height > 0 else {
            clearLayoutDebugOverlay()
            return
        }

        let plan = surfaceController.plan
        let wb = plan.windowBounds
        let pal = activeThemeStyle.palette
        let frame = CGRect(origin: canvasOrigin, size: canvasSize)
        // Use 1.5x max scale for the on-demand wireframe overlay so its raster footprint stays small.
        let overlayScale = min(canvasBackingScale, 1.5)
        let pw = max(1, Int((frame.width * overlayScale).rounded()))
        let ph = max(1, Int((frame.height * overlayScale).rounded()))
        let rowStride = (pw * 4 + 63) & ~63
        let neededBytes = rowStride * ph * 2
        let currentUsed = (aggregateDesktopBudget?() ?? ResourceEstimate())
            .adding(ResourceEstimate(expandedLayers: 0, ownedRasterBytes: retainedRasterBytes - (debugOverlaySlot?.retainedRasterBytes ?? 0)))
        let fitsBudget = !PackCompiler.exceedsAggregateBudget(currentUsed.adding(ResourceEstimate(expandedLayers: 1, ownedRasterBytes: neededBytes)))

        if fitsBudget {
            if !debugOverlayFallbackLayers.isEmpty {
                debugOverlayFallbackLayers.forEach { $0.removeFromSuperlayer() }
                debugOverlayFallbackLayers.removeAll()
            }
            if debugOverlaySlot == nil || debugOverlaySlot?.width != pw || debugOverlaySlot?.height != ph {
                debugOverlaySlot?.layer.removeFromSuperlayer()
                if let slot = SurfaceSlot(frame: frame, pixelWidth: pw, pixelHeight: ph, scale: overlayScale) {
                    if let rewindDimLayer {
                        hostLayer.insertSublayer(slot.layer, below: rewindDimLayer)
                    } else {
                        hostLayer.addSublayer(slot.layer)
                    }
                    debugOverlaySlot = slot
                }
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                debugOverlaySlot?.layer.frame = frame
                CATransaction.commit()
            }
            guard let slot = debugOverlaySlot else { return }
            let s = slot.scale
            let atlas = GlyphAtlasCache.shared.atlas(size: 10.0, scale: s, fontStyle: .sfMono, bold: true)
            let outlineColor = pal.sky
            let insetColor = RGBA8(r: pal.warn.r, g: pal.warn.g, b: pal.warn.b, a: 150)
            let tagBg = RGBA8(r: 8, g: 10, b: 14, a: 225)
            slot.drawAndPresent { ptr, bpr in
                let w = slot.width, h = slot.height
                let thick = max(1, Int((1.25 * s).rounded()))
                for placed in plan.panels {
                    // Translate panel rect from visibleRect coordinates into canvas-local coordinates.
                    let localX = placed.rect.x - wb.x
                    let localY = placed.rect.y - wb.y
                    let r = PackRect(x: localX, y: localY, width: placed.rect.width, height: placed.rect.height)
                    let px = Int((r.x * Double(s)).rounded())
                    let py = Int((r.y * Double(s)).rounded())
                    let rw = max(2, Int((r.width * Double(s)).rounded()))
                    let rh = max(2, Int((r.height * Double(s)).rounded()))
                    Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: px, y: py, w: rw, h: rh, color: RGBA8(r: outlineColor.r, g: outlineColor.g, b: outlineColor.b, a: 18))
                    Self.strokeBorder(ptr, bpr: bpr, bufW: w, bufH: h, x: px, y: py, w: rw, h: rh, thickness: thick, color: RGBA8(r: outlineColor.r, g: outlineColor.g, b: outlineColor.b, a: 225))

                    let ci = placed.chromeLayout.contentInsets
                    let ix = px + Int((ci.left * Double(s)).rounded())
                    let iy = py + Int((ci.top * Double(s)).rounded())
                    let iw = max(0, rw - Int(((ci.left + ci.right) * Double(s)).rounded()))
                    let ih = max(0, rh - Int(((ci.top + ci.bottom) * Double(s)).rounded()))
                    if iw > 4 && ih > 4 {
                        Self.strokeBorder(ptr, bpr: bpr, bufW: w, bufH: h, x: ix, y: iy, w: iw, h: ih, thickness: 1, color: insetColor)
                    }

                    let kib = max(0, (placed.rasterBytes + 512) / 1024)
                    let label = "\(placed.panel.id) · \(Int(r.width.rounded()))x\(Int(r.height.rounded()))pt · \(placed.widgets.count)w · \(kib)K"
                    let pad = Int((4 * s).rounded())
                    let maxChars = max(6, (rw - pad * 3) / max(1, atlas.cellW))
                    let clipped = Self.clip(label, to: maxChars)
                    let lw = min(rw - 2, atlas.measureWidth(clipped) + pad * 2)
                    let lh = min(rh - 2, atlas.cellH + pad)
                    Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: px + 1, y: py + 1, w: lw, h: lh, color: tagBg)
                    atlas.drawText(clipped, x: px + 1 + pad, y: py + 1 + max(0, (lh - atlas.cellH) / 2), color: outlineColor, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                }
            }
        } else {
            // Budget tight: fall back to zero-IOSurface CALayer cell outlines.
            debugOverlaySlot?.layer.removeFromSuperlayer()
            debugOverlaySlot = nil
            debugOverlayFallbackLayers.forEach { $0.removeFromSuperlayer() }
            debugOverlayFallbackLayers.removeAll()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for placed in plan.panels {
                let localRect = PackRect(
                    x: placed.rect.x - wb.x,
                    y: placed.rect.y - wb.y,
                    width: placed.rect.width,
                    height: placed.rect.height
                )
                let layer = CALayer()
                layer.frame = viewRect(forCanvasRect: localRect)
                layer.borderColor = Self.cgColor(RGBA8(r: pal.sky.r, g: pal.sky.g, b: pal.sky.b, a: 220))
                layer.borderWidth = 1.5
                layer.backgroundColor = Self.cgColor(RGBA8(r: pal.sky.r, g: pal.sky.g, b: pal.sky.b, a: 16))
                layer.actions = Self.noActions
                if let rewindDimLayer {
                    hostLayer.insertSublayer(layer, below: rewindDimLayer)
                } else {
                    hostLayer.addSublayer(layer)
                }
                debugOverlayFallbackLayers.append(layer)
            }
            CATransaction.commit()
        }
    }

    private func selectedTarget() -> PeekTarget? {
        guard let idx = hitMap.indexOf(targetID: selectedTargetID) else { return nil }
        return hitMap.targets[idx]
    }

    private func viewRect(forCanvasRect r: PackRect) -> CGRect {
        // PackRect is top-down within `canvasSize`; NSView/CALayer is bottom-up.
        CGRect(
            x: canvasOrigin.x + CGFloat(r.x),
            y: canvasOrigin.y + canvasSize.height - CGFloat(r.y) - CGFloat(r.height),
            width: CGFloat(r.width),
            height: CGFloat(r.height)
        )
    }

    private func canvasPoint(fromViewPoint pt: CGPoint) -> PeekPoint? {
        let localX = pt.x - canvasOrigin.x
        let localY = canvasSize.height - (pt.y - canvasOrigin.y)
        guard localX >= 0, localX <= canvasSize.width, localY >= 0, localY <= canvasSize.height else { return nil }
        return PeekPoint(x: Double(localX), y: Double(localY))
    }

    private func updateSelectionLayers() {
        let pal = activeThemeStyle.palette
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if !rewindCursor.isLive {
            hoverRingLayer?.isHidden = true
            selectionRingLayer?.isHidden = true
            CATransaction.commit()
            return
        }

        if let hoveredID = hoveredTargetID,
           hoveredID != selectedTargetID,
           let idx = hitMap.indexOf(targetID: hoveredID) {
            let target = hitMap.targets[idx]
            hoverRingLayer?.frame = viewRect(forCanvasRect: target.rect).insetBy(dx: -1, dy: -1)
            hoverRingLayer?.isHidden = false
        } else {
            hoverRingLayer?.isHidden = true
        }

        if let target = selectedTarget() {
            let ringColor: RGBA8
            switch target.attentionLevel {
            case .needsYou: ringColor = pal.crit
            case .notice: ringColor = pal.warn
            case .nominal: ringColor = pal.ok
            }
            selectionRingLayer?.frame = viewRect(forCanvasRect: target.rect).insetBy(dx: -1.5, dy: -1.5)
            selectionRingLayer?.borderColor = Self.cgColor(RGBA8(r: ringColor.r, g: ringColor.g, b: ringColor.b, a: 235))
            selectionRingLayer?.backgroundColor = Self.cgColor(RGBA8(r: ringColor.r, g: ringColor.g, b: ringColor.b, a: target.kind == .row ? 34 : 14))
            selectionRingLayer?.isHidden = false
        } else {
            selectionRingLayer?.isHidden = true
        }

        CATransaction.commit()
    }

    private func drawRewindOverlay() {
        let event = rewindCursor.selectedEvent(in: lastJournalEvents)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rewindDimLayer?.isHidden = (event == nil)
        rewindCardSlot?.layer.isHidden = (event == nil)
        CATransaction.commit()

        guard let event, let slot = rewindCardSlot else { return }
        let s = slot.scale
        let pal = activeThemeStyle.palette
        let titleAtlas = GlyphAtlasCache.shared.atlas(size: 13.5, scale: s, fontStyle: activeThemeStyle.headerFont, bold: true)
        let bodyAtlas = GlyphAtlasCache.shared.atlas(size: 11.5, scale: s, fontStyle: activeThemeStyle.bodyFont)
        let smallAtlas = GlyphAtlasCache.shared.atlas(size: 10.0, scale: s, fontStyle: activeThemeStyle.bodyFont, bold: true)

        let levelColor: RGBA8
        switch event.level {
        case .needsYou: levelColor = pal.crit
        case .notice: levelColor = pal.warn
        case .nominal: levelColor = pal.ok
        }

        slot.drawAndPresent { ptr, bpr in
            let w = slot.width, h = slot.height
            let pad = Int((14 * s).rounded())
            let borderPx = max(1, Int((1.5 * s).rounded()))
            Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: 0, y: 0, w: w, h: h, color: RGBA8(r: pal.bg.r, g: pal.bg.g, b: pal.bg.b, a: 245))
            Self.strokeBorder(ptr, bpr: bpr, bufW: w, bufH: h, x: 0, y: 0, w: w, h: h, thickness: borderPx, color: levelColor)

            // Identify captured details separately from entries still in the journal.
            let idxLabel: String
            if let pos = self.rewindCursor.selectedPosition(in: self.lastJournalEvents) {
                idxLabel = "EVENT \(pos.position)/\(pos.total)"
            } else {
                idxLabel = "RECORDED DETAIL"
            }
            let badge = "\(event.level.label.uppercased()) · \(idxLabel)"
            var y = pad
            smallAtlas.drawText(badge, x: pad, y: y, color: levelColor, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
            y += smallAtlas.cellH + Int(6 * s)

            // Main event line (HH:MM · summary)
            let maxTitleChars = max(12, (w - pad * 2) / max(1, titleAtlas.cellW))
            titleAtlas.drawText(Self.clip(event.formattedLine(), to: maxTitleChars), x: pad, y: y, color: pal.ink, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
            y += titleAtlas.cellH + Int(8 * s)

            // Detail ("Why")
            if let detail = event.detail, !detail.isEmpty {
                let maxChars = max(16, (w - pad * 2) / max(1, bodyAtlas.cellW))
                var remaining = detail[...]
                for line in 0..<3 where !remaining.isEmpty {
                    let end = remaining.prefix(maxChars)
                    let split = end.count < remaining.count ? (end.lastIndex(of: " ") ?? end.endIndex) : end.endIndex
                    let text = line == 2 ? Self.clip(String(remaining), to: maxChars) : String(remaining[..<split])
                    bodyAtlas.drawText(text, x: pad, y: y, color: pal.muted, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    y += bodyAtlas.cellH
                    remaining = remaining[split...].drop(while: { $0 == " " })
                }
                y += Int(8 * s)
            }

            // Divider
            Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: pad, y: y, w: w - pad * 2, h: max(1, Int(s)), color: pal.hairline)
            y += Int(10 * s)

            // Compact Snapshot Bookmark metrics
            if let bm = event.bookmark {
                smallAtlas.drawText("AT THE TIME", x: pad, y: y, color: pal.muted, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                y += smallAtlas.cellH + Int(6 * s)

                var line1 = "CPU \(bm.cpuPercent)%  ·  MEM \(bm.memoryPercent)% (\(bm.memoryPressure.label))"
                if let therm = bm.thermalLevel { line1 += "  ·  Thermal \(therm.label)" }
                if let link = bm.linkState { line1 += "  ·  Net \(link.label)" }
                let maxChars = max(16, (w - pad * 2) / max(1, bodyAtlas.cellW))
                bodyAtlas.drawText(Self.clip(line1, to: maxChars), x: pad, y: y, color: pal.ink, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                y += bodyAtlas.cellH + Int(6 * s)

                if let culprit = bm.topCulpritName {
                    var culpritLine = "Top process  \(culprit)"
                    if let cpu = bm.topCulpritCpuPct { culpritLine += " \(Int(cpu.rounded()))%" }
                    if let pid = bm.topCulpritPid { culpritLine += " (PID \(pid))" }
                    bodyAtlas.drawText(Self.clip(culpritLine, to: maxChars), x: pad, y: y, color: pal.ok, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                }
            }

        }
    }

    private func drawHeaderAndFooter() {
        drawHeader()
        drawFooter()
    }

    private func drawHeader() {
        headerHits.removeAll()
        guard let slot = headerSlot else { return }
        let s = slot.scale
        let pal = activeThemeStyle.palette
        let hdrAtlas = GlyphAtlasCache.shared.atlas(size: 11.0, scale: s, fontStyle: activeThemeStyle.headerFont, bold: true)
        let smallAtlas = GlyphAtlasCache.shared.atlas(size: 10.0, scale: s, fontStyle: activeThemeStyle.bodyFont)
        let slotOrigin = slot.layer.frame.origin

        let titleLeft = "PEEK · \(activePackName.uppercased())"
        let modeHint: String
        if gesture.mode == .glancing {
            modeHint = "Release to close · Tap to interact"
        } else if rewindCursor.isLive {
            modeHint = "Click to inspect · Esc to close"
        } else {
            modeHint = "Recent Activity · Esc to close"
        }

        slot.drawAndPresent { ptr, bpr in
            let w = slot.width, h = slot.height
            let midY = max(0, (h - hdrAtlas.cellH) / 2)
            let smallMidY = max(0, (h - smallAtlas.cellH) / 2)

            // Bottom hairline divider
            Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: 0, y: h - max(1, Int(s)), w: w, h: max(1, Int(s)), color: pal.hairline)

            // Left title & hint
            let padX = Int((6 * s).rounded())
            hdrAtlas.drawText(titleLeft, x: padX, y: midY, color: pal.ok, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
            let hintX = padX + hdrAtlas.measureWidth(titleLeft) + Int((12 * s).rounded())

            // Right buttons laid out right-to-left: [×] [▶] [LIVE / REWIND] [◀]
            let pillPad = Int((7 * s).rounded())
            let gap = Int((6 * s).rounded())
            let pillH = min(h - Int(6 * s), smallAtlas.cellH + Int(6 * s))
            let pillY = max(0, (h - pillH) / 2)
            var cursorRight = w - padX

            func addRightButton(_ text: String, kind: HeaderButtonHit.Kind, accent: RGBA8, filled: Bool) {
                let tw = smallAtlas.measureWidth(text)
                let bw = tw + pillPad * 2
                let bx = cursorRight - bw
                guard bx > hintX + Int(16 * s) else { return }
                let fill = filled ? RGBA8(r: accent.r, g: accent.g, b: accent.b, a: 48) : RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 16)
                Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: bx, y: pillY, w: bw, h: pillH, color: fill)
                Self.strokeBorder(ptr, bpr: bpr, bufW: w, bufH: h, x: bx, y: pillY, w: bw, h: pillH, thickness: max(1, Int(s)), color: RGBA8(r: accent.r, g: accent.g, b: accent.b, a: filled ? 210 : 110))
                smallAtlas.drawText(text, x: bx + pillPad, y: pillY + max(0, (pillH - smallAtlas.cellH) / 2), color: filled ? pal.ink : accent, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)

                // Convert top-down pixel rect to view coordinates (bottom-left origin).
                let ptX = slotOrigin.x + CGFloat(bx) / s
                let ptW = CGFloat(bw) / s
                let ptH = CGFloat(pillH) / s
                let ptY = slotOrigin.y + (CGFloat(h - pillY - pillH) / s)
                self.headerHits.append(HeaderButtonHit(rect: CGRect(x: ptX, y: ptY, width: ptW, height: ptH), kind: kind))
                cursorRight = bx - gap
            }

            if self.gesture.mode == .latched {
                addRightButton("CLOSE", kind: .close, accent: pal.muted, filled: false)
                if !self.rewindCursor.isLive {
                    addRightButton("LIVE", kind: .live, accent: pal.ok, filled: true)
                    if let pos = self.rewindCursor.selectedPosition(in: self.lastJournalEvents) {
                        if pos.position < pos.total { addRightButton("LATER", kind: .rewindForward, accent: pal.ink, filled: false) }
                        if pos.position > 1 { addRightButton("EARLIER", kind: .rewindBack, accent: pal.ink, filled: false) }
                    }
                } else if !self.lastJournalEvents.isEmpty {
                    addRightButton("RECENT ACTIVITY", kind: .rewindBack, accent: pal.ok, filled: false)
                }
            }

            let hintBudget = cursorRight - hintX - Int(8 * s)
            if hintBudget > smallAtlas.cellW * 6 {
                let maxChars = hintBudget / max(1, smallAtlas.cellW)
                smallAtlas.drawText(Self.clip(modeHint, to: maxChars), x: hintX, y: smallMidY, color: pal.muted, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
            }
        }
    }

    private func drawFooter() {
        actionHits.removeAll()
        guard let slot = footerSlot else { return }
        let s = slot.scale
        let pal = activeThemeStyle.palette
        let titleAtlas = GlyphAtlasCache.shared.atlas(size: 11.5, scale: s, fontStyle: activeThemeStyle.headerFont, bold: true)
        let subAtlas = GlyphAtlasCache.shared.atlas(size: 10.5, scale: s, fontStyle: activeThemeStyle.bodyFont)
        let pillAtlas = GlyphAtlasCache.shared.atlas(size: 10.0, scale: s, fontStyle: activeThemeStyle.bodyFont, bold: true)
        let slotOrigin = slot.layer.frame.origin

        let actions: [PeekAction]
        let primaryLine: String
        let secondaryLine: String
        let secondaryColor: RGBA8

        if let event = rewindCursor.selectedEvent(in: lastJournalEvents) {
            primaryLine = event.formattedLine()
            if let toast = toastMessage {
                secondaryLine = toast
                secondaryColor = pal.ok
            } else {
                secondaryLine = event.detail ?? "Recorded activity"
                secondaryColor = pal.muted
            }
            actions = [
                .copy(label: "Copy Event", text: event.detail.map { "\(event.formattedLine()) — \($0)" } ?? event.formattedLine()),
            ]
        } else if showLayoutDebug, let sc = surfaceController {
            let plan = sc.plan
            primaryLine = "GRID DEBUG · \(sc.pack.id):\(sc.mode.rawValue) · theme \(sc.pack.themeStyle.themeKey)"
            let rasterMB = Double(plan.resources.ownedRasterBytes) / 1_048_576.0
            secondaryLine = toastMessage ?? String(
                format: "%d panels · %d layers · %.2f MiB canvas raster · press G to hide",
                plan.panels.count, plan.resources.expandedLayers, rasterMB
            )
            secondaryColor = pal.sky
            actions = []
        } else if let target = selectedTarget() {
            primaryLine = target.title
            if let toast = toastMessage {
                secondaryLine = toast
                secondaryColor = pal.ok
            } else if let why = target.whyHighlighted, !why.isEmpty {
                secondaryLine = why
                secondaryColor = target.attentionLevel == .needsYou ? pal.crit : pal.warn
            } else {
                secondaryLine = target.subtitle ?? ""
                secondaryColor = pal.muted
            }
            actions = Array(target.actions.prefix(5))
        } else if surfaceController == nil {
            primaryLine = "Raster budget reached on active displays"
            secondaryLine = toastMessage ?? "Choose Compact on a display to make room for Peek."
            secondaryColor = pal.warn
            actions = []
        } else {
            primaryLine = "Waiting for data"
            secondaryLine = toastMessage ?? "Your dashboard will update automatically."
            secondaryColor = pal.muted
            actions = []
        }

        slot.drawAndPresent { ptr, bpr in
            let w = slot.width, h = slot.height
            let padX = Int((6 * s).rounded())
            // Top hairline divider
            Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: 0, y: 0, w: w, h: max(1, Int(s)), color: pal.hairline)

            // Right-side action pills: keep lowest-index (primary safe) actions first and drop overflow from the right.
            let pillPad = Int((8 * s).rounded())
            let pillGap = Int((6 * s).rounded())
            let pillH = min(h - Int(14 * s), pillAtlas.cellH + Int(10 * s))
            let pillY = max(Int(4 * s), (h - pillH) / 2)
            let minTextBudget = Int((220 * s).rounded())
            let maxPillZoneW = max(0, (w - padX) - minTextBudget)

            var fittedPills: [(idx: Int, action: PeekAction, label: String, width: Int)] = []
            var totalPillsW = 0
            for (idx, action) in actions.enumerated() {
                let label = "[\(idx + 1)] \(action.label)"
                let bw = pillAtlas.measureWidth(label) + pillPad * 2
                let needed = fittedPills.isEmpty ? bw : (totalPillsW + pillGap + bw)
                if needed <= maxPillZoneW {
                    fittedPills.append((idx: idx, action: action, label: label, width: bw))
                    totalPillsW = needed
                } else {
                    break
                }
            }

            let pillsStartX = (w - padX) - totalPillsW
            var cursorX = pillsStartX
            for item in fittedPills {
                let pillColor = item.action.isDestructive ? pal.crit : pal.sky
                let fill = RGBA8(r: pillColor.r, g: pillColor.g, b: pillColor.b, a: item.action.isDestructive ? 40 : 28)
                Self.fillRect(ptr, bpr: bpr, bufW: w, bufH: h, x: cursorX, y: pillY, w: item.width, h: pillH, color: fill)
                Self.strokeBorder(ptr, bpr: bpr, bufW: w, bufH: h, x: cursorX, y: pillY, w: item.width, h: pillH, thickness: max(1, Int(s)), color: RGBA8(r: pillColor.r, g: pillColor.g, b: pillColor.b, a: 185))
                pillAtlas.drawText(item.label, x: cursorX + pillPad, y: pillY + max(0, (pillH - pillAtlas.cellH) / 2), color: pal.ink, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)

                let ptX = slotOrigin.x + CGFloat(cursorX) / s
                let ptW = CGFloat(item.width) / s
                let ptH = CGFloat(pillH) / s
                let ptY = slotOrigin.y + (CGFloat(h - pillY - pillH) / s)
                self.actionHits.append(ActionPillHit(rect: CGRect(x: ptX, y: ptY, width: ptW, height: ptH), action: item.action, index: item.idx))
                cursorX += item.width + pillGap
            }

            // Left text column (title + WHY/subtitle)
            let textW = max(Int(80 * s), pillsStartX - padX - Int(8 * s))
            let row1Y = Int((8 * s).rounded())
            let row2Y = row1Y + titleAtlas.cellH + Int((5 * s).rounded())
            let maxTitleChars = max(8, textW / max(1, titleAtlas.cellW))
            let maxSubChars = max(8, textW / max(1, subAtlas.cellW))
            titleAtlas.drawText(Self.clip(primaryLine, to: maxTitleChars), x: padX, y: row1Y, color: pal.ink, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
            if !secondaryLine.isEmpty && row2Y + subAtlas.cellH <= h {
                subAtlas.drawText(Self.clip(secondaryLine, to: maxSubChars), x: padX, y: row2Y, color: secondaryColor, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
            }
        }
    }

    // MARK: - Pointer & Keyboard Interaction (Latched Mode)

    private func handleMouseMoved(_ pt: CGPoint) {
        guard gesture.mode == .latched, rewindCursor.isLive else { return }
        let nextHover = canvasPoint(fromViewPoint: pt).flatMap { hitMap.hitTest(point: $0)?.id }
        if nextHover != hoveredTargetID {
            hoveredTargetID = nextHover
            updateSelectionLayers()
        }
    }

    private func handleMouseDown(_ pt: CGPoint, clickCount: Int) {
        guard gesture.mode == .latched else { return }

        // 1. Header buttons (rewind / live / close)
        if let btn = headerHits.first(where: { $0.rect.contains(pt) }) {
            switch btn.kind {
            case .rewindBack: showActivity(rewindCursor.stepBackward(in: lastJournalEvents))
            case .rewindForward: showActivity(rewindCursor.stepForward(in: lastJournalEvents))
            case .live: showActivity(.live)
            case .close:
                dismiss()
            }
            return
        }

        // 2. Action pills
        if let pill = actionHits.first(where: { $0.rect.contains(pt) }) {
            runAction(pill.action)
            return
        }

        // 3. Canvas HitMap targets (in LIVE mode)
        guard rewindCursor.isLive,
              let cPt = canvasPoint(fromViewPoint: pt),
              let hit = hitMap.hitTest(point: cPt) else { return }
        inspectedAlert = nil
        selectedTargetID = hit.id
        updateSelectionLayers()
        drawFooter()
        if clickCount >= 2, let first = hit.actions.first {
            runAction(first)
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard gesture.mode == .latched else { return false }
        switch event.keyCode {
        case 53: // Escape
            dismiss()
            return true
        case 126, 123: // Up / Left
            if rewindCursor.isLive { stepSelection(delta: -1) }
            return true
        case 125, 124: // Down / Right
            if rewindCursor.isLive { stepSelection(delta: 1) }
            return true
        case 48: // Tab / Shift-Tab
            if rewindCursor.isLive {
                let delta = event.modifierFlags.contains(.shift) ? -1 : 1
                stepSelection(delta: delta)
            }
            return true
        case 36, 76: // Return / Keypad Enter: strictly invoke primary [1] action only.
            if let primary = actionHits.first(where: { $0.index == 0 })?.action {
                runAction(primary)
            }
            return true
        default:
            break
        }

        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else { return false }
        switch chars {
        case "[":
            showActivity(rewindCursor.stepBackward(in: lastJournalEvents))
            return true
        case "]":
            showActivity(rewindCursor.stepForward(in: lastJournalEvents))
            return true
        case "g":
            if rewindCursor.isLive {
                showLayoutDebug.toggle()
                drawLayoutDebugOverlay(); drawHeaderAndFooter()
            }
            return true
        case "l":
            if !rewindCursor.isLive { showActivity(.live) }
            return true
        case "1", "2", "3", "4", "5":
            if let num = Int(chars), let pill = actionHits.first(where: { $0.index == num - 1 }) {
                runAction(pill.action)
                return true
            }
            return false
        default:
            return false
        }
    }

    private func stepSelection(delta: Int) {
        let cur = hitMap.indexOf(targetID: selectedTargetID)
        if let next = hitMap.indexAfter(cur, delta: delta) {
            inspectedAlert = nil
            selectedTargetID = hitMap.targets[next].id
            updateSelectionLayers()
            drawFooter()
        }
    }

    private func runAction(_ action: PeekAction) {
        if let feedback = onExecuteAction?(action), !feedback.isEmpty, isVisible {
            showToast(feedback)
        }
    }

    private static func estimateChromeResources(hudW: CGFloat, canvasAvailW: CGFloat, canvasAvailH: CGFloat, scale: CGFloat) -> ResourceEstimate {
        func slotBytes(wPt: CGFloat, hPt: CGFloat) -> Int {
            let pw = max(1, Int((wPt * scale).rounded()))
            let ph = max(1, Int((hPt * scale).rounded()))
            let row = (pw * 4 + 63) & ~63
            return row * ph * 2
        }
        let barW = max(1, hudW - outerPad * 2)
        let cardW = min(640, max(1, canvasAvailW - 36))
        let cardH = min(250, max(1, canvasAvailH - 36))
        let bytes = slotBytes(wPt: barW, hPt: headerHeight)
            + slotBytes(wPt: barW, hPt: footerHeight)
            + slotBytes(wPt: cardW, hPt: cardH)
        return ResourceEstimate(expandedLayers: 8, ownedRasterBytes: bytes)
    }

    private func showToast(_ message: String) {
        toastMessage = message
        drawFooter()
        toastClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.toastMessage = nil
            if self.isVisible { self.drawFooter() }
        }
        toastClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    // MARK: - Pixel Helpers

    private static let noActions: [String: CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
        "sublayers": NSNull(), "hidden": NSNull(), "borderColor": NSNull(),
        "backgroundColor": NSNull(), "contents": NSNull(),
    ]

    private static func cgColor(_ c: RGBA8) -> CGColor {
        CGColor(
            red: CGFloat(c.r) / 255.0,
            green: CGFloat(c.g) / 255.0,
            blue: CGFloat(c.b) / 255.0,
            alpha: CGFloat(c.a) / 255.0
        )
    }

    private static func clip(_ s: String, to maxLen: Int) -> String {
        guard s.count > maxLen else { return s }
        guard maxLen > 1 else { return String(s.prefix(maxLen)) }
        return String(s.prefix(maxLen - 1)) + "…"
    }

    private static func fillRect(
        _ ptr: UnsafeMutablePointer<UInt8>, bpr: Int, bufW: Int, bufH: Int,
        x: Int, y: Int, w: Int, h: Int, color: RGBA8
    ) {
        let x0 = max(0, x), y0 = max(0, y), x1 = min(bufW, x + w), y1 = min(bufH, y + h)
        guard x0 < x1, y0 < y1 else { return }
        let sa = UInt32(color.a), inv = 255 - sa
        for row in y0..<y1 {
            let rowPtr = ptr.advanced(by: row * bpr)
            for col in x0..<x1 {
                let off = col * 4
                if sa == 255 {
                    rowPtr[off + 0] = color.b
                    rowPtr[off + 1] = color.g
                    rowPtr[off + 2] = color.r
                    rowPtr[off + 3] = 255
                } else {
                    let db = UInt32(rowPtr[off + 0]), dg = UInt32(rowPtr[off + 1]), dr = UInt32(rowPtr[off + 2]), da = UInt32(rowPtr[off + 3])
                    rowPtr[off + 0] = UInt8((UInt32(color.b) * sa + db * inv) / 255)
                    rowPtr[off + 1] = UInt8((UInt32(color.g) * sa + dg * inv) / 255)
                    rowPtr[off + 2] = UInt8((UInt32(color.r) * sa + dr * inv) / 255)
                    rowPtr[off + 3] = UInt8(min(255, sa + (da * inv) / 255))
                }
            }
        }
    }

    private static func strokeBorder(
        _ ptr: UnsafeMutablePointer<UInt8>, bpr: Int, bufW: Int, bufH: Int,
        x: Int, y: Int, w: Int, h: Int, thickness t: Int, color: RGBA8
    ) {
        fillRect(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: w, h: t, color: color)
        fillRect(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + h - t, w: w, h: t, color: color)
        fillRect(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + t, w: t, h: max(0, h - t * 2), color: color)
        fillRect(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + w - t, y: y + t, w: t, h: max(0, h - t * 2), color: color)
    }
}
