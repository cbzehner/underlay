import AppKit
import CoreGraphics
import CoreText
import IOSurface
import QuartzCore
import TelemetryCore
import UnderlayRuntime

final class ChromeTemplates {
    static let shared = ChromeTemplates()
    private struct Key: Hashable { let style: ChromeStyle; let color: RGBA8 }
    private var cache: [Key: CGImage] = [:]

    func image(for style: ChromeStyle, color: RGBA8) -> CGImage? {
        let key = Key(style: style, color: color)
        if let img = cache[key] { return img }
        guard style == .chamfer || style == .brackets || style == .elbow || style == .hazard else { return nil }
        if cache.count >= 32 { cache.removeAll() }
        let s = 64
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))
        let cg = cgColor(color)
        ctx.setStrokeColor(cg)
        ctx.setFillColor(cg)
        ctx.setLineWidth(2)

        switch style {
        case .chamfer:
            let cut: CGFloat = 12
            let p = CGMutablePath()
            p.move(to: CGPoint(x: cut, y: 1))
            p.addLine(to: CGPoint(x: CGFloat(s) - 1, y: 1))
            p.addLine(to: CGPoint(x: CGFloat(s) - 1, y: CGFloat(s) - cut))
            p.addLine(to: CGPoint(x: CGFloat(s) - cut, y: CGFloat(s) - 1))
            p.addLine(to: CGPoint(x: 1, y: CGFloat(s) - 1))
            p.addLine(to: CGPoint(x: 1, y: cut))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.strokePath()
        case .brackets:
            let len: CGFloat = 14
            ctx.setLineWidth(3)
            let corners: [(CGPoint, CGPoint, CGPoint)] = [
                (CGPoint(x: 1, y: len), CGPoint(x: 1, y: 1), CGPoint(x: len, y: 1)),
                (CGPoint(x: CGFloat(s) - len, y: 1), CGPoint(x: CGFloat(s) - 1, y: 1), CGPoint(x: CGFloat(s) - 1, y: len)),
                (CGPoint(x: 1, y: CGFloat(s) - len), CGPoint(x: 1, y: CGFloat(s) - 1), CGPoint(x: len, y: CGFloat(s) - 1)),
                (CGPoint(x: CGFloat(s) - len, y: CGFloat(s) - 1), CGPoint(x: CGFloat(s) - 1, y: CGFloat(s) - 1), CGPoint(x: CGFloat(s) - 1, y: CGFloat(s) - len)),
            ]
            for (a, b, c) in corners {
                ctx.beginPath(); ctx.move(to: a); ctx.addLine(to: b); ctx.addLine(to: c); ctx.strokePath()
            }
        case .elbow:
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: CGFloat(s)))
            ctx.fill(CGRect(x: 0, y: CGFloat(s) - 8, width: CGFloat(s), height: 8))
            ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(s), height: 4))
        case .hazard:
            ctx.setLineWidth(6)
            for offset in stride(from: -s, through: s * 2, by: 16) {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: CGFloat(offset), y: 0))
                ctx.addLine(to: CGPoint(x: CGFloat(offset + s), y: CGFloat(s)))
                ctx.strokePath()
            }
        default:
            break
        }
        guard let image = ctx.makeImage() else { return nil }
        cache[key] = image
        return image
    }
}

private func cgColor(_ c: RGBA8, alphaScale: Double = 1.0) -> CGColor {
    let a = min(1, max(0, (Double(c.a) / 255.0) * alphaScale))
    return CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: CGFloat(a))
}

private func blendColor(_ a: RGBA8, _ b: RGBA8, t: Double) -> RGBA8 {
    let k = min(1, max(0, t))
    return RGBA8(
        r: UInt8((Double(a.r) * (1 - k) + Double(b.r) * k).rounded()),
        g: UInt8((Double(a.g) * (1 - k) + Double(b.g) * k).rounded()),
        b: UInt8((Double(a.b) * (1 - k) + Double(b.b) * k).rounded()),
        a: UInt8((Double(a.a) * (1 - k) + Double(b.a) * k).rounded())
    )
}

@inline(__always)
private func fillRectBGRA(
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
                rowPtr[off + 0] = color.b; rowPtr[off + 1] = color.g; rowPtr[off + 2] = color.r; rowPtr[off + 3] = 255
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

private func disableActions(_ layer: CALayer) {
    layer.actions = [
        "contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
        "backgroundColor": NSNull(), "borderColor": NSNull(), "strokeEnd": NSNull(),
        "strokeColor": NSNull(), "hidden": NSNull()
    ]
}

private func withDisabledActions(_ body: () -> Void) {
    CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
    body()
}

struct DisplayIdentity {
    let displayID: CGDirectDisplayID
    let uuid: String?
    let isBuiltIn: Bool
    let name: String
    init?(screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        displayID = number.uint32Value
        uuid = CGDisplayCreateUUIDFromDisplayID(displayID).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
        name = screen.localizedName
    }
}

final class SurfaceSlot {
    let layer = CALayer()
    let width: Int, height: Int
    let scale: CGFloat
    let retainedRasterBytes: Int
    private var surfaces: [IOSurfaceRef]
    private var index = 0
    static let rgbCS = CGColorSpaceCreateDeviceRGB()

    init?(frame: CGRect, pixelWidth: Int, pixelHeight: Int, scale: CGFloat, nearest: Bool = false) {
        self.scale = scale
        self.width = max(1, pixelWidth)
        self.height = max(1, pixelHeight)
        let row = (self.width * 4 + 63) & ~63
        self.retainedRasterBytes = row * self.height * 2
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: self.width, kIOSurfaceHeight: self.height,
            kIOSurfaceBytesPerElement: 4, kIOSurfaceBytesPerRow: row,
            kIOSurfaceAllocSize: row * self.height, kIOSurfacePixelFormat: 0x42475241
        ]
        guard let first = IOSurfaceCreate(properties as CFDictionary),
              let second = IOSurfaceCreate(properties as CFDictionary) else { return nil }
        surfaces = [first, second]
        withDisabledActions {
            layer.frame = frame
            layer.contentsScale = nearest ? 1.0 : scale
            layer.isOpaque = false
            layer.magnificationFilter = nearest ? .nearest : .linear
            layer.minificationFilter = nearest ? .nearest : .linear
            disableActions(layer)
        }
    }

    func drawAndPresent(_ body: (UnsafeMutablePointer<UInt8>, Int) -> Void) {
        let surface = surfaces[index]
        guard IOSurfaceLock(surface, [], nil) == KERN_SUCCESS else { return }
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        let bpr = IOSurfaceGetBytesPerRow(surface)
        memset(base, 0, bpr * height)
        body(base, bpr)
        IOSurfaceUnlock(surface, [], nil)
        index = 1 - index
        layer.contents = surface
    }

    func drawCGAndPresent(_ body: (CGContext, Int, Int) -> Void) {
        let surface = surfaces[index]
        guard IOSurfaceLock(surface, [], nil) == KERN_SUCCESS else { return }
        let base = IOSurfaceGetBaseAddress(surface)
        let bpr = IOSurfaceGetBytesPerRow(surface)
        memset(base, 0, bpr * height)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        if let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bpr, space: Self.rgbCS, bitmapInfo: bitmapInfo) {
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            body(ctx, width, height)
        }
        IOSurfaceUnlock(surface, [], nil)
        index = 1 - index
        layer.contents = surface
    }

    func materializeCGImage() {
        let presented = surfaces[1 - index]
        guard IOSurfaceLock(presented, .readOnly, nil) == KERN_SUCCESS else { return }
        defer { IOSurfaceUnlock(presented, .readOnly, nil) }
        let bpr = IOSurfaceGetBytesPerRow(presented)
        let base = IOSurfaceGetBaseAddress(presented)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let copyCtx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: Self.rgbCS, bitmapInfo: bitmapInfo
        ) else { return }
        let srcPtr = base.assumingMemoryBound(to: UInt8.self)
        let dstBpr = copyCtx.bytesPerRow
        if let dstPtr = copyCtx.data?.assumingMemoryBound(to: UInt8.self) {
            for y in 0..<height {
                memcpy(dstPtr.advanced(by: y * dstBpr), srcPtr.advanced(by: y * bpr), width * 4)
            }
        }
        if let img = copyCtx.makeImage() {
            layer.contents = img
        }
    }
}

