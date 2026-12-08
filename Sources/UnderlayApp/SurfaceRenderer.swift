import AppKit
import CoreGraphics
import CoreText
import IOSurface
import QuartzCore
import TelemetryCore
import UnderlayRuntime

final class GlyphAtlas {
    let scale: CGFloat
    let fontSizePt: CGFloat
    let cellW: Int
    let cellH: Int
    let baselinePx: Int
    private var masks: [UInt8]
    private let firstChar: UInt8 = 32
    private let charCount: Int = 95

    init(fontSizePt: CGFloat, scale: CGFloat) {
        self.scale = scale
        self.fontSizePt = fontSizePt
        let pxSize = fontSizePt * scale
        let weight: NSFont.Weight = fontSizePt >= 15 ? .semibold : .medium
        let font = NSFont.monospacedSystemFont(ofSize: pxSize, weight: weight) as CTFont
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)

        var zeroUni: UniChar = 48
        var zeroGlyph: CGGlyph = 0
        CTFontGetGlyphsForCharacters(font, &zeroUni, &zeroGlyph, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &zeroGlyph, &adv, 1)

        self.cellW = max(1, Int(ceil(adv.width)))
        self.cellH = max(1, Int(ceil(ascent + descent + leading + 2.0)))
        self.baselinePx = Int(ceil(descent + 1.0))
        self.masks = Array(repeating: 0, count: charCount * cellW * cellH)

        let grayCS = CGColorSpaceCreateDeviceGray()
        var scratch = Array<UInt8>(repeating: 0, count: cellW * cellH)

        for idx in 0..<charCount {
            for b in 0..<scratch.count { scratch[b] = 0 }
            var uni = UniChar(Int(firstChar) + idx)
            var glyph: CGGlyph = 0
            if CTFontGetGlyphsForCharacters(font, &uni, &glyph, 1) {
                scratch.withUnsafeMutableBytes { raw in
                    if let ctx = CGContext(
                        data: raw.baseAddress, width: cellW, height: cellH,
                        bitsPerComponent: 8, bytesPerRow: cellW, space: grayCS,
                        bitmapInfo: CGImageAlphaInfo.none.rawValue
                    ) {
                        ctx.setAllowsAntialiasing(true)
                        ctx.setShouldAntialias(true)
                        ctx.setAllowsFontSmoothing(false)
                        ctx.setFillColor(gray: 1.0, alpha: 1.0)
                        var pos = CGPoint(x: 0, y: CGFloat(baselinePx))
                        CTFontDrawGlyphs(font, &glyph, &pos, 1, ctx)
                    }
                }
                let dstOffset = idx * cellW * cellH
                for p in 0..<(cellW * cellH) { masks[dstOffset + p] = scratch[p] }
            }
        }
    }

    @inline(__always)
    func drawText(
        _ ascii: String, x: Int, y: Int, color: RGBA8,
        into buf: UnsafeMutablePointer<UInt8>, bufW: Int, bufH: Int, bytesPerRow: Int
    ) {
        var cursorX = x
        let baseAlpha = UInt32(color.a)
        for scalar in ascii.unicodeScalars {
            let byte: UInt8 = (scalar.value >= 32 && scalar.value < 127) ? UInt8(scalar.value) : 63 // '?'
            let glyphIdx = Int(byte - firstChar)
            let srcBase = glyphIdx * cellW * cellH
            for gy in 0..<cellH {
                let dy = y + gy
                if dy < 0 || dy >= bufH { continue }
                let rowPtr = buf.advanced(by: dy * bytesPerRow)
                let srcRow = srcBase + gy * cellW
                for gx in 0..<cellW {
                    let dx = cursorX + gx
                    if dx < 0 || dx >= bufW { continue }
                    let m = UInt32(masks[srcRow + gx])
                    if m == 0 { continue }
                    let sa = (m * baseAlpha) / 255
                    let inv = 255 - sa
                    let off = dx * 4
                    let db = UInt32(rowPtr[off + 0])
                    let dg = UInt32(rowPtr[off + 1])
                    let dr = UInt32(rowPtr[off + 2])
                    let da = UInt32(rowPtr[off + 3])
                    rowPtr[off + 0] = UInt8((UInt32(color.b) * sa + db * inv) / 255)
                    rowPtr[off + 1] = UInt8((UInt32(color.g) * sa + dg * inv) / 255)
                    rowPtr[off + 2] = UInt8((UInt32(color.r) * sa + dr * inv) / 255)
                    rowPtr[off + 3] = UInt8(min(255, sa + (da * inv) / 255))
                }
            }
            cursorX += cellW
        }
    }
}

final class GlyphAtlasCache {
    static let shared = GlyphAtlasCache()
    private var atlases: [String: GlyphAtlas] = [:]
    func atlas(size: CGFloat, scale: CGFloat) -> GlyphAtlas {
        let clamped = min(48, max(9, (size * 2).rounded() / 2))
        let key = "\(Int((clamped * 10).rounded()))-\(Int((scale * 100).rounded()))"
        if let existing = atlases[key] { return existing }
        if atlases.count >= 24 { atlases.removeAll() }
        let created = GlyphAtlas(fontSizePt: clamped, scale: scale)
        atlases[key] = created
        return created
    }
}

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

private func cgColor(_ c: RGBA8) -> CGColor {
    CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: CGFloat(c.a) / 255)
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
private func setPixelBGRA(_ ptr: UnsafeMutablePointer<UInt8>, bpr: Int, w: Int, h: Int, x: Int, y: Int, color: RGBA8) {
    guard x >= 0, x < w, y >= 0, y < h else { return }
    let off = y * bpr + x * 4
    let a = UInt32(color.a)
    ptr[off + 0] = UInt8((UInt32(color.b) * a) / 255)
    ptr[off + 1] = UInt8((UInt32(color.g) * a) / 255)
    ptr[off + 2] = UInt8((UInt32(color.r) * a) / 255)
    ptr[off + 3] = color.a
}

private func drawLineBGRA(_ ptr: UnsafeMutablePointer<UInt8>, bpr: Int, w: Int, h: Int, x0: Int, y0: Int, x1: Int, y1: Int, color: RGBA8) {
    var x0 = x0, y0 = y0
    let dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1
    let dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1
    var err = dx + dy
    while true {
        setPixelBGRA(ptr, bpr: bpr, w: w, h: h, x: x0, y: y0, color: color)
        setPixelBGRA(ptr, bpr: bpr, w: w, h: h, x: x0, y: y0 + 1, color: color)
        if x0 == x1 && y0 == y1 { break }
        let e2 = 2 * err
        if e2 >= dy { err += dy; x0 += sx }
        if e2 <= dx { err += dx; y0 += sy }
    }
}