final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SteppedRateScale {
    static let networkSteps: [Double] = [16_384, 65_536, 262_144, 1_048_576, 5_242_880, 26_214_400, 104_857_600, 524_288_000]
    static let diskSteps: [Double] = [65_536, 262_144, 1_048_576, 10_485_760, 52_428_800, 262_144_000, 1_073_741_824, 4_294_967_296, 8_589_934_592]
    static let wattSteps: [Double] = [15, 30, 60, 100, 150, 240]
    static let msSteps: [Double] = [10, 25, 50, 100, 250, 500, 1_000, 2_500]
    private let steps: [Double]
    private(set) var ceiling: Double
    private var belowSinceNs: UInt64?

    init(steps: [Double] = SteppedRateScale.networkSteps, initialCeiling: Double = 65_536) {
        self.steps = steps
        self.ceiling = initialCeiling
    }

    func update(visiblePeak: Double, nowNs: UInt64) -> Double {
        if visiblePeak > ceiling {
            ceiling = steps.first(where: { $0 >= visiblePeak }) ?? (visiblePeak * 1.25)
            belowSinceNs = nil
            return ceiling
        }
        let lower: Double?
        if let idx = steps.firstIndex(of: ceiling) {
            lower = idx > 0 ? steps[idx - 1] : nil
        } else if let top = steps.last, ceiling > top {
            lower = top
        } else {
            lower = nil
        }
        if let lower {
            if visiblePeak <= ceiling * 0.35 && visiblePeak <= lower {
                if let since = belowSinceNs {
                    if nowNs > since && (nowNs - since) >= 30_000_000_000 {
                        ceiling = lower
                        belowSinceNs = nil
                    }
                } else {
                    belowSinceNs = nowNs
                }
            } else {
                belowSinceNs = nil
            }
        }
        return ceiling
    }

    static func shortLabel(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_073_741_824 {
            let g = bytesPerSec / 1_073_741_824
            return g >= 10 ? "\(Int(g.rounded()))G" : formatFixed(g, digits: 1) + "G"
        }
        if bytesPerSec >= 1_048_576 {
            let m = bytesPerSec / 1_048_576
            return m >= 10 ? "\(Int(m.rounded()))M" : formatFixed(m, digits: 1) + "M"
        }
        return "\(Int((bytesPerSec / 1024).rounded()))K"
    }

    static func shortWattLabel(_ watts: Double) -> String {
        "\(Int(watts.rounded()))W"
    }

    static func shortMsLabel(_ ms: Double) -> String {
        "\(Int(ms.rounded()))ms"
    }
}

typealias RenderFrame = TelemetryFrame

private final class PlotAxisState {
    enum ScaleKind { case network, disk, watts, milliseconds }
    let scale: SteppedRateScale
    var lastAxisKey: String?
    init(kind: ScaleKind = .network) {
        switch kind {
        case .watts:
            self.scale = SteppedRateScale(steps: SteppedRateScale.wattSteps, initialCeiling: 30)
        case .disk:
            self.scale = SteppedRateScale(steps: SteppedRateScale.diskSteps, initialCeiling: 1_048_576)
        case .milliseconds:
            self.scale = SteppedRateScale(steps: SteppedRateScale.msSteps, initialCeiling: 50)
        case .network:
            self.scale = SteppedRateScale(steps: SteppedRateScale.networkSteps, initialCeiling: 65_536)
        }
    }
}

private enum WidgetNode {
    case text(CompiledWidget, SurfaceSlot)
    case plot(CompiledWidget, SurfaceSlot, SurfaceSlot?, PlotAxisState)
    case table(CompiledWidget, SurfaceSlot)
    case arc(CompiledWidget, CAShapeLayer, CAShapeLayer)
    case segments(CompiledWidget, [CALayer])
    case matrix(CompiledWidget, SurfaceSlot)
    case hazard(CompiledWidget, CALayer)
    case atlas(CompiledWidget, SurfaceSlot)
}

private struct PanelNode {
    let base: CompiledPanel
    let chromeLayout: ResolvedPanelChrome
    let chromeView: PanelChromeView
    let widgets: [WidgetNode]
}

final class DisplaySurfaceController {
    let identity: DisplayIdentity
    let window: DesktopWindow?
    let rootLayer: CALayer
    let pack: CompiledPack
    let mode: PackMode
    let plan: ResolvedDisplayPlan
    let hiddenPanels: Set<String>
    private let scale: CGFloat
    private let evaluator: RuleEvaluator
    private let quietThemeStyle: ThemeStyle
    var currentThemeStyle: ThemeStyle
    private var panelNodes: [PanelNode] = []
    private var lastText: [Int: (String, RGBA8, RGBA8, Bool)] = [:]
    private var lastSignature: String?
    private var lastEvaluatedVisualState: EvaluatedRules.VisualState?
    private var lastQuietMode: Bool?

    var isOccluded: Bool {
        guard let window else { return false }
        return plan.panels.isEmpty ? false : !window.occlusionState.contains(.visible)
    }
    var requiredGroups: MetricGroup { plan.requiredGroups }

    enum InitFailure: Error { case invalidLayout, budgetExceeded }

    static func resolvePlan(
        screen: NSScreen, pack: CompiledPack, mode: PackMode, aggregateBudgetUsed: ResourceEstimate,
        hiddenPanels: Set<String> = []
    ) -> Result<ResolvedDisplayPlan, InitFailure> {
        let visible = screen.visibleFrame
        let visRect = PackRect(x: 0, y: 0, width: Double(visible.width), height: Double(visible.height))
        guard let plan = try? PackCompiler.resolveLayout(
            pack: pack, mode: mode,
            displaySize: PackSize(width: Double(screen.frame.width), height: Double(screen.frame.height)),
            visibleRect: visRect, backingScale: Double(screen.backingScaleFactor),
            hiddenPanels: hiddenPanels
        ), (plan.windowBounds.width > 0 && plan.windowBounds.height > 0) || plan.hasCollapsedPanels else {
            return .failure(.invalidLayout)
        }
        guard !PackCompiler.exceedsAggregateBudget(aggregateBudgetUsed.adding(plan.resources)) else {
            return .failure(.budgetExceeded)
        }
        return .success(plan)
    }