private func disableActions(_ layer: CALayer) {
    layer.actions = [
        "contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
        "backgroundColor": NSNull(), "borderColor": NSNull(), "strokeEnd": NSNull(),
        "strokeColor": NSNull(), "contentsMultiplyColor": NSNull(), "hidden": NSNull()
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
    private var surfaces: [IOSurfaceRef]
    private var index = 0

    init?(frame: CGRect, pixelWidth: Int, pixelHeight: Int, scale: CGFloat, nearest: Bool) {
        self.scale = scale
        self.width = max(1, pixelWidth)
        self.height = max(1, pixelHeight)
        let row = (self.width * 4 + 63) & ~63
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
}

final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct RenderFrame: Sendable {
    let snapshot: TelemetrySnapshot
    let cpuHistory, memoryHistory, netRxHistory, netTxHistory: [Double]
    let packError: String?

    func resolveMetric(_ id: MetricID) -> MetricValue {
        let s = snapshot
        switch id {
        case .cpuTotal: return .number(s.cpu.totalBusy)
        case .cpuUser: return .number(s.cpu.user)
        case .cpuSystem: return .number(s.cpu.system)
        case .memoryUsedFraction: return .number(s.memory.usedFraction)
        case .memoryUsedBytes: return .number(Double(s.memory.usedBytes))
        case .memoryTotalBytes: return .number(Double(s.memory.totalBytes))
        case .memoryAppBytes: return .number(Double(s.memory.appBytes))
        case .memoryWiredBytes: return .number(Double(s.memory.wiredBytes))
        case .memoryCompressedBytes: return .number(Double(s.memory.compressedBytes))
        case .memorySwapUsedBytes: return .number(Double(s.memory.swapUsedBytes))
        case .networkRxRate: return .number(s.network.rxBytesPerSec)
        case .networkTxRate: return .number(s.network.txBytesPerSec)
        case .networkInterface: return .string(s.network.interfaceName)
        case .hostLoad1m: return .number(s.host.load1m)
        case .hostUptimeSec: return .number(s.host.uptimeSeconds)
        case .memoryPressure: return .state(s.memory.pressure.label.uppercased())
        default: return .unavailable
        }
    }

    func resolveSeries(_ id: MetricID) -> [Double] {
        switch id {
        case .cpuHistory: return cpuHistory
        case .memoryHistory: return memoryHistory
        case .networkRxHistory: return netRxHistory
        case .networkTxHistory: return netTxHistory
        default: return []
        }
    }
}

private enum WidgetNode {
    case text(CompiledWidget, SurfaceSlot)
    case dotPlot(CompiledWidget, SurfaceSlot)
    case trace(CompiledWidget, SurfaceSlot)
    case table(CompiledWidget, SurfaceSlot)
    case arc(CompiledWidget, CAShapeLayer, CAShapeLayer)
    case segments(CompiledWidget, [CALayer])
    case matrix(CompiledWidget, [(CALayer, CGFloat, CGFloat, Bool)])
    case hazard(CompiledWidget, CALayer)
}

private struct PanelNode {
    let base: CompiledPanel
    let scrimLayer: CALayer
    let chromeLayer: CALayer?
    let hazardBar: CALayer
    let widgets: [WidgetNode]
}

final class DisplaySurfaceController {
    let identity: DisplayIdentity
    let window: DesktopWindow
    let pack: CompiledPack
    let mode: PackMode
    let plan: ResolvedDisplayPlan
    private let scale: CGFloat
    private let evaluator = RuleEvaluator()
    private var panelNodes: [PanelNode] = []
    private var lastText: [Int: (String, RGBA8)] = [:]
    private var lastSignature: String?
    private var lastEvaluated: EvaluatedRules?

    var isOccluded: Bool { !window.occlusionState.contains(.visible) }
    var requiredGroups: MetricGroup { plan.requiredGroups }

    init?(screen: NSScreen, pack: CompiledPack, mode: PackMode, hideInScreenCapture: Bool) {
        guard let identity = DisplayIdentity(screen: screen) else { return nil }
        let visible = screen.visibleFrame
        let visRect = PackRect(x: 0, y: 0, width: Double(visible.width), height: Double(visible.height))
        guard let plan = try? PackCompiler.resolveLayout(
            pack: pack, mode: mode,
            displaySize: PackSize(width: Double(screen.frame.width), height: Double(screen.frame.height)),
            visibleRect: visRect, backingScale: Double(screen.backingScaleFactor)
        ), plan.windowBounds.width > 0, plan.windowBounds.height > 0 else { return nil }

        self.identity = identity
        self.pack = pack
        self.mode = mode
        self.plan = plan
        self.scale = screen.backingScaleFactor

        let wb = plan.windowBounds
        let winFrame = NSRect(
            x: visible.minX + wb.x,
            y: visible.maxY - wb.y - wb.height,
            width: wb.width,
            height: wb.height
        )
        window = DesktopWindow(contentRect: winFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.sharingType = hideInScreenCapture ? .none : .readOnly

        // Documented Apple layer-hosting order (proven ~0 MB WindowServer delta in Step 0).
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
        window.contentView = view

        func toLocal(_ r: PackRect, in parent: PackRect) -> CGRect {
            CGRect(x: r.x - parent.x, y: parent.height - (r.y - parent.y) - r.height, width: r.width, height: r.height)
        }

        withDisabledActions {
            for placed in plan.panels {
                let p = placed.panel
                let pFrame = toLocal(placed.rect, in: wb)
                let scrim = CALayer()
                scrim.frame = pFrame
                scrim.backgroundColor = cgColor(p.scrim)
                scrim.allowsGroupOpacity = false
                scrim.masksToBounds = false
                scrim.cornerRadius = p.cornerRadius
                if p.chrome == .box || p.chrome == .block || p.chrome == .hazard {
                    scrim.borderColor = cgColor(p.border)
                    scrim.borderWidth = (p.chrome == .block ? 2.0 : 1.0) / scale
                }
                disableActions(scrim)
                root.addSublayer(scrim)

                let cLayer = CALayer()
                cLayer.frame = CGRect(origin: .zero, size: pFrame.size)
                cLayer.contentsCenter = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
                cLayer.contentsScale = 2.0
                if p.chrome == .chamfer || p.chrome == .brackets || p.chrome == .elbow {
                    cLayer.contents = ChromeTemplates.shared.image(for: p.chrome, color: p.border)
                    cLayer.isHidden = false
                } else {
                    cLayer.isHidden = true
                }
                disableActions(cLayer)
                scrim.addSublayer(cLayer)
                let chromeLayer: CALayer? = cLayer

                let hazardBar = CAReplicatorLayer()
                let tileW: CGFloat = 16
                hazardBar.frame = CGRect(x: 0, y: max(0, pFrame.height - 6), width: pFrame.width, height: 6)
                hazardBar.masksToBounds = true
                hazardBar.instanceCount = max(1, Int(ceil(pFrame.width / tileW)))
                hazardBar.instanceTransform = CATransform3DMakeTranslation(tileW, 0, 0)
                let hazardTile = CALayer()
                hazardTile.frame = CGRect(x: 0, y: 0, width: tileW, height: 6)
                hazardTile.contents = ChromeTemplates.shared.image(for: .hazard, color: RGBA8(r: 255, g: 82, b: 42))
                disableActions(hazardTile)
                hazardBar.addSublayer(hazardTile)
                hazardBar.isHidden = (p.chrome != .hazard)
                disableActions(hazardBar)
                scrim.addSublayer(hazardBar)

                var nodes: [WidgetNode] = []
                for pw in placed.widgets {
                    let w = pw.widget
                    let wFrame = toLocal(pw.rect, in: placed.rect)
                    switch w.kind {
                    case .text:
                        let maxPtW = min(wFrame.width, 768.0 / scale)
                        let maxPtH = min(wFrame.height, max(CGFloat(w.fontSize) * 1.6, 18))
                        let slotX: CGFloat
                        switch w.align {
                        case .leading: slotX = wFrame.minX
                        case .center: slotX = wFrame.midX - maxPtW / 2
                        case .trailing: slotX = wFrame.maxX - maxPtW
                        }
                        let slotFrame = CGRect(x: slotX, y: wFrame.midY - maxPtH / 2, width: maxPtW, height: maxPtH)
                        let pwPx = max(1, Int((maxPtW * scale).rounded()))
                        let phPx = max(1, Int((maxPtH * scale).rounded()))
                        if let slot = SurfaceSlot(frame: slotFrame, pixelWidth: pwPx, pixelHeight: phPx, scale: scale, nearest: false) {
                            scrim.addSublayer(slot.layer); nodes.append(.text(w, slot))
                        }
                    case .dotPlot:
                        if let slot = SurfaceSlot(frame: wFrame, pixelWidth: w.columns, pixelHeight: w.rows, scale: scale, nearest: true) {
                            scrim.addSublayer(slot.layer); nodes.append(.dotPlot(w, slot))
                        }
                    case .trace:
                        if let slot = SurfaceSlot(frame: wFrame, pixelWidth: w.columns, pixelHeight: w.rows, scale: scale, nearest: false) {
                            scrim.addSublayer(slot.layer); nodes.append(.trace(w, slot))
                        }
                    case .table:
                        let maxPtW = min(wFrame.width, 768.0 / scale)
                        let maxPtH = min(wFrame.height, CGFloat(w.rows + 1) * max(CGFloat(w.fontSize) * 1.45, 16))
                        let slotFrame = CGRect(x: wFrame.minX, y: wFrame.maxY - maxPtH, width: maxPtW, height: maxPtH)
                        let pwPx = max(1, Int((maxPtW * scale).rounded()))
                        let phPx = max(1, Int((maxPtH * scale).rounded()))
                        if let slot = SurfaceSlot(frame: slotFrame, pixelWidth: pwPx, pixelHeight: phPx, scale: scale, nearest: false) {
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
                        let gap: CGFloat = 2
                        let segW = max(1, (wFrame.width - gap * CGFloat(count - 1)) / CGFloat(count))
                        var segs: [CALayer] = []
                        for idx in 0..<count {
                            let seg = CALayer()
                            seg.frame = CGRect(x: wFrame.minX + CGFloat(idx) * (segW + gap), y: wFrame.minY, width: segW, height: wFrame.height)
                            seg.backgroundColor = cgColor(RGBA8(r: 255, g: 255, b: 255, a: 24))
                            seg.cornerRadius = 1.5
                            disableActions(seg)
                            scrim.addSublayer(seg); segs.append(seg)
                        }
                        nodes.append(.segments(w, segs))
                    case .matrix:
                        let cols = max(1, w.columns), rows = max(1, w.rows)
                        let gap: CGFloat = 4
                        let cellW = max(2, (wFrame.width - gap * CGFloat(cols - 1)) / CGFloat(cols))
                        let cellH = max(2, (wFrame.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
                        let horizontal = cellW > cellH * 1.4
                        var cells: [(CALayer, CGFloat, CGFloat, Bool)] = []
                        for r in 0..<rows {
                            for c in 0..<cols {
                                let x = wFrame.minX + CGFloat(c) * (cellW + gap)
                                let y = wFrame.maxY - CGFloat(r + 1) * cellH - CGFloat(r) * gap
                                let track = CALayer()
                                track.frame = CGRect(x: x, y: y, width: cellW, height: cellH)
                                track.backgroundColor = cgColor(RGBA8(r: 255, g: 255, b: 255, a: 22))
                                track.cornerRadius = 2.5
                                disableActions(track); scrim.addSublayer(track)

                                let fill = CALayer()
                                fill.frame = horizontal ? CGRect(x: 0, y: 0, width: 3, height: cellH) : CGRect(x: 0, y: 0, width: cellW, height: 3)
                                fill.backgroundColor = cgColor(w.color)
                                fill.cornerRadius = 2
                                disableActions(fill); track.addSublayer(fill)
                                cells.append((fill, cellW, cellH, horizontal))
                            }
                        }
                        nodes.append(.matrix(w, cells))
                    case .hazard:
                        let hz = CALayer()
                        hz.frame = wFrame
                        hz.contents = ChromeTemplates.shared.image(for: .hazard, color: w.color)
                        disableActions(hz); scrim.addSublayer(hz)
                        nodes.append(.hazard(w, hz))
                    }
                }
                panelNodes.append(PanelNode(base: p, scrimLayer: scrim, chromeLayer: chromeLayer, hazardBar: hazardBar, widgets: nodes))
            }
        }
        window.orderFrontRegardless()
    }

    func teardown() {
        window.orderOut(nil)
        panelNodes.removeAll()
    }

    func render(frame: RenderFrame, force: Bool = false) -> Double? {
        let evaluated = evaluator.evaluate(rules: pack.rules) { frame.resolveMetric($0) }
        let q = frame.snapshot.quantized
        let coreSig = requiredGroups.contains(.perCore) ? frame.snapshot.cpu.perCoreBusy.map { Int(($0 * 16).rounded()) }.description : ""
        let procSig = requiredGroups.contains(.processes) ? (frame.snapshot.processes.map {
            let cpuList = $0.topCpu.prefix(10).map { "\($0.key.pid):\(Int($0.cpuPercent * 10)):\($0.footprintBytes / 1_048_576)" }.joined(separator: ",")
            let memList = $0.topMem.prefix(10).map { "\($0.key.pid):\($0.footprintBytes / 1_048_576)" }.joined(separator: ",")
            return "\($0.isBaseline)-\(Int(($0.otherCpuPercent ?? 0) * 10))-\(cpuList)-\(memList)"
        } ?? "none") : ""
        let hasSeries = panelNodes.contains { $0.widgets.contains { if case .dotPlot = $0 { return true }; if case .trace = $0 { return true }; return false } }
        let seriesSig = hasSeries ? "\(frame.snapshot.monotonicNs / 1_000_000_000)" : ""
        let memSig = "\(frame.snapshot.memory.appBytes / 100_000_000)-\(frame.snapshot.memory.wiredBytes / 100_000_000)-\(frame.snapshot.memory.compressedBytes / 100_000_000)-\(frame.snapshot.memory.swapUsedBytes / 100_000_000)"
        let cpuSub = "\(Int((frame.snapshot.cpu.user * 100).rounded()))-\(Int((frame.snapshot.cpu.system * 100).rounded()))"
        let sig = "\(q.cpuPercent)-\(cpuSub)-\(q.memoryPercent)-\(q.memoryPressure.rawValue)-\(q.networkInterface)-\(q.rxKBPerSec)-\(q.txKBPerSec)-\(Int(frame.snapshot.host.load1m * 100))-\(Int(frame.snapshot.host.uptimeSeconds / 60))-\(memSig)-\(coreSig)-\(procSig)-\(seriesSig)"
        guard force || sig != lastSignature || evaluated != lastEvaluated else { return nil }

        let start = DispatchTime.now().uptimeNanoseconds

        withDisabledActions {
            var widgetIndex = 0
            for pNode in panelNodes {
                let eff = evaluated.effectivePanel(pNode.base)
                pNode.scrimLayer.backgroundColor = cgColor(eff.scrim)
                if eff.chrome == .box || eff.chrome == .block || eff.chrome == .hazard {
                    pNode.scrimLayer.borderColor = cgColor(eff.border)
                    pNode.scrimLayer.borderWidth = (eff.chrome == .block ? 2.0 : 1.0) / scale
                } else {
                    pNode.scrimLayer.borderWidth = 0
                }
                if eff.chrome == .chamfer || eff.chrome == .brackets || eff.chrome == .elbow {
                    pNode.chromeLayer?.contents = ChromeTemplates.shared.image(for: eff.chrome, color: eff.border)
                    pNode.chromeLayer?.isHidden = false
                } else {
                    pNode.chromeLayer?.isHidden = true
                }
                pNode.hazardBar.isHidden = (eff.chrome != .hazard)

                let accentOverride = (eff.accent != pNode.base.accent) ? eff.accent : nil

                for node in pNode.widgets {
                    defer { widgetIndex += 1 }
                    switch node {
                    case .text(let w, let slot):
                        guard let tmpl = w.template else { continue }
                        let rendered = tmpl.render { frame.resolveMetric($0) }
                        let color = (w.color == pNode.base.accent ? (accentOverride ?? w.color) : w.color)
                        if !force, let prev = lastText[widgetIndex], prev.0 == rendered && prev.1 == color { continue }
                        lastText[widgetIndex] = (rendered, color)
                        let atlas = GlyphAtlasCache.shared.atlas(size: CGFloat(w.fontSize), scale: scale)
                        slot.drawAndPresent { ptr, bpr in
                            let textWidth = rendered.unicodeScalars.count * atlas.cellW
                            let drawX: Int
                            switch w.align {
                            case .leading: drawX = 0
                            case .center: drawX = max(0, (slot.width - textWidth) / 2)
                            case .trailing: drawX = max(0, slot.width - textWidth)
                            }
                            let drawY = max(0, (slot.height - atlas.cellH) / 2)
                            atlas.drawText(rendered, x: drawX, y: drawY, color: color, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        }

                    case .dotPlot(let w, let slot):
                        let primary = accentOverride ?? w.color
                        let secondary = w.secondaryColor ?? RGBA8(r: 255, g: 168, b: 76)
                        let style = w.style ?? .braille
                        let gridColor = RGBA8(r: 255, g: 255, b: 255, a: 22)
                        if style == .mirror, w.bind.count == 2 {
                            let rx = frame.resolveSeries(w.bind[0]), tx = frame.resolveSeries(w.bind[1])
                            let maxRate = max(4096.0, max(rx.suffix(slot.width).max() ?? 0, tx.suffix(slot.width).max() ?? 0))
                            slot.drawAndPresent { ptr, bpr in
                                guard slot.height >= 2 else { return }
                                let mid = slot.height / 2
                                for g in [slot.height / 4, (slot.height * 3) / 4] {
                                    for x in 0..<slot.width where x % 2 == 0 { setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: g, color: gridColor) }
                                }
                                for x in 0..<slot.width { setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: mid, color: RGBA8(r: 255, g: 255, b: 255, a: 48)) }
                                let rxTail = rx.suffix(slot.width), txTail = tx.suffix(slot.width)
                                let rxOff = max(0, slot.width - rxTail.count), txOff = max(0, slot.width - txTail.count)
                                let topSpan = max(0, mid - 1)
                                let botSpan = max(0, slot.height - mid - 1)
                                for (i, v) in rxTail.enumerated() {
                                    let h = max(v > 0 ? 1 : 0, Int((min(1, max(0, v / maxRate)) * Double(topSpan)).rounded()))
                                    for dy in 0..<h where dy % 2 == 0 {
                                        setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: rxOff + i, y: mid - 1 - dy, color: primary)
                                    }
                                }
                                for (i, v) in txTail.enumerated() {
                                    let h = max(v > 0 ? 1 : 0, Int((min(1, max(0, v / maxRate)) * Double(botSpan)).rounded()))
                                    for dy in 0..<h where dy % 2 == 0 {
                                        setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: txOff + i, y: mid + 1 + dy, color: secondary)
                                    }
                                }
                            }
                        } else if let metric = w.bind.first {
                            let series = frame.resolveSeries(metric)
                            let isRate = (metric == .networkRxHistory || metric == .networkTxHistory)
                            let maxV = isRate ? max(4096.0, series.suffix(slot.width).max() ?? 0) : 1.0
                            let tail = series.suffix(slot.width)
                            let xOff = max(0, slot.width - tail.count)
                            slot.drawAndPresent { ptr, bpr in
                                for qg in 1..<4 {
                                    let gy = slot.height * qg / 4
                                    for x in 0..<slot.width where x % 2 == 0 { setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: gy, color: gridColor) }
                                }
                                for (i, v) in tail.enumerated() {
                                    let norm = min(1, max(0, v / maxV))
                                    let lit = max(v > 0 ? 1 : 0, Int((norm * Double(slot.height)).rounded()))
                                    let x = xOff + i
                                    if style == .lagometer {
                                        let barColor = norm > 0.78 ? secondary : (norm > 0.45 ? RGBA8(r: 255, g: 184, b: 64) : primary)
                                        for row in 0..<lit { setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: slot.height - 1 - row, color: barColor) }
                                    } else {
                                        for row in 0..<lit where (row % 2 == 0 || style != .braille) {
                                            let frac = Double(row) / Double(max(1, slot.height))
                                            setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: slot.height - 1 - row, color: blendColor(primary, secondary, t: frac))
                                        }
                                    }
                                }
                            }
                        }

                    case .trace(let w, let slot):
                        guard let metric = w.bind.first else { continue }
                        let series = frame.resolveSeries(metric)
                        let isRate = (metric == .networkRxHistory || metric == .networkTxHistory)
                        let maxV = isRate ? max(4096.0, series.suffix(slot.width).max() ?? 0) : 1.0
                        let stroke = accentOverride ?? w.color
                        let fill = RGBA8(r: stroke.r, g: stroke.g, b: stroke.b, a: 54)
                        let grid = RGBA8(r: stroke.r, g: stroke.g, b: stroke.b, a: 36)
                        slot.drawAndPresent { ptr, bpr in
                            guard slot.height >= 2 else { return }
                            for g in 1..<4 {
                                let gy = slot.height * g / 4
                                for x in 0..<slot.width where x % 3 == 0 { setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: gy, color: grid) }
                            }
                            let tail = Array(series.suffix(slot.width))
                            guard tail.count >= 2 else { return }
                            let xOff = max(0, slot.width - tail.count)
                            let usableH = max(0, slot.height - 4)
                            let clampY = { (val: Double) -> Int in
                                let raw = slot.height - 2 - Int((min(1, max(0, val / maxV)) * Double(usableH)).rounded())
                                return min(slot.height - 1, max(0, raw))
                            }
                            var prevX = xOff
                            var prevY = clampY(tail[0])
                            for i in 1..<tail.count {
                                let x = xOff + i
                                let y = clampY(tail[i])
                                if y < slot.height - 1 {
                                    for fy in y..<(slot.height - 1) { setPixelBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x: x, y: fy, color: fill) }
                                }
                                drawLineBGRA(ptr, bpr: bpr, w: slot.width, h: slot.height, x0: prevX, y0: prevY, x1: x, y1: y, color: stroke)
                                prevX = x; prevY = y
                            }
                        }

                    case .arc(let w, _, let sweep):
                        guard let metric = w.bind.first, case .number(let n) = frame.resolveMetric(metric) else { continue }
                        let clamped = min(1, max(0, n))
                        sweep.strokeEnd = CGFloat((clamped * 200).rounded() / 200)
                        sweep.strokeColor = cgColor(accentOverride ?? w.color)

                    case .segments(let w, let segs):
                        guard let metric = w.bind.first else { continue }
                        let primary = accentOverride ?? w.color
                        let offColor = cgColor(RGBA8(r: 255, g: 255, b: 255, a: 22))
                        if metric == .memorySegments {
                            let m = frame.snapshot.memory
                            let total = Double(max(1, m.totalBytes))
                            let appEnd = Int((Double(m.appBytes) / total * Double(segs.count)).rounded())
                            let wirEnd = appEnd + Int((Double(m.wiredBytes) / total * Double(segs.count)).rounded())
                            let cmpEnd = wirEnd + Int((Double(m.compressedBytes) / total * Double(segs.count)).rounded())
                            let cApp = cgColor(primary)
                            let cWir = cgColor(w.secondaryColor ?? RGBA8(r: 94, g: 183, b: 247))
                            let cCmp = cgColor(RGBA8(r: 246, g: 128, b: 255))
                            for (i, seg) in segs.enumerated() {
                                if i < appEnd { seg.backgroundColor = cApp }
                                else if i < wirEnd { seg.backgroundColor = cWir }
                                else if i < cmpEnd { seg.backgroundColor = cCmp }
                                else { seg.backgroundColor = offColor }
                            }
                        } else if case .number(let val) = frame.resolveMetric(metric) {
                            let lit = Int((min(1, max(0, val)) * Double(segs.count)).rounded())
                            let hot = w.secondaryColor ?? RGBA8(r: 255, g: 140, b: 64)
                            for (i, seg) in segs.enumerated() {
                                if i < lit {
                                    let frac = Double(i) / Double(max(1, segs.count - 1))
                                    seg.backgroundColor = cgColor(blendColor(primary, hot, t: frac > 0.7 ? (frac - 0.7) / 0.3 : 0))
                                } else {
                                    seg.backgroundColor = offColor
                                }
                            }
                        }

                    case .matrix(let w, let cells):
                        let cores = frame.snapshot.cpu.perCoreBusy
                        let base = accentOverride ?? w.color
                        let hot = w.secondaryColor ?? RGBA8(r: 240, g: 112, b: 112)
                        let mid = RGBA8(r: 255, g: 198, b: 109)
                        for (i, (fill, maxW, maxH, horizontal)) in cells.enumerated() {
                            let v = i < cores.count ? min(1, max(0, cores[i])) : 0
                            var f = fill.frame
                            if horizontal {
                                f.size.width = max(3, maxW * CGFloat(v))
                                f.size.height = maxH
                            } else {
                                f.size.width = maxW
                                f.size.height = max(3, maxH * CGFloat(v))
                            }
                            fill.frame = f
                            let col = v > 0.78 ? hot : (v > 0.48 ? mid : base)
                            fill.backgroundColor = cgColor(col)
                        }

                    case .table(let w, let slot):
                        let atlas = GlyphAtlasCache.shared.atlas(size: CGFloat(w.fontSize), scale: scale)
                        let maxChars = max(16, slot.width / atlas.cellW)
                        let prefix = w.prefix ?? ""
                        let isMem = (w.bind.first == .procTopMem)
                        var lines: [(String, RGBA8)] = []
                        if let procs = frame.snapshot.processes {
                            if procs.isBaseline {
                                lines.append(("\(prefix)Sampling processes...", w.color))
                            } else {
                                let src = isMem ? procs.topMem : procs.topCpu
                                let showOther = !isMem && (procs.otherCpuPercent ?? 0) >= 0.5
                                let rowBudget = max(1, w.rows - (showOther ? 1 : 0))
                                for row in src.prefix(rowBudget) {
                                    let cpuStr = formatFixed(row.cpuPercent, digits: 1) + "%"
                                    let memStr = formatBytes(Double(row.footprintBytes))
                                    let tail = " \(cpuStr.leftPad(6)) \(memStr.leftPad(6))"
                                    let nameMax = max(4, maxChars - prefix.count - tail.count)
                                    let name = row.name.truncated(to: nameMax).rightPad(nameMax)
                                    let col = row.cpuPercent >= 35 ? (w.secondaryColor ?? w.color) : w.color
                                    lines.append(("\(prefix)\(name)\(tail)", col))
                                }
                                if showOther, let other = procs.otherCpuPercent {
                                    let cpuStr = formatFixed(other, digits: 1) + "%"
                                    let tail = " \(cpuStr.leftPad(6))    sys"
                                    let nameMax = max(4, maxChars - prefix.count - tail.count)
                                    let label = "system / other".truncated(to: nameMax).rightPad(nameMax)
                                    lines.append(("\(prefix)\(label)\(tail)", RGBA8(r: 160, g: 170, b: 185)))
                                }
                            }
                        } else {
                            lines.append(("\(prefix)Waiting for processes...", w.color))
                        }
                        slot.drawAndPresent { ptr, bpr in
                            let rowH = max(atlas.cellH + 2, slot.height / max(1, w.rows))
                            for (idx, (line, col)) in lines.prefix(w.rows).enumerated() {
                                atlas.drawText(line, x: 0, y: idx * rowH, color: col, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                            }
                        }

                    case .hazard(_, let layer):
                        let p = frame.snapshot.memory.pressure
                        layer.isHidden = (p != .warning && p != .critical)
                    }
                }
            }
        }

        lastSignature = sig
        lastEvaluated = evaluated
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
    }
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