    init?(
        screen: NSScreen, pack: CompiledPack, mode: PackMode, hideInScreenCapture: Bool,
        plan resolvedPlan: ResolvedDisplayPlan? = nil,
        aggregateBudgetUsed: ResourceEstimate = ResourceEstimate(),
        hiddenPanels: Set<String> = [],
        evaluator: RuleEvaluator = RuleEvaluator()
    ) {
        guard let identity = DisplayIdentity(screen: screen) else { return nil }
        let visible = screen.visibleFrame
        let plan: ResolvedDisplayPlan
        if let resolvedPlan {
            guard (resolvedPlan.windowBounds.width > 0 && resolvedPlan.windowBounds.height > 0) || resolvedPlan.hasCollapsedPanels else { return nil }
            plan = resolvedPlan
        } else {
            guard case .success(let computed) = Self.resolvePlan(
                screen: screen, pack: pack, mode: mode, aggregateBudgetUsed: aggregateBudgetUsed,
                hiddenPanels: hiddenPanels
            ) else { return nil }
            plan = computed
        }

        self.identity = identity
        self.pack = pack
        self.mode = mode
        self.plan = plan
        self.hiddenPanels = hiddenPanels.intersection(plan.collapsiblePanelIDs)
        self.scale = screen.backingScaleFactor
        self.evaluator = evaluator
        self.quietThemeStyle = pack.themeStyle.quieted()
        self.currentThemeStyle = pack.themeStyle

        let wb = plan.windowBounds
        let winFrame = plan.panels.isEmpty
            ? NSRect(x: visible.minX, y: visible.minY, width: 1, height: 1)
            : NSRect(
                x: visible.minX + wb.x,
                y: visible.maxY - wb.y - wb.height,
                width: wb.width,
                height: wb.height
            )
        let desktopWin = DesktopWindow(contentRect: winFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        desktopWin.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        desktopWin.ignoresMouseEvents = true
        desktopWin.hasShadow = false
        desktopWin.isOpaque = false
        desktopWin.backgroundColor = .clear
        desktopWin.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        desktopWin.sharingType = hideInScreenCapture ? .none : .readOnly
        self.window = desktopWin

        let view = NSView(frame: NSRect(origin: .zero, size: winFrame.size))
        let root = CALayer()
        withDisabledActions {
            root.frame = CGRect(origin: .zero, size: winFrame.size)
            root.isOpaque = false
            root.backgroundColor = nil
            root.allowsGroupOpacity = false
            disableActions(root)
        }
        view.layer = root
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .never
        desktopWin.contentView = view
        self.rootLayer = root

        buildPanelNodes(into: root)
        if plan.panels.isEmpty {
            desktopWin.orderOut(nil)
        } else {
            desktopWin.orderFrontRegardless()
        }
    }

    /// Embedded initializer that mounts the compiled pack canvas directly into an existing `CALayer`
    /// (used by `PeekHUDController` to reuse the exact theme & widget renderer without a desktop window).
    init?(
        embeddedIn parentLayer: CALayer,
        origin: CGPoint = .zero,
        screen: NSScreen,
        pack: CompiledPack,
        mode: PackMode,
        plan: ResolvedDisplayPlan,
        hiddenPanels: Set<String> = [],
        evaluator: RuleEvaluator = RuleEvaluator()
    ) {
        guard let identity = DisplayIdentity(screen: screen) else { return nil }
        guard plan.windowBounds.width > 0 && plan.windowBounds.height > 0 else { return nil }
        self.identity = identity
        self.window = nil
        self.pack = pack
        self.mode = mode
        self.plan = plan
        self.hiddenPanels = hiddenPanels.intersection(plan.collapsiblePanelIDs)
        self.scale = screen.backingScaleFactor
        self.evaluator = evaluator
        self.quietThemeStyle = pack.themeStyle.quieted()
        self.currentThemeStyle = pack.themeStyle

        let wb = plan.windowBounds
        let root = CALayer()
        withDisabledActions {
            root.frame = CGRect(x: origin.x, y: origin.y, width: wb.width, height: wb.height)
            root.isOpaque = false
            root.backgroundColor = nil
            root.allowsGroupOpacity = false
            disableActions(root)
            parentLayer.addSublayer(root)
        }
        self.rootLayer = root
        buildPanelNodes(into: root)
    }

    private func buildPanelNodes(into root: CALayer) {
        let wb = plan.windowBounds
        func toLocal(_ r: PackRect, in parent: PackRect) -> CGRect {
            CGRect(x: r.x - parent.x, y: parent.height - (r.y - parent.y) - r.height, width: r.width, height: r.height)
        }

        withDisabledActions {
            for placed in plan.panels {
                let p = placed.panel
                let pFrame = toLocal(placed.rect, in: wb)
                let headerBottomFromTop: CGFloat? = placed.widgets.first.flatMap { pw in
                    pw.widget.role == .header ? CGFloat((pw.rect.y - placed.rect.y) + pw.rect.height) : nil
                }
                let chromeView = PanelChromeView(
                    panelFrame: pFrame,
                    panel: p,
                    themeStyle: pack.themeStyle,
                    chromeLayout: placed.chromeLayout,
                    headerBottomFromTop: headerBottomFromTop,
                    scale: scale
                )
                let scrim = chromeView.containerLayer
                root.addSublayer(scrim)

                var nodes: [WidgetNode] = []
                for pw in placed.widgets {
                    let w = pw.widget
                    let wFrame = toLocal(pw.rect, in: placed.rect)
                    switch w.kind {
                    case .text:
                        let tm = PackCompiler.textSurfaceMetrics(
                            widthPt: Double(wFrame.width), heightPt: Double(wFrame.height),
                            fontSize: w.fontSize, backingScale: Double(scale)
                        )
                        let maxPtW = CGFloat(tm.ptWidth)
                        let maxPtH = CGFloat(tm.ptHeight)
                        let slotX: CGFloat
                        switch w.align {
                        case .leading: slotX = wFrame.minX
                        case .center: slotX = wFrame.midX - maxPtW / 2
                        case .trailing: slotX = wFrame.maxX - maxPtW
                        }
                        let slotFrame = CGRect(x: slotX, y: wFrame.midY - maxPtH / 2, width: maxPtW, height: maxPtH)
                        if let slot = SurfaceSlot(frame: slotFrame, pixelWidth: tm.pixelWidth, pixelHeight: tm.pixelHeight, scale: CGFloat(tm.scale)) {
                            scrim.addSublayer(slot.layer); nodes.append(.text(w, slot))
                        }
                    case .dotPlot, .trace:
                        let hasAxis = wFrame.width >= 150 && wFrame.height >= 42
                        let axisW: CGFloat = hasAxis ? 46 : 0
                        let plotRect = CGRect(x: wFrame.minX, y: wFrame.minY, width: max(16, wFrame.width - axisW), height: wFrame.height)
                        let plotPxW = min(760, max(32, Int(plotRect.width.rounded())))
                        let plotPxH = min(260, max(16, Int(plotRect.height.rounded())))
                        if let plotSlot = SurfaceSlot(frame: plotRect, pixelWidth: plotPxW, pixelHeight: plotPxH, scale: 1.0) {
                            scrim.addSublayer(plotSlot.layer)
                            var axisSlot: SurfaceSlot?
                            if hasAxis {
                                let aRect = CGRect(x: plotRect.maxX, y: wFrame.minY, width: axisW, height: wFrame.height)
                                let aScale = min(scale, max(0.5, 640.0 / max(1.0, wFrame.height)))
                                let aPxW = max(1, Int((axisW * aScale).rounded()))
                                let aPxH = max(1, Int((wFrame.height * aScale).rounded()))
                                if let a = SurfaceSlot(frame: aRect, pixelWidth: aPxW, pixelHeight: aPxH, scale: aScale) {
                                    scrim.addSublayer(a.layer); axisSlot = a
                                }
                            }
                            let scaleKind: PlotAxisState.ScaleKind
                            if w.bind.contains(.powerWattsHistory) || w.bind.contains(.powerSystemWattsHistory) {
                                scaleKind = .watts
                            } else if w.bind.contains(.diskReadHistory) || w.bind.contains(.diskWriteHistory) {
                                scaleKind = .disk
                            } else if w.bind.contains(.netRttHistory) {
                                scaleKind = .milliseconds
                            } else {
                                scaleKind = .network
                            }
                            nodes.append(.plot(w, plotSlot, axisSlot, PlotAxisState(kind: scaleKind)))
                        }
                    case .table:
                        let tm = PackCompiler.tableSurfaceMetrics(
                            widthPt: Double(wFrame.width), heightPt: Double(wFrame.height),
                            rows: w.rows, fontSize: w.fontSize, backingScale: Double(scale)
                        )
                        let slotFrame = CGRect(
                            x: wFrame.minX,
                            y: wFrame.maxY - CGFloat(tm.ptHeight),
                            width: CGFloat(tm.ptWidth),
                            height: CGFloat(tm.ptHeight)
                        )
                        if let slot = SurfaceSlot(frame: slotFrame, pixelWidth: tm.pixelWidth, pixelHeight: tm.pixelHeight, scale: CGFloat(tm.scale)) {
                            scrim.addSublayer(slot.layer); nodes.append(.table(w, slot))
                        }
                    case .arc:
                        let side = min(wFrame.width, wFrame.height)
                        let sq = CGRect(x: wFrame.midX - side / 2, y: wFrame.midY - side / 2, width: side, height: side)
                        let radius = max(4, (side / 2 - w.lineWidth) * w.radiusScale)
                        let center = CGPoint(x: side / 2, y: side / 2)
                        let startRad = CGFloat((w.sweep?.startDeg ?? 135) * .pi / 180)
                        let endRad = CGFloat((w.sweep?.endDeg ?? 405) * .pi / 180)
                        let path = CGMutablePath()
                        path.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: false)

                        let track = CAShapeLayer()
                        track.isGeometryFlipped = true
                        track.frame = sq; track.path = path; track.fillColor = nil
                        track.strokeColor = cgColor(w.secondaryColor ?? RGBA8(r: w.color.r, g: w.color.g, b: w.color.b, a: 48))
                        track.lineWidth = w.lineWidth; track.lineCap = .round; track.contentsScale = scale
                        if let d = w.dash { track.lineDashPattern = d.map { NSNumber(value: $0) } }
                        disableActions(track); scrim.addSublayer(track)

                        let sweep = CAShapeLayer()
                        sweep.isGeometryFlipped = true
                        sweep.frame = sq; sweep.path = path; sweep.fillColor = nil
                        sweep.strokeColor = cgColor(w.color)
                        sweep.lineWidth = w.lineWidth; sweep.lineCap = .round; sweep.strokeEnd = 0; sweep.contentsScale = scale
                        if let d = w.dash { sweep.lineDashPattern = d.map { NSNumber(value: $0) } }
                        disableActions(sweep); scrim.addSublayer(sweep)
                        nodes.append(.arc(w, track, sweep))
                    case .segments:
                        let count = max(1, w.columns)
                        let gap: CGFloat = 2.0
                        let segW = max(1, (wFrame.width - gap * CGFloat(count - 1)) / CGFloat(count))
                        let segRadius: CGFloat
                        switch pack.themeStyle.meterStyle {
                        case .lcarsPillBar: segRadius = min(3.5, segW * 0.35, wFrame.height * 0.4)
                        case .cartridgePips, .asciiBracket, .efisTape, .inspectionRuler: segRadius = 0
                        default: segRadius = 1.5
                        }
                        var segs: [CALayer] = []
                        for idx in 0..<count {
                            let seg = CALayer()
                            seg.frame = CGRect(x: wFrame.minX + CGFloat(idx) * (segW + gap), y: wFrame.minY, width: segW, height: wFrame.height)
                            seg.backgroundColor = cgColor(RGBA8(r: 255, g: 255, b: 255, a: 24))
                            seg.cornerRadius = segRadius
                            disableActions(seg)
                            scrim.addSublayer(seg); segs.append(seg)
                        }
                        nodes.append(.segments(w, segs))
                    case .matrix:
                        let rawPx = max(1.0, Double(wFrame.width * wFrame.height) * Double(scale * scale))
                        let mScale = rawPx > 380_000 ? max(0.25, CGFloat(Double(scale) * sqrt(380_000 / rawPx))) : scale
                        let pwPx = max(1, Int((wFrame.width * mScale).rounded()))
                        let phPx = max(1, Int((wFrame.height * mScale).rounded()))
                        if let slot = SurfaceSlot(frame: wFrame, pixelWidth: pwPx, pixelHeight: phPx, scale: mScale) {
                            scrim.addSublayer(slot.layer); nodes.append(.matrix(w, slot))
                        }
                    case .hazard:
                        let hz = CALayer()
                        hz.frame = wFrame
                        hz.contents = ChromeTemplates.shared.image(for: .hazard, color: w.color)
                        disableActions(hz); scrim.addSublayer(hz)
                        nodes.append(.hazard(w, hz))
                    case .atlas:
                        let mapPxW = min(520, max(64, Int(wFrame.width.rounded())))
                        let mapPxH = min(220, max(32, Int(wFrame.height.rounded())))
                        if let slot = SurfaceSlot(frame: wFrame, pixelWidth: mapPxW, pixelHeight: mapPxH, scale: 1.0) {
                            scrim.addSublayer(slot.layer); nodes.append(.atlas(w, slot))
                        }
                    }
                }
                panelNodes.append(PanelNode(base: p, chromeLayout: placed.chromeLayout, chromeView: chromeView, widgets: nodes))
            }
        }
    }

    func teardown() {
        window?.orderOut(nil)
        if window == nil {
            rootLayer.removeFromSuperlayer()
        }
        panelNodes.removeAll()
    }

    func exportPNG(to url: URL) throws {
        for node in panelNodes {
            for w in node.widgets {
                switch w {
                case .text(_, let slot), .table(_, let slot), .matrix(_, let slot), .atlas(_, let slot):
                    slot.materializeCGImage()
                case .plot(_, let slot, let axis, _):
                    slot.materializeCGImage()
                    axis?.materializeCGImage()
                case .arc, .segments, .hazard:
                    break
                }
            }
        }
        let root = rootLayer
        let wPt = max(1, Int(plan.windowBounds.width.rounded()))
        let hPt = max(1, Int(plan.windowBounds.height.rounded()))
        let outScale: CGFloat = 1.0
        let pxW = Int(CGFloat(wPt) * outScale)
        let pxH = Int(CGFloat(hPt) * outScale)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: pxW * 4,
            space: cs, bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "UnderlayScreenshot", code: 2)
        }
        // Subtle twilight gradient backdrop simulating a dark macOS desktop wallpaper.
        let colors = [
            CGColor(red: 0.08, green: 0.11, blue: 0.17, alpha: 1.0),
            CGColor(red: 0.15, green: 0.13, blue: 0.19, alpha: 1.0),
            CGColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1.0),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: CGFloat(pxH)),
                end: CGPoint(x: CGFloat(pxW), y: 0),
                options: []
            )
        }
        if let glow = CGGradient(
            colorsSpace: cs,
            colors: [
                CGColor(red: 0.36, green: 0.24, blue: 0.18, alpha: 0.38),
                CGColor(red: 0.08, green: 0.14, blue: 0.22, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            let center = CGPoint(x: CGFloat(pxW) * 0.72, y: CGFloat(pxH) * 0.36)
            ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(pxW) * 0.55, options: [])
        }
        ctx.saveGState()
        root.render(in: ctx)
        ctx.restoreGState()
        guard let cgImg = ctx.makeImage() else {
            throw NSError(domain: "UnderlayScreenshot", code: 3)
        }
        let rep = NSBitmapImageRep(cgImage: cgImg)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "UnderlayScreenshot", code: 4)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url, options: .atomic)
    }

    func advanceRules(for frame: RenderFrame, isPostPauseResume: Bool = false) {
        _ = evaluator.evaluate(
            rules: pack.rules,
            sampleMonotonicNs: frame.snapshot.monotonicNs,
            wallUnixSeconds: frame.snapshot.wallUnixSeconds,
            isPostPauseResume: isPostPauseResume
        ) {
            frame.resolveMetric($0)
        }
    }

    func render(
        frame: RenderFrame,
        evaluated evaluatedOverride: EvaluatedRules? = nil,
        quietMode: Bool = false,
        force: Bool = false
    ) -> Double? {
        guard !plan.panels.isEmpty else { return nil }
        let evaluated = evaluatedOverride ?? evaluator.evaluate(
            rules: pack.rules,
            sampleMonotonicNs: frame.snapshot.monotonicNs,
            wallUnixSeconds: frame.snapshot.wallUnixSeconds
        ) { frame.resolveMetric($0) }
        let q = frame.snapshot.quantized
        let coreSig = requiredGroups.contains(.perCore) ? frame.snapshot.cpu.perCoreBusy.map { Int(($0 * 16).rounded()) }.description : ""
        let procSig = requiredGroups.contains(.processes) ? (frame.snapshot.processes.map {
            let cpuList = $0.topCpu.prefix(10).map { "\($0.key.pid):\(Int($0.cpuPercent * 10)):\($0.footprintBytes / 1_048_576)" }.joined(separator: ",")
            let memList = $0.topMem.prefix(10).map { "\($0.key.pid):\($0.footprintBytes / 1_048_576)" }.joined(separator: ",")
            let wkList = $0.topWakeups.prefix(10).map { "\($0.key.pid):\(Int($0.pkgWakeupsPerSec.rounded())):\(Int($0.cpuPercent * 10))" }.joined(separator: ",")
            let diskList = $0.topDisk.prefix(10).map { "\($0.key.pid):\(Int($0.diskReadBytesPerSec / 1024)):\(Int($0.diskWriteBytesPerSec / 1024))" }.joined(separator: ",")
            let runList = frame.activeRunaways.map { "\($0.key.pid):\(formatRunawayTag($0)):\(Int($0.cpuPercent * 10)):\($0.footprintBytes / 1_048_576)" }.joined(separator: ",")
            return "\($0.status.freshness.rawValue)-\($0.isBaseline)-\($0.observedCount)-\($0.deniedCount)-\(Int($0.totalPkgWakeupsPerSec.rounded()))-\(Int(($0.otherCpuPercent ?? 0) * 10))-\(cpuList)-\(memList)-\(wkList)-\(diskList)-\(runList)"
        } ?? "none") : ""
        let diskSig = requiredGroups.contains(.storage) ? (frame.snapshot.storage.map {
            let rK = Int(($0.readBytesPerSec / 1024).rounded())
            let wK = Int(($0.writeBytesPerSec / 1024).rounded())
            let rI = Int($0.readIOPS.rounded())
            let wI = Int($0.writeIOPS.rounded())
            let freeB = $0.freeBytes / 104_857_600
            let usedB = $0.usedBytes / 104_857_600
            let purgeB = $0.purgeableBytes.map { Int64($0 / 104_857_600) } ?? -1
            let usedPct = Int(($0.usedFraction * 100).rounded())
            return "\($0.status.freshness.rawValue)-\($0.isIOBaseline)-\($0.ioAvailable)-\($0.spaceAvailable)-\($0.headroom?.rawValue ?? -1)-\($0.volumeName)-\(rK)-\(wK)-\(rI)-\(wI)-\(freeB)-\(usedB)-\(purgeB)-\(usedPct)"
        } ?? "none") : ""
        let powerSig = requiredGroups.contains(.power) ? (frame.snapshot.power.map {
            let battPct = $0.batteryFraction.map { Int(($0 * 100).rounded()) } ?? -1
            let healthPct = $0.batteryHealthFraction.map { Int(($0 * 100).rounded()) } ?? -1
            let etaMin = $0.timeRemainingSeconds.map { Int(($0 / 60.0).rounded()) } ?? -1
            let bw = $0.batteryWatts.map { Int(($0 * 10).rounded()) } ?? Int.min
            let sw = $0.systemWatts.map { Int(($0 * 10).rounded()) } ?? -1
            let aw = $0.adapterWatts.map { Int(($0 * 10).rounded()) } ?? -1
            let locks = $0.sleepAssertions.map {
                let ageBucket: Int
                if let age = $0.ageSeconds {
                    ageBucket = age < 60 ? Int(age.rounded(.down)) : (60 + Int(age / 60))
                } else {
                    ageBucket = -1
                }
                return "\($0.pid):\($0.scope.rawValue):\($0.assertionName):\(ageBucket)"
            }.joined(separator: ",")
            return "\($0.status.freshness.rawValue)-\($0.source.rawValue)-\($0.hasBattery)-\($0.isCharging)-\($0.isCharged)-\($0.isLowPowerMode)-\($0.thermalLevel.rawValue)-\(battPct)-\(healthPct)-\($0.cycleCount ?? -1)-\(etaMin)-\(bw)-\(sw)-\(aw)-\($0.assertionsAvailable)-\($0.totalSleepAssertionCount)-\(locks)"
        } ?? "none") : ""
        let aiSig = requiredGroups.contains(.aiQuotas) ? (frame.snapshot.aiQuotas.map {
            func safeBucket(_ v: Double?, scale: Double = 1.0, maxVal: Double = 1e12) -> Int {
                guard let v, v.isFinite, v >= 0, v < maxVal else { return -1 }
                let scaled = (v * scale).rounded()
                guard scaled.isFinite, scaled >= 0, scaled < Double(Int.max / 2) else { return -1 }
                return Int(scaled)
            }
            let costCents = safeBucket($0.todayCostUsd, scale: 100.0, maxVal: 1e7)
            let tokK = safeBucket($0.todayTokens, scale: 1.0 / 1000.0, maxVal: 1e15)
            let cachePct = safeBucket($0.cacheHitFraction, scale: 100.0, maxVal: 2.0)
            let ageMin = safeBucket($0.feedAgeSeconds, scale: 1.0 / 60.0, maxVal: 1e12)
            let rows = $0.providers.map { p in
                let used = Int((p.usedFraction * 100).rounded())
                let elap = p.elapsedFraction.map { Int(($0 * 100).rounded()) } ?? -1
                let wk = p.weeklyUsedFraction.map { Int(($0 * 100).rounded()) } ?? -1
                let rstMin = safeBucket(p.resetInSeconds, scale: 1.0 / 60.0, maxVal: 1e12)
                let remCents = safeBucket(p.remainingUsd, scale: 100.0, maxVal: 1e7)
                return "\(p.id):\(p.name):\(p.window):\(p.status.rawValue):\(used):\(elap):\(wk):\(rstMin):\(remCents):\(p.resetLabel ?? "")"
            }.joined(separator: ",")
            return "\($0.status.freshness.rawValue)-\($0.burnState.rawValue)-\($0.errorReason ?? "")-\(costCents)-\(tokK)-\(cachePct)-\(ageMin)-\(rows)"
        }.map { "\(frame.aiQuotasDisplay.rawValue)-\($0)" } ?? "\(frame.aiQuotasDisplay.rawValue)-none") : ""
        let routeSig = requiredGroups.contains(.networkRoute) ? (frame.snapshot.networkRoute.map {
            let rttTenth = $0.rttMs.map { ($0.isFinite && $0 >= 0 && $0 < 1e7) ? Int(($0 * 10).rounded()) : -1 } ?? -1
            let jitTenth = $0.jitterMs.map { ($0.isFinite && $0 >= 0 && $0 < 1e7) ? Int(($0 * 10).rounded()) : -1 } ?? -1
            let lossPct = $0.lossFraction.map { Int(($0 * 100).rounded()) } ?? -1
            let errRate = $0.isErrorBaseline ? -1 : Int(($0.errorsPerSec * 10).rounded())
            let sRx = $0.sessionRxBytes / 1_048_576
            let sTx = $0.sessionTxBytes / 1_048_576
            return "\($0.status.freshness.rawValue)-\($0.linkState.rawValue)-\($0.interfaceName)-\($0.hardwareKind)-\($0.mtu ?? 0)-\(Int(($0.linkSpeedMbps ?? 0).rounded()))-\($0.gateway ?? "")-\($0.primaryDns ?? "")-\($0.dnsCount)-\($0.hasProxy)-\($0.tunnelMode.rawValue)-\($0.vpnInterface ?? "")-\($0.vpnServiceName ?? "")-\($0.vpnCount)-\(errRate)-\(sRx)-\(sTx)-\($0.rttFreshness.rawValue)-\(rttTenth)-\(jitTenth)-\(lossPct)-\($0.rttTarget ?? "")"
        } ?? "none") : ""
        let agentSig = requiredGroups.contains(.codingAgents) ? (frame.snapshot.codingAgents.map {
            let rows = $0.agents.map { a in
                "\(a.key.pid):\(a.agent.rawValue):\(a.instanceCount):\(a.worktree):\(a.state.rawValue):\(a.source.rawValue):\(a.hookToolName ?? ""):\(Int(a.cpuPercent.rounded())):\(a.footprintBytes / 1_048_576)"
            }.joined(separator: ",")
            return "\($0.status.freshness.rawValue)-\($0.feedFreshness.rawValue)-\($0.fleetState.rawValue)-\($0.totalAgentCount)-\($0.activeCount)-\($0.waitingCount)-\($0.stalledCount)-\($0.approvalCount)-\($0.errorCount)-\(Int(($0.totalBusyCores * 10).rounded()))-\($0.totalFootprintBytes / 1_048_576)-\(rows)"
        } ?? "none") : ""
        let devSig = requiredGroups.contains(.devPulse) ? (frame.snapshot.devPulse.map {
            let rows = $0.builds.map { b -> String in
                let elapBucket: Int
                if b.elapsedSeconds.isFinite && b.elapsedSeconds >= 0 && b.elapsedSeconds < 1e9 {
                    let secs = Int(b.elapsedSeconds.rounded(.down))
                    elapBucket = secs < 3_600 ? secs : (3_600 + secs / 60)
                } else {
                    elapBucket = -1
                }
                return "\(b.toolchain):\(b.repo):\(b.workerCount):\(b.state.rawValue):\(Int(b.cpuPercent.rounded())):\(b.footprintBytes / 1_048_576):\(elapBucket)"
            }.joined(separator: ",")
            let cMem = $0.containerMemBytes.map { Int64($0 / 10_485_760) } ?? -1
            return "\($0.status.freshness.rawValue)-\($0.buildState.rawValue)-\($0.totalBuildJobs)-\(Int(($0.totalBuildBusyCores * 10).rounded()))-\($0.feedFreshness.rawValue)-\($0.containerRuntime ?? "")-\($0.runningContainers ?? -1)-\(cMem)-\($0.worktreeCount ?? -1)-\($0.dirtyWorktreeCount ?? -1)-\(rows)"
        } ?? "none") : ""
        let portsSig = requiredGroups.contains(.devPorts) ? (frame.snapshot.devPorts.map {
            let rows = $0.listeners.map { l in
                "\(l.pid):\(l.port):\(l.processName):\(l.bindLabel):\(l.clientCount):\(l.footprintBytes / 1_048_576)"
            }.joined(separator: ",")
            return "\($0.status.freshness.rawValue)-\($0.state.rawValue)-\($0.totalListenerCount)-\($0.lanExposedCount)-\($0.totalClientCount)-\($0.truncated)-\(rows)"
        } ?? "none") : ""
        let atlasSig = requiredGroups.contains(.egressAtlas) ? (frame.snapshot.egressAtlas.map {
            let rows = $0.flows.map { f in
                "\(f.processName):\(f.remoteAddress):\(f.remotePort):\(f.transport.rawValue):\(f.region.rawValue):\(f.flowCount):\(f.isAnomalous)"
            }.joined(separator: ",")
            let regs = $0.regions.map { r in
                "\(r.region.rawValue):\(r.flowCount):\(r.anomalyCount)"
            }.joined(separator: ",")
            return "\($0.status.freshness.rawValue)-\($0.state.rawValue)-\($0.totalFlowCount)-\($0.uniqueEndpointCount)-\($0.regionCount)-\($0.anomalyCount)-\($0.truncated)-\(regs)-\(rows)"
        } ?? "none") : ""
        let hasSeries = panelNodes.contains { $0.widgets.contains { if case .plot = $0 { return true }; return false } }
        let seriesSig = hasSeries ? "\(frame.snapshot.monotonicNs / 100_000_000)" : ""
        let memSig = "\(frame.snapshot.memory.appBytes / 100_000_000)-\(frame.snapshot.memory.wiredBytes / 100_000_000)-\(frame.snapshot.memory.compressedBytes / 100_000_000)-\(frame.snapshot.memory.swapUsedBytes / 100_000_000)"
        let cpuSub = "\(Int((frame.snapshot.cpu.user * 100).rounded()))-\(Int((frame.snapshot.cpu.system * 100).rounded()))"
        let sig = "\(q.cpuPercent)-\(cpuSub)-\(q.memoryPercent)-\(q.memoryPressure.rawValue)-\(q.networkInterface)-\(q.rxKBPerSec)-\(q.txKBPerSec)-\(Int(frame.snapshot.host.load1m * 100))-\(Int(frame.snapshot.host.uptimeSeconds / 60))-\(memSig)-\(coreSig)-\(procSig)-\(powerSig)-\(diskSig)-\(aiSig)-\(routeSig)-\(agentSig)-\(devSig)-\(portsSig)-\(atlasSig)-\(seriesSig)"
        let visualState = evaluated.visualState
        guard force || sig != lastSignature || visualState != lastEvaluatedVisualState || quietMode != lastQuietMode else { return nil }

        let start = DispatchTime.now().uptimeNanoseconds

        withDisabledActions {
            var widgetIndex = 0
            defer { currentThemeStyle = pack.themeStyle }
            for pNode in panelNodes {
                let rawEff = evaluated.effectivePanel(pNode.base)
                let panelAttention = evaluated.attention(for: pNode.base.id)
                let isPanelQuiet = quietMode && panelAttention == .nominal && rawEff == pNode.base
                let activeStyle = isPanelQuiet ? quietThemeStyle : pack.themeStyle
                currentThemeStyle = activeStyle
                let eff = isPanelQuiet ? pack.themeStyle.quietedPanel(rawEff, quietPalette: quietThemeStyle.palette) : rawEff
                pNode.chromeView.apply(effectivePanel: eff, palette: activeStyle.palette)

                let ruleAccentOverride: RGBA8? = (rawEff.accent != pNode.base.accent) ? rawEff.accent : nil
                func resolveWidgetPrimary(_ widgetColor: RGBA8) -> RGBA8? {
                    if let ruleAccent = ruleAccentOverride { return ruleAccent }
                    guard isPanelQuiet else { return nil }
                    if widgetColor == pNode.base.accent { return eff.accent }
                    return pack.themeStyle.quietedColor(widgetColor, quietPalette: quietThemeStyle.palette)
                }
                func resolveWidgetSecondary(_ secondary: RGBA8?, fallback: RGBA8) -> RGBA8 {
                    guard let explicit = secondary else { return fallback }
                    guard isPanelQuiet else { return explicit }
                    return pack.themeStyle.quietedColor(explicit, quietPalette: quietThemeStyle.palette)
                }

                for node in pNode.widgets {
                    defer { widgetIndex += 1 }
                    switch node {
                    case .text(let w, let slot):
                        guard let tmpl = w.template else { continue }
                        let rendered = tmpl.render { frame.resolveMetric($0) }
                        let color: RGBA8
                        if w.color == pNode.base.accent {
                            color = ruleAccentOverride ?? (isPanelQuiet ? eff.accent : w.color)
                        } else if isPanelQuiet && w.color == pack.themeStyle.palette.ink {
                            color = activeStyle.palette.ink
                        } else if isPanelQuiet && w.color == pack.themeStyle.palette.muted {
                            color = activeStyle.palette.muted
                        } else if isPanelQuiet {
                            color = pack.themeStyle.quietedColor(w.color, quietPalette: quietThemeStyle.palette)
                        } else {
                            color = w.color
                        }
                        if !force, let prev = lastText[widgetIndex],
                           prev.0 == rendered && prev.1 == color && prev.2 == eff.accent && prev.3 == isPanelQuiet { continue }
                        lastText[widgetIndex] = (rendered, color, eff.accent, isPanelQuiet)
                        renderThemedText(widget: w, slot: slot, rendered: rendered, color: color, panelAccent: eff.accent, chromeLayout: pNode.chromeLayout)

                    case .plot(let w, let plotSlot, let axisSlot, let axisState):
                        let secColor = resolveWidgetSecondary(w.secondaryColor, fallback: RGBA8(r: 245, g: 158, b: 11))
                        renderPlot(widget: w, plotSlot: plotSlot, axisSlot: axisSlot, axisState: axisState, frame: frame, accentOverride: resolveWidgetPrimary(w.color), secondaryColor: secColor, isQuiet: isPanelQuiet)

                    case .arc(let w, let track, let sweep):
                        guard let metric = w.bind.first, case .number(let n) = frame.resolveMetric(metric) else { continue }
                        let clamped = min(1, max(0, n))
                        sweep.strokeEnd = CGFloat((clamped * 200).rounded() / 200)
                        let arcPrimary = resolveWidgetPrimary(w.color) ?? w.color
                        sweep.strokeColor = cgColor(arcPrimary)
                        let trackColor = resolveWidgetSecondary(
                            w.secondaryColor,
                            fallback: RGBA8(r: arcPrimary.r, g: arcPrimary.g, b: arcPrimary.b, a: 48)
                        )
                        track.strokeColor = cgColor(trackColor)

                    case .segments(let w, let segs):
                        guard let metric = w.bind.first else { continue }
                        let pal = themeStyle.palette
                        let primary = resolveWidgetPrimary(w.color) ?? w.color
                        let offColor = cgColor(RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 22))
                        if metric == .memorySegments {
                            let m = frame.snapshot.memory
                            let total = Double(max(1, m.totalBytes))
                            let appEnd = Int((Double(m.appBytes) / total * Double(segs.count)).rounded())
                            let wirEnd = appEnd + Int((Double(m.wiredBytes) / total * Double(segs.count)).rounded())
                            let cmpEnd = wirEnd + Int((Double(m.compressedBytes) / total * Double(segs.count)).rounded())
                            let cApp = cgColor(primary)
                            let cWir = cgColor(resolveWidgetSecondary(w.secondaryColor, fallback: pal.sky))
                            let cCmp = cgColor(pal.violet)
                            for (i, seg) in segs.enumerated() {
                                if i < appEnd { seg.backgroundColor = cApp }
                                else if i < wirEnd { seg.backgroundColor = cWir }
                                else if i < cmpEnd { seg.backgroundColor = cCmp }
                                else { seg.backgroundColor = offColor }
                            }
                        } else if metric == .diskSegments {
                            if let d = frame.snapshot.storage, d.status.freshness != .unavailable, d.spaceAvailable, d.totalBytes > 0 {
                                let total = Double(d.totalBytes)
                                let usedEnd = Int((Double(d.usedBytes) / total * Double(segs.count)).rounded())
                                let cUsed = cgColor(primary)
                                if d.purgeableBytes != nil {
                                    let nonPurgeEnd = min(usedEnd, Int((Double(d.nonPurgeableUsedBytes) / total * Double(segs.count)).rounded()))
                                    let cPurge = cgColor(resolveWidgetSecondary(w.secondaryColor, fallback: pal.warn))
                                    for (i, seg) in segs.enumerated() {
                                        if i < nonPurgeEnd { seg.backgroundColor = cUsed }
                                        else if i < usedEnd { seg.backgroundColor = cPurge }
                                        else { seg.backgroundColor = offColor }
                                    }
                                } else {
                                    for (i, seg) in segs.enumerated() {
                                        seg.backgroundColor = i < usedEnd ? cUsed : offColor
                                    }
                                }
                            } else {
                                for seg in segs { seg.backgroundColor = offColor }
                            }
                        } else if case .number(let val) = frame.resolveMetric(metric) {
                            let lit = Int((min(1, max(0, val)) * Double(segs.count)).rounded())
                            let hot = resolveWidgetSecondary(w.secondaryColor, fallback: pal.warn)
                            for (i, seg) in segs.enumerated() {
                                if i < lit {
                                    let frac = Double(i) / Double(max(1, segs.count - 1))
                                    seg.backgroundColor = cgColor(blendColor(primary, hot, t: frac > 0.7 ? (frac - 0.7) / 0.3 : 0))
                                } else {
                                    seg.backgroundColor = offColor
                                }
                            }
                        }

                    case .matrix(let w, let slot):
                        renderThemedCoreMatrix(widget: w, slot: slot, cores: frame.snapshot.cpu.perCoreBusy, accentOverride: resolveWidgetPrimary(w.color))

                    case .table(let w, let slot):
                        let tableAccent = resolveWidgetSecondary(w.secondaryColor, fallback: eff.accent)
                        renderTable(widget: w, slot: slot, frame: frame, panelAccent: tableAccent)

                    case .hazard(let w, let layer):
                        switch w.bind.first {
                        case .procSentinelState:
                            let state = frame.sentinelStateLabel
                            layer.isHidden = (state != "RUNAWAY" && state != "WAKEUPS")
                        case .powerThermalState:
                            let state = frame.powerThermalStateLabel
                            layer.isHidden = (state != "SERIOUS" && state != "CRITICAL")
                        case .diskHeadroomState:
                            let state = frame.diskHeadroomStateLabel
                            layer.isHidden = (state != "LOW" && state != "CRITICAL")
                        case .aiQuotaState:
                            let state = frame.aiQuotaStateLabel
                            layer.isHidden = (state != "HOT" && state != "CRITICAL")
                        case .netLinkState:
                            let state = frame.netLinkStateLabel
                            layer.isHidden = (state != "DEGRADED" && state != "OFFLINE")
                        case .procAgentState:
                            let state = frame.procAgentStateLabel
                            layer.isHidden = (state != "STALLED")
                        case .devBuildState:
                            let state = frame.devBuildStateLabel
                            layer.isHidden = (state != "HOT")
                        case .netListenerState:
                            let state = frame.netListenerStateLabel
                            layer.isHidden = (state != "EXPOSED")
                        case .netEgressState:
                            let state = frame.netEgressStateLabel
                            layer.isHidden = (state != "ANOMALY")
                        case .memoryPressure, nil:
                            let p = frame.snapshot.memory.pressure
                            layer.isHidden = (p != .warning && p != .critical)
                        default:
                            layer.isHidden = true
                        }

                    case .atlas(let w, let slot):
                        renderThemedAtlas(widget: w, slot: slot, frame: frame, accentOverride: resolveWidgetPrimary(w.color), worldLandPoints: Self.worldLandPoints)
                    }
                }
            }
        }

        lastSignature = sig
        lastEvaluatedVisualState = visualState
        lastQuietMode = quietMode
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
    }

    private func renderPlot(
        widget w: CompiledWidget, plotSlot: SurfaceSlot, axisSlot: SurfaceSlot?,
        axisState: PlotAxisState, frame: RenderFrame, accentOverride: RGBA8?, secondaryColor: RGBA8, isQuiet: Bool
    ) {
        let primary = accentOverride ?? w.color
        let secondary = secondaryColor
        let style = w.style ?? (w.kind == .trace ? .line : .braille)
        let maxSamples = min(256, max(48, w.columns))
        let isSignedWatts = (w.bind.count == 1 && w.bind[0] == .powerWattsHistory)
        let isSystemWatts = !isSignedWatts && w.bind.contains(.powerSystemWattsHistory)
        let isWatts = isSignedWatts || isSystemWatts
        let isMs = w.bind.contains { $0.seriesUnit == .milliseconds }
        let isMirror = (style == .mirror && w.bind.count == 2) || isSignedWatts
        let isRate = w.bind.contains { $0.seriesUnit == .bytesPerSec }
        let deadband = isRate ? 128.0 : 0.0

        let rxSeries: [Double]
        let txSeries: [Double]
        if isSignedWatts {
            let signed = Array(frame.resolveSeries(.powerWattsHistory).suffix(maxSamples))
            rxSeries = signed.map { max(0, $0) }
            txSeries = signed.map { max(0, -$0) }
        } else {
            rxSeries = w.bind.first.map { Array(frame.resolveSeries($0).suffix(maxSamples)) } ?? []
            txSeries = w.bind.count > 1 ? Array(frame.resolveSeries(w.bind[1]).suffix(maxSamples)) : []
        }
        let maxV: Double
        if isRate || isWatts || isMs {
            let peak = max(rxSeries.max() ?? 0, txSeries.max() ?? 0)
            maxV = axisState.scale.update(visiblePeak: peak, nowNs: frame.snapshot.monotonicNs)
        } else {
            maxV = 1.0
        }

        plotSlot.drawCGAndPresent { ctx, pw, ph in
            self.renderThemedPlotBody(
                ctx: ctx, pw: pw, ph: ph, widget: w,
                rxSeries: rxSeries, txSeries: txSeries,
                maxSamples: maxSamples, maxV: maxV, deadband: deadband,
                isMirror: isMirror, isSignedWatts: isSignedWatts, isRate: isRate,
                primary: primary, secondary: secondary, frame: frame
            )
        }

        if let axisSlot {
            func ratePrefix(_ id: MetricID?) -> String {
                switch id {
                case .networkRxHistory: return "DN "
                case .networkTxHistory: return "UP "
                case .diskReadHistory: return "R "
                case .diskWriteHistory: return "W "
                default: return ""
                }
            }
            let bindTag = w.bind.map(\.rawValue).joined(separator: ",")
            let qTag = isQuiet ? "q" : "v"
            let modeKey = "\(qTag)-" + (isSignedWatts ? "wm-\(Int(maxV))" : (isSystemWatts ? (isMirror ? "w2m-\(Int(maxV))" : "ws-\(Int(maxV))") : (isMs ? (isMirror ? "msm-\(Int(maxV))" : "ms-\(Int(maxV))") : (isRate ? (isMirror ? "rm-\(bindTag)-\(Int(maxV))" : "rs-\(bindTag)-\(Int(maxV))") : (isMirror ? "pm" : "ps")))))
            if axisState.lastAxisKey != modeKey {
                axisState.lastAxisKey = modeKey
                let atlas = GlyphAtlasCache.shared.atlas(size: 9.5, scale: axisSlot.scale, fontStyle: themeStyle.bodyFont)
                let muted = themeStyle.palette.muted
                let topLabel: String
                let midLabel: String
                let botLabel: String
                if isSignedWatts {
                    topLabel = "+\(SteppedRateScale.shortWattLabel(maxV))"
                    midLabel = "0W"
                    botLabel = "-\(SteppedRateScale.shortWattLabel(maxV))"
                } else if isSystemWatts {
                    if isMirror {
                        topLabel = SteppedRateScale.shortWattLabel(maxV)
                        midLabel = "0W"
                        botLabel = SteppedRateScale.shortWattLabel(maxV)
                    } else {
                        topLabel = SteppedRateScale.shortWattLabel(maxV)
                        midLabel = SteppedRateScale.shortWattLabel(maxV * 0.5)
                        botLabel = "0W"
                    }
                } else if isMirror {
                    if isRate {
                        let p0 = ratePrefix(w.bind.first)
                        let p1 = ratePrefix(w.bind.count > 1 ? w.bind[1] : nil)
                        topLabel = "\(p0)\(SteppedRateScale.shortLabel(maxV))"
                        midLabel = "0"
                        botLabel = "\(p1)\(SteppedRateScale.shortLabel(maxV))"
                    } else if isMs {
                        topLabel = SteppedRateScale.shortMsLabel(maxV)
                        midLabel = "0ms"
                        botLabel = SteppedRateScale.shortMsLabel(maxV)
                    } else {
                        topLabel = "100%"
                        midLabel = "0"
                        botLabel = "100%"
                    }
                } else if isMs {
                    topLabel = SteppedRateScale.shortMsLabel(maxV)
                    midLabel = SteppedRateScale.shortMsLabel(maxV * 0.5)
                    botLabel = "0ms"
                } else if isRate {
                    topLabel = SteppedRateScale.shortLabel(maxV)
                    midLabel = SteppedRateScale.shortLabel(maxV * 0.5)
                    botLabel = "0"
                } else {
                    topLabel = "100%"
                    midLabel = "50%"
                    botLabel = "0%"
                }
                axisSlot.drawAndPresent { ptr, bpr in
                    func drawRight(_ text: String, y: Int) {
                        let tw = atlas.measureWidth(text)
                        let x = max(2, axisSlot.width - tw - 2)
                        atlas.drawText(text, x: x, y: max(0, min(axisSlot.height - atlas.cellH, y)), color: muted, into: ptr, bufW: axisSlot.width, bufH: axisSlot.height, bytesPerRow: bpr)
                    }
                    drawRight(topLabel, y: 0)
                    drawRight(midLabel, y: (axisSlot.height - atlas.cellH) / 2)
                    drawRight(botLabel, y: axisSlot.height - atlas.cellH)
                }
            }
        }
    }

    private func renderTable(widget w: CompiledWidget, slot: SurfaceSlot, frame: RenderFrame, panelAccent: RGBA8) {
        let s = slot.scale
        let bodyFont = themeStyle.bodyFont
        let pal = themeStyle.palette
        let atlas = GlyphAtlasCache.shared.atlas(size: CGFloat(w.fontSize), scale: s, fontStyle: bodyFont)
        let hdrAtlas = GlyphAtlasCache.shared.atlas(size: max(9.5, CGFloat(w.fontSize) - 1.5), scale: s, fontStyle: bodyFont, bold: true)
        let pillAtlas = GlyphAtlasCache.shared.atlas(size: max(9.0, CGFloat(w.fontSize) - 1.5), scale: s, fontStyle: bodyFont, bold: themeStyle.pillStyle == .lcarsPill || themeStyle.pillStyle == .crtReverseVideo)
        let normalInk = (w.color == pack.themeStyle.palette.ink) ? pal.ink : w.color
        let mutedInk = pal.muted
        let dividerCol = RGBA8(r: pal.hairline.r, g: pal.hairline.g, b: pal.hairline.b, a: max(32, min(140, pal.hairline.a)))
        let accent = panelAccent

        let projected = TableProjector.project(widget: w, availableWidthPt: Double(slot.width) / Double(s), frame: frame)
        let leftPad = max(2, Int((4 * s).rounded()))
        let usableW = max(1, slot.width - leftPad)
        let desiredGap = max(4, Int((6 * s).rounded()))
        let gapSlots = max(0, projected.columns.count - 1)
        let colGap = gapSlots > 0 ? min(desiredGap, max(0, (usableW - projected.columns.count) / gapSlots)) : 0
        let colWidths = TableProjector.resolveColumnPixelWidths(columns: projected.columns, totalPx: usableW, gapPx: colGap, scale: Double(s))
        var colXs: [Int] = []
        var cursorX = leftPad
        for width in colWidths {
            colXs.append(cursorX)
            cursorX += width + colGap
        }

        slot.drawAndPresent { ptr, bpr in
            // Row 0: Pixel-aligned headers matching column spans + 1px divider
            for (ci, col) in projected.columns.enumerated() where ci < colWidths.count {
                let colX = colXs[ci]
                let colW = colWidths[ci]
                let maxChars = max(1, colW / hdrAtlas.cellW)
                let label = col.label.truncated(to: maxChars)
                let lw = label.unicodeScalars.count * hdrAtlas.cellW
                let lx: Int
                switch col.align {
                case .leading: lx = colX
                case .center: lx = colX + max(0, (colW - lw) / 2)
                case .trailing: lx = colX + max(0, colW - lw)
                }
                hdrAtlas.drawText(label, x: lx, y: 0, color: mutedInk, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
            }
            let rowLayout = TableProjector.computeRowLayout(
                slotPixelHeight: slot.height,
                scale: Double(s),
                rows: w.rows,
                hdrCellHeightPx: hdrAtlas.cellH,
                bodyCellHeightPx: atlas.cellH
            )
            let divY = rowLayout.divY
            fillRectBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: 0, y: divY, w: slot.width, h: max(1, Int(s * 0.5)), color: dividerCol)

            let bodyTop = rowLayout.bodyTop
            let rowH = rowLayout.rowHeightPx
            let barW = max(2, Int((2.0 * s).rounded()))
            let pillPadX = max(3, Int((4 * s).rounded()))
            let pillH = min(rowH - max(1, Int(s)), pillAtlas.cellH + max(2, Int((2 * s).rounded())))

            if projected.rows.isEmpty {
                if let msg = projected.statusMessage {
                    let okTag: String? = (projected.statusTone == .ok)
                        ? (msg.hasPrefix("NOMINAL") ? "NOMINAL" : (msg.hasPrefix("CLEAR") ? "CLEAR" : nil))
                        : nil
                    if let okTag {
                        let pillW = pillAtlas.measureWidth(okTag) + pillPadX * 2
                        let py = bodyTop + max(0, (rowH - pillH) / 2)
                        drawThemedPill(text: okTag, tone: .ok, normalInk: normalInk, accent: accent, colX: leftPad, colW: pillW, align: .leading, y: py, height: pillH, atlas: pillAtlas, padX: pillPadX, into: ptr, bufW: slot.width, bufH: slot.height, bpr: bpr)
                        let rest = msg.dropFirst(okTag.count).trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
                        if !rest.isEmpty {
                            let rx = leftPad + pillW + max(6, Int(8 * s))
                            let ty = bodyTop + max(0, (rowH - atlas.cellH) / 2)
                            let remChars = max(1, (slot.width - rx) / atlas.cellW)
                            atlas.drawText(rest.truncated(to: remChars), x: rx, y: ty, color: mutedInk, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        }
                    } else {
                        let col = projected.statusTone == .warning ? themedTonePalette(.warning, normalInk: normalInk, accent: accent).text : mutedInk
                        let ty = bodyTop + max(0, (rowH - atlas.cellH) / 2)
                        atlas.drawText(msg.truncated(to: max(1, usableW / atlas.cellW)), x: leftPad, y: ty, color: col, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                    }
                }
                return
            }

            var drawnRows = 0
            var unplacedHeaderBadge: ProjectedBadge? = nil
            for (idx, row) in projected.rows.prefix(w.rows).enumerated() {
                let rowTop = bodyTop + idx * rowH
                if rowTop + atlas.cellH > slot.height { break }
                drawnRows += 1
                let textY = rowTop + max(0, (rowH - atlas.cellH) / 2)
                if let hl = row.highlightTone {
                    let pal = themedTonePalette(hl, normalInk: normalInk, accent: accent)
                    let bgH = min(slot.height - rowTop, rowH - max(1, Int(s)))
                    fillRectBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: 0, y: rowTop, w: slot.width, h: bgH, color: pal.fill)
                    fillRectBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: 0, y: rowTop, w: barW, h: bgH, color: pal.text)
                }
                let badgeGap = max(4, Int(5 * s))
                let badgeColIdx: Int?
                if let badge = row.inlineBadge {
                    let badgeW = pillAtlas.measureWidth(badge.text) + pillPadX * 2
                    let effectiveWidths = colWidths.enumerated().map { ci, cw -> Int in
                        let colX = colXs[ci]
                        let cellX = (ci == 0 && row.highlightTone != nil) ? max(colX, barW + max(3, Int(4 * s))) : colX
                        return max(1, colX + cw - cellX)
                    }
                    if w.rows <= 1 {
                        // Single-row table-wide status badge (e.g. PARTIAL) may migrate to the widest .text column or header bar.
                        let chosen = TableProjector.inlineBadgeColumnIndex(
                            columns: projected.columns, colWidths: effectiveWidths,
                            badgeWidthPx: badgeW, gapPx: badgeGap, minTextPx: atlas.cellW * 3
                        )
                        badgeColIdx = chosen
                        if chosen == nil && unplacedHeaderBadge == nil {
                            unplacedHeaderBadge = badge
                        }
                    } else if !projected.columns.isEmpty, !effectiveWidths.isEmpty,
                              projected.columns[0].kind == .text,
                              effectiveWidths[0] >= badgeW + badgeGap + atlas.cellW * 3 {
                        // Multi-row per-row badges stay bound to their owning row's primary column.
                        badgeColIdx = 0
                    } else {
                        badgeColIdx = nil
                    }
                } else {
                    badgeColIdx = nil
                }

                for (ci, cell) in row.cells.enumerated() where ci < colWidths.count {
                    let colX = colXs[ci]
                    let colW = colWidths[ci]
                    let cellX = (ci == 0 && row.highlightTone != nil) ? max(colX, barW + max(3, Int(4 * s))) : colX
                    let effW = max(1, colX + colW - cellX)

                    if cell.kind == .pill {
                        let py = rowTop + max(0, (rowH - pillH) / 2)
                        drawThemedPill(text: cell.text, tone: cell.tone, normalInk: normalInk, accent: accent, colX: cellX, colW: effW, align: cell.align, y: py, height: pillH, atlas: pillAtlas, padX: pillPadX, into: ptr, bufW: slot.width, bufH: slot.height, bpr: bpr)
                    } else if cell.kind == .meter {
                        drawThemedMeter(cell: cell, normalInk: normalInk, accent: accent, colX: cellX, colW: effW, rowTop: rowTop, rowH: rowH, scale: s, into: ptr, bufW: slot.width, bufH: slot.height, bpr: bpr)
                    } else if ci == badgeColIdx, let badge = row.inlineBadge {
                        let badgeW = pillAtlas.measureWidth(badge.text) + pillPadX * 2
                        let nameBudget = max(atlas.cellW, effW - badgeW - badgeGap)
                        let clippedName = cell.text.truncated(to: max(1, nameBudget / atlas.cellW))
                        let ink = row.isMuted ? mutedInk : themedTonePalette(cell.tone, normalInk: normalInk, accent: accent).text
                        atlas.drawText(clippedName, x: cellX, y: textY, color: ink, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        let bx = cellX + atlas.measureWidth(clippedName) + badgeGap
                        let py = rowTop + max(0, (rowH - pillH) / 2)
                        drawThemedPill(text: badge.text, tone: badge.tone, normalInk: normalInk, accent: accent, colX: bx, colW: max(1, cellX + effW - bx), align: .leading, y: py, height: pillH, atlas: pillAtlas, padX: pillPadX, into: ptr, bufW: slot.width, bufH: slot.height, bpr: bpr)
                    } else {
                        let clipped = cell.text.truncated(to: max(1, effW / atlas.cellW))
                        let tw = atlas.measureWidth(clipped)
                        let tx: Int
                        switch cell.align {
                        case .leading: tx = cellX
                        case .center: tx = cellX + max(0, (effW - tw) / 2)
                        case .trailing: tx = cellX + max(0, effW - tw)
                        }
                        let ink = row.isMuted ? mutedInk : themedTonePalette(cell.tone, normalInk: normalInk, accent: accent).text
                        atlas.drawText(clipped, x: tx, y: textY, color: ink, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                    }
                }
            }

            if let footer = projected.statusMessage, drawnRows < w.rows {
                let rowTop = bodyTop + drawnRows * rowH
                if rowTop + atlas.cellH <= slot.height {
                    let ty = rowTop + max(0, (rowH - atlas.cellH) / 2)
                    let col = themedTonePalette(projected.statusTone, normalInk: normalInk, accent: accent).text
                    atlas.drawText(footer.truncated(to: max(1, usableW / atlas.cellW)), x: leftPad, y: ty, color: col, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                }
            } else if w.rows <= 1, let hdrBadge = unplacedHeaderBadge {
                // Ultra-narrow 1-row table fallback: clear trailing header strip so header text never bleeds through.
                let bw = pillAtlas.measureWidth(hdrBadge.text) + pillPadX * 2
                let bx = max(leftPad, slot.width - bw - max(2, Int(2 * s)))
                let hdrPillH = min(divY, pillAtlas.cellH + max(1, Int(s)))
                let clearX0 = max(0, bx - max(2, Int(2 * s)))
                let clearH = min(slot.height, divY)
                if clearX0 < slot.width && clearH > 0 {
                    let byteSpan = (slot.width - clearX0) * 4
                    for rowY in 0..<clearH {
                        memset(ptr.advanced(by: rowY * bpr + clearX0 * 4), 0, byteSpan)
                    }
                }
                drawThemedPill(text: hdrBadge.text, tone: hdrBadge.tone, normalInk: normalInk, accent: accent, colX: bx, colW: min(bw, slot.width - bx), align: .trailing, y: 0, height: hdrPillH, atlas: pillAtlas, padX: pillPadX, into: ptr, bufW: slot.width, bufH: slot.height, bpr: bpr)
            }
        }
    }

    // 72x30 equirectangular world landmass mask (lon -180..+180, lat +78..-60)
    private static let worldLandMask: [String] = [
        "..................########..............................................",
        ".............#############..####..............################..........",
        "......####################...####........########################.......",
        "....######################....##.....################################...",
        ".....######################........###################################..",
        "........###################........##################################...",
        ".........################..........#################################....",
        "..........###############.........#.###############################.....",
        "...........#############...........################################.....",
        "............###########............###############################......",
        ".............#########............###############################.......",
        "..............######..............##############################........",
        "...............####...............#############.################........",
        "................###..............##############..#####..######..........",
        ".................###.............##############...###....####...........",
        "...................####...........############....##.....##.#...........",
        "...................#######........###########............#.##.#.........",
        "....................########.......#########................####........",
        "....................#########.......#######..................##.........",
        ".....................########.......######...................#####......",
        ".....................#######........######..................#######.....",
        "......................######.........####...................########....",
        "......................#####..........####...................########....",
        "......................####...........###.....................######...#.",
        "......................###.............................................#.",
        "......................##................................................",
        "......................##................................................",
        ".......................#................................................",
        "........................................................................",
        "........................................................................",
    ]

    private static let worldLandPoints: [(lat: Double, lon: Double)] = {
        let rows = worldLandMask.count
        var pts: [(Double, Double)] = []
        pts.reserveCapacity(700)
        for (r, line) in worldLandMask.enumerated() {
            let chars = Array(line)
            let cols = chars.count
            let lat = 78.0 - (Double(r) + 0.5) / Double(rows) * 138.0
            for (c, ch) in chars.enumerated() where ch == "#" {
                let lon = -180.0 + (Double(c) + 0.5) / Double(cols) * 360.0
                pts.append((lat, lon))
            }
        }
        return pts
    }()
}

private extension String {
    func truncated(to maxLen: Int) -> String {
        guard count > maxLen else { return self }
        guard maxLen > 1 else { return String(prefix(maxLen)) }
        return String(prefix(maxLen - 1)) + "~"
    }
    func rightPad(_ width: Int) -> String {
        count >= width ? self : self + String(repeating: " ", count: width - count)
    }
    func leftPad(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
