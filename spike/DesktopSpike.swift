import AppKit
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import IOSurface
import Metal
import QuartzCore

// MARK: - CLI Options & Modes

enum SpikeMode: String, CaseIterable {
    case shell = "shell"
    case horizonIOSurface = "horizon-iosurface"
    case horizonCA = "horizon-ca"
    case horizonFullWin = "horizon-fullwin"
    case canvasIOSurface = "canvas-iosurface"
    case canvasCA = "canvas-ca"
    case canvasFullBitmap = "canvas-fullbitmap"
    case metalEmpty = "metal-empty"

    var label: String {
        switch self {
        case .shell: return "Shell Only (No Windows)"
        case .horizonIOSurface: return "Horizon · Tight Window · IOSurface Atlas"
        case .horizonCA: return "Horizon · Tight Window · CoreAnimation"
        case .horizonFullWin: return "Horizon · Full-Screen Window · IOSurface"
        case .canvasIOSurface: return "Canvas · Full-Bleed 0MB Root · IOSurface"
        case .canvasCA: return "Canvas · Full-Bleed 0MB Root · CoreAnimation"
        case .canvasFullBitmap: return "Canvas · Naive Full-Screen NSView.draw()"
        case .metalEmpty: return "Metal · Empty CAMetalLayer Baseline"
        }
    }
}

struct SpikeConfig {
    var mode: SpikeMode = .horizonIOSurface
    var intervalMs: Int = 2000
    var durationS: Double? = nil
    var levelOffset: Int = 1
    var sharingNone: Bool = false
    var unchanged: Bool = false
    var mainOnly: Bool = false
    var jsonOut: Bool = false
}

func parseArgs() -> SpikeConfig {
    var cfg = SpikeConfig()
    let args = CommandLine.arguments
    var i = 1
    while i < args.count {
        let a = args[i]
        switch a {
        case "--mode":
            if i + 1 < args.count, let m = SpikeMode(rawValue: args[i + 1]) {
                cfg.mode = m
                i += 1
            } else {
                fputs("Unknown --mode. Valid: \(SpikeMode.allCases.map(\.rawValue).joined(separator: ", "))\n", stderr)
                exit(2)
            }
        case "--interval-ms":
            if i + 1 < args.count, let v = Int(args[i + 1]) { cfg.intervalMs = v; i += 1 }
        case "--duration-s":
            if i + 1 < args.count, let v = Double(args[i + 1]) { cfg.durationS = v; i += 1 }
        case "--level-offset":
            if i + 1 < args.count, let v = Int(args[i + 1]) { cfg.levelOffset = v; i += 1 }
        case "--sharing-none":
            cfg.sharingNone = true
        case "--unchanged":
            cfg.unchanged = true
        case "--main-only":
            cfg.mainOnly = true
        case "--json":
            cfg.jsonOut = true
        default:
            break
        }
        i += 1
    }
    return cfg
}

// MARK: - Self Measurement Helpers

func currentPhysFootprint() -> (current: UInt64, peak: UInt64) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    if kr == KERN_SUCCESS {
        return (info.phys_footprint, UInt64(max(0, info.ledger_phys_footprint_peak)))
    }
    return (0, 0)
}

func currentProcessCPUSeconds() -> Double {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    let user = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
    let sys = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
    return user + sys
}

func displayUUIDString(for screen: NSScreen) -> String {
    guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
        return "unknown"
    }
    let displayID = CGDirectDisplayID(num.uint32Value)
    if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
        return CFUUIDCreateString(nil, uuid) as String
    }
    return "id-\(displayID)"
}

// MARK: - Synthetic Telemetry Ring Buffer (Fixed Capacity, Deterministic Seed)

struct TelemetryPoint {
    var cpu: UInt8       // 0..100 integer quantized
    var pCore: UInt8     // 0..100
    var eCore: UInt8     // 0..100
    var memPct: UInt8    // 0..100
    var memPressure: UInt8 // 0=normal, 1=warn, 2=critical
    var memUsedTenthsGB: UInt16 // e.g. 224 -> 22.4 GB
    var netDownKBps: UInt32
    var netUpKBps: UInt32
}

final class SyntheticEngine {
    let capacity = 120
    var ring: [TelemetryPoint]
    var head: Int = 0
    var count: Int = 0
    private var rngState: UInt64 = 0x9E3779B97F4A7C15
    private var stepIndex: Int = 0
    private let unchanged: Bool

    init(unchanged: Bool) {
        self.unchanged = unchanged
        self.ring = Array(repeating: TelemetryPoint(
            cpu: 0, pCore: 0, eCore: 0, memPct: 0, memPressure: 0,
            memUsedTenthsGB: 0, netDownKBps: 0, netUpKBps: 0
        ), count: capacity)
        // Pre-populate 60 calm samples so graphs look realistic immediately
        for _ in 0..<60 {
            _ = nextSample(forceVary: true)
        }
    }

    private func nextRand() -> UInt64 {
        rngState ^= rngState >> 12
        rngState ^= rngState << 25
        rngState ^= rngState >> 27
        return rngState &* 0x2545F4914F6CDD1D
    }

    func nextSample(forceVary: Bool = false) -> TelemetryPoint {
        if unchanged && !forceVary && count > 0 {
            return ring[(head - 1 + capacity) % capacity]
        }
        stepIndex += 1
        let t = Double(stepIndex) * 0.14
        let noise = Int(nextRand() % 9) - 4
        let cpuVal = max(4, min(96, Int(24.0 + 18.0 * sin(t) + 10.0 * cos(t * 0.37)) + noise))
        let pVal = max(2, min(98, cpuVal + Int(nextRand() % 11) - 5))
        let eVal = max(6, min(92, Int(Double(cpuVal) * 0.75) + 8))
        let memTenths = UInt16(max(120, min(440, 214 + Int(18.0 * sin(t * 0.08)) + (noise / 2))))
        let memPct = UInt8(min(99, Int(memTenths) * 100 / 480))
        let pressure: UInt8 = memPct > 82 ? 2 : (memPct > 70 ? 1 : 0)
        let burst = (stepIndex % 23 < 4) ? UInt32(4200 + (nextRand() % 18000)) : UInt32(nextRand() % 180)
        let downKB = burst < 32 ? 0 : burst // Noise gate
        let upKB = (stepIndex % 29 < 3) ? UInt32(900 + (nextRand() % 4500)) : 0

        let pt = TelemetryPoint(
            cpu: UInt8(cpuVal),
            pCore: UInt8(pVal),
            eCore: UInt8(eVal),
            memPct: memPct,
            memPressure: pressure,
            memUsedTenthsGB: memTenths,
            netDownKBps: downKB,
            netUpKBps: upKB
        )
        ring[head] = pt
        head = (head + 1) % capacity
        if count < capacity { count += 1 }
        return pt
    }

    func latest() -> TelemetryPoint {
        return ring[(head - 1 + capacity) % capacity]
    }

    func historyValue(ageFromNewest offset: Int) -> TelemetryPoint {
        let idx = (head - 1 - offset + capacity * 2) % capacity
        return ring[idx]
    }
}

// MARK: - CoreText-Baked 2x Retina Monospace Glyph Atlas (8-bit Alpha Mask)

final class GlyphAtlas {
    let scale: CGFloat
    let fontSizePt: CGFloat
    let cellW: Int // pixels
    let cellH: Int // pixels
    let baselinePx: Int
    private var masks: [UInt8] // 95 glyphs * cellW * cellH
    private let firstChar: UInt8 = 32
    private let charCount: Int = 95

    init(fontSizePt: CGFloat, scale: CGFloat) {
        self.scale = scale
        self.fontSizePt = fontSizePt
        let pxSize = fontSizePt * scale
        let font = CTFontCreateWithName("SFMono-Medium" as CFString, pxSize, nil)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)

        var zeroUni: UniChar = 48 // '0'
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
                        data: raw.baseAddress,
                        width: cellW,
                        height: cellH,
                        bitsPerComponent: 8,
                        bytesPerRow: cellW,
                        space: grayCS,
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
                for p in 0..<(cellW * cellH) {
                    masks[dstOffset + p] = scratch[p]
                }
            }
        }
    }

    @inline(__always)
    func drawText(
        _ ascii: String,
        x: Int,
        y: Int,
        r: UInt8, g: UInt8, b: UInt8, a: UInt8,
        into buf: UnsafeMutablePointer<UInt8>,
        bufW: Int, bufH: Int, bytesPerRow: Int
    ) {
        var cursorX = x
        let baseAlpha = UInt32(a)
        for byte in ascii.utf8 {
            if byte >= firstChar && byte < firstChar + UInt8(charCount) {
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
                        // Premultiplied BGRA8 alpha blend over opaque/translucent surface
                        let db = UInt32(rowPtr[off + 0])
                        let dg = UInt32(rowPtr[off + 1])
                        let dr = UInt32(rowPtr[off + 2])
                        let da = UInt32(rowPtr[off + 3])
                        rowPtr[off + 0] = UInt8((UInt32(b) * sa + db * inv) / 255)
                        rowPtr[off + 1] = UInt8((UInt32(g) * sa + dg * inv) / 255)
                        rowPtr[off + 2] = UInt8((UInt32(r) * sa + dr * inv) / 255)
                        rowPtr[off + 3] = UInt8(min(255, sa + (da * inv) / 255))
                    }
                }
            }
            cursorX += cellW
        }
    }
}

// MARK: - Double-Buffered BGRA IOSurface Helper

final class DoubleBufferedIOSurface {
    let widthPx: Int
    let heightPx: Int
    private var surfaces: [IOSurfaceRef]
    private var backIndex: Int = 0

    init?(widthPx: Int, heightPx: Int) {
        self.widthPx = max(1, widthPx)
        self.heightPx = max(1, heightPx)
        let bpe = 4
        let bpr = ((self.widthPx * bpe + 63) / 64) * 64 // 64-byte aligned for Apple Silicon
        let allocSize = bpr * self.heightPx
        let props: [CFString: Any] = [
            kIOSurfaceWidth: self.widthPx,
            kIOSurfaceHeight: self.heightPx,
            kIOSurfaceBytesPerElement: bpe,
            kIOSurfaceBytesPerRow: bpr,
            kIOSurfaceAllocSize: allocSize,
            kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA
        ]
        guard let s0 = IOSurfaceCreate(props as CFDictionary),
              let s1 = IOSurfaceCreate(props as CFDictionary) else {
            return nil
        }
        self.surfaces = [s0, s1]
    }

    func drawAndSwap(_ body: (UnsafeMutablePointer<UInt8>, Int, Int, Int) -> Void) -> IOSurfaceRef {
        let surf = surfaces[backIndex]
        IOSurfaceLock(surf, [], nil)
        let ptr = IOSurfaceGetBaseAddress(surf).assumingMemoryBound(to: UInt8.self)
        let bpr = IOSurfaceGetBytesPerRow(surf)
        body(ptr, widthPx, heightPx, bpr)
        IOSurfaceUnlock(surf, [], nil)
        backIndex = 1 - backIndex
        return surf
    }
}

// MARK: - Low-Level Pixel Primitives (Premultiplied BGRA8)

@inline(__always)
func fillRectBGRA(
    _ buf: UnsafeMutablePointer<UInt8>,
    bufW: Int, bufH: Int, bpr: Int,
    x: Int, y: Int, w: Int, h: Int,
    r: UInt8, g: UInt8, b: UInt8, a: UInt8
) {
    let x0 = max(0, x)
    let y0 = max(0, y)
    let x1 = min(bufW, x + w)
    let y1 = min(bufH, y + h)
    if x0 >= x1 || y0 >= y1 { return }
    let pb = UInt8((UInt32(b) * UInt32(a)) / 255)
    let pg = UInt8((UInt32(g) * UInt32(a)) / 255)
    let pr = UInt8((UInt32(r) * UInt32(a)) / 255)
    for row in y0..<y1 {
        let rowPtr = buf.advanced(by: row * bpr)
        for col in x0..<x1 {
            let off = col * 4
            rowPtr[off + 0] = pb
            rowPtr[off + 1] = pg
            rowPtr[off + 2] = pr
            rowPtr[off + 3] = a
        }
    }
}

@inline(__always)
func drawDotMatrixChart(
    _ buf: UnsafeMutablePointer<UInt8>,
    bufW: Int, bufH: Int, bpr: Int,
    x: Int, y: Int, w: Int, h: Int,
    values: [UInt8], // 0..100 oldest..newest
    dotPx: Int, gapPx: Int,
    r: UInt8, g: UInt8, b: UInt8,
    accentThreshold: UInt8 = 78
) {
    let pitch = dotPx + gapPx
    let cols = min(values.count, max(1, w / pitch))
    let rows = max(1, h / pitch)
    let startIdx = values.count - cols

    for c in 0..<cols {
        let v = values[startIdx + c]
        let litRows = max(1, (Int(v) * rows + 50) / 100)
        let isHot = v >= accentThreshold
        let dr: UInt8 = isHot ? 235 : r
        let dg: UInt8 = isHot ? 168 : g
        let db: UInt8 = isHot ? 76 : b
        let pxX = x + c * pitch
        for rowIdx in 0..<rows {
            let pxY = y + (rows - 1 - rowIdx) * pitch
            if rowIdx < litRows {
                let alpha: UInt8 = (rowIdx == litRows - 1) ? 235 : 130
                fillRectBGRA(buf, bufW: bufW, bufH: bufH, bpr: bpr, x: pxX, y: pxY, w: dotPx, h: dotPx, r: dr, g: dg, b: db, a: alpha)
            } else {
                // Subtle calm background grid dot
                fillRectBGRA(buf, bufW: bufW, bufH: bufH, bpr: bpr, x: pxX, y: pxY, w: dotPx, h: dotPx, r: 255, g: 255, b: 255, a: 18)
            }
        }
    }
}

func formatNet(_ kbps: UInt32) -> String {
    if kbps == 0 { return "  0 KB/s" }
    if kbps < 1000 { return String(format: "%3u KB/s", kbps) }
    let mbps = Double(kbps) / 1000.0
    if mbps < 10.0 { return String(format: "%3.1f MB/s", mbps) }
    return String(format: "%3.0f MB/s", mbps)
}

// MARK: - Desktop Window Subclass

final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Naive Full-Screen NSView.draw() Control View

final class FullBitmapCanvasView: NSView {
    var engine: SyntheticEngine?
    var lastStamp: Int = 0
    var onDrawComplete: ((Double) -> Void)?

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        NSColor(calibratedRed: 0.043, green: 0.047, blue: 0.059, alpha: 1.0).setFill()
        dirtyRect.fill()

        guard let engine = engine else {
            let dtUs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000.0
            onDrawComplete?(dtUs)
            return
        }
        let pt = engine.latest()
        let inset = bounds.insetBy(dx: 28, dy: 48)
        let cardW = (inset.width - 32) / 3.0
        let cardH = min(220.0, inset.height * 0.42)
        let cardY = inset.minY + (inset.height - cardH) * 0.5

        let titles = ["CPU", "MEMORY", "NETWORK"]
        let vals = [
            String(format: "%2u%%  P:%2u E:%2u", pt.cpu, pt.pCore, pt.eCore),
            String(format: "%.1f GB  %@", Double(pt.memUsedTenthsGB) / 10.0, pt.memPressure == 0 ? "NOMINAL" : "PRESSURE"),
            "D \(formatNet(pt.netDownKBps))  U \(formatNet(pt.netUpKBps))"
        ]
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor(white: 0.58, alpha: 1.0)
        ]
        let valAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor(white: 0.92, alpha: 1.0)
        ]

        for i in 0..<3 {
            let rect = NSRect(x: inset.minX + CGFloat(i) * (cardW + 16), y: cardY, width: cardW, height: cardH)
            NSColor(calibratedRed: 0.068, green: 0.074, blue: 0.090, alpha: 1.0).setFill()
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            path.fill()
            NSColor(white: 1.0, alpha: 0.09).setStroke()
            path.lineWidth = 1.0
            path.stroke()

            (titles[i] as NSString).draw(at: NSPoint(x: rect.minX + 16, y: rect.maxY - 28), withAttributes: titleAttrs)
            (vals[i] as NSString).draw(at: NSPoint(x: rect.minX + 16, y: rect.maxY - 50), withAttributes: valAttrs)

            // Simple vector sparkline
            let line = NSBezierPath()
            line.lineWidth = 1.5
            NSColor(white: 0.80, alpha: 0.85).setStroke()
            let chartRect = NSRect(x: rect.minX + 16, y: rect.minY + 18, width: rect.width - 32, height: rect.height - 82)
            for s in 0..<60 {
                let sample = engine.historyValue(ageFromNewest: 59 - s)
                let norm: CGFloat
                switch i {
                case 0: norm = CGFloat(sample.cpu) / 100.0
                case 1: norm = CGFloat(sample.memPct) / 100.0
                default: norm = min(1.0, CGFloat(sample.netDownKBps) / 22000.0)
                }
                let px = chartRect.minX + CGFloat(s) / 59.0 * chartRect.width
                let py = chartRect.minY + norm * chartRect.height
                if s == 0 { line.move(to: NSPoint(x: px, y: py)) } else { line.line(to: NSPoint(x: px, y: py)) }
            }
            line.stroke()
        }
        let dtUs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000.0
        onDrawComplete?(dtUs)
    }
}

enum RenderOutcome {
    case completed(Double)
    case deferred
    case skipped
}

// MARK: - Per-Display Renderer Controller

final class DisplaySurfaceController {
    let displayUUID: String
    let screenName: String
    let mode: SpikeMode
    let window: DesktopWindow
    let scale: CGFloat
    let frameRect: NSRect
    let visibleRect: NSRect
    let safeTop: CGFloat

    // Occlusion tracking
    var isOccluded: Bool = false

    // IOSurface rendering state
    private var atlasSmall: GlyphAtlas?
    private var atlasMed: GlyphAtlas?
    private var horizonSurface: DoubleBufferedIOSurface?
    private var horizonLayer: CALayer?
    private var canvasSurfaces: [DoubleBufferedIOSurface] = []
    private var canvasLayers: [CALayer] = []

    // CoreAnimation rendering state
    private var caTextLayers: [CATextLayer] = []
    private var caPrevStrings: [String] = []
    private var caChartLayers: [CAShapeLayer] = []
    private var caChartRects: [CGRect] = []

    // FullBitmap control
    private var fullBitmapView: FullBitmapCanvasView?
    var onDeferredDrawComplete: ((Double) -> Void)?

    // Metal empty baseline
    private var metalDevice: MTLDevice?
    private var metalQueue: MTLCommandQueue?
    private var metalLayer: CAMetalLayer?

    private var lastRenderedKey: String = ""

    init(screen: NSScreen, mode: SpikeMode, levelOffset: Int, sharingNone: Bool) {
        self.displayUUID = displayUUIDString(for: screen)
        self.screenName = screen.localizedName
        self.mode = mode
        self.scale = screen.backingScaleFactor
        self.frameRect = screen.frame
        self.visibleRect = screen.visibleFrame
        self.safeTop = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)

        // Compute window geometry
        let winRect: NSRect
        let stripSize = NSSize(width: 520, height: 64)
        let dockOnLeft = (screen.visibleFrame.minX - screen.frame.minX) > 10
        let stripOriginX = dockOnLeft
            ? (screen.visibleFrame.maxX - stripSize.width - 20)
            : (screen.visibleFrame.minX + 20)
        let stripOriginY = screen.visibleFrame.minY + 20
        let stripScreenRect = NSRect(x: stripOriginX, y: stripOriginY, width: stripSize.width, height: stripSize.height)

        switch mode {
        case .horizonIOSurface, .horizonCA:
            winRect = stripScreenRect
        case .horizonFullWin, .canvasIOSurface, .canvasCA, .canvasFullBitmap, .metalEmpty:
            winRect = screen.frame
        case .shell:
            winRect = .zero
        }

        let win = DesktopWindow(
            contentRect: winRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + levelOffset)
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        win.ignoresMouseEvents = true
        win.hasShadow = false
        win.isReleasedWhenClosed = false
        win.isOpaque = (mode == .canvasFullBitmap)
        win.backgroundColor = .clear
        win.sharingType = sharingNone ? .none : .readOnly
        self.window = win

        setupLayers(winRect: winRect, stripScreenRect: stripScreenRect)
    }

    private func setupLayers(winRect: NSRect, stripScreenRect: NSRect) {
        if mode == .canvasFullBitmap {
            let v = FullBitmapCanvasView(frame: NSRect(origin: .zero, size: winRect.size))
            v.onDrawComplete = { [weak self] us in
                self?.onDeferredDrawComplete?(us)
            }
            window.contentView = v
            self.fullBitmapView = v
            return
        }

        let contentView = NSView(frame: NSRect(origin: .zero, size: winRect.size))
        contentView.wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: winRect.size)
        rootLayer.contentsScale = scale
        contentView.layer = rootLayer
        window.contentView = contentView

        switch mode {
        case .horizonIOSurface, .horizonFullWin:
            self.atlasSmall = GlyphAtlas(fontSizePt: 10.0, scale: scale)
            self.atlasMed = GlyphAtlas(fontSizePt: 13.0, scale: scale)
            let localOrigin = (mode == .horizonFullWin)
                ? CGPoint(x: stripScreenRect.minX - winRect.minX, y: stripScreenRect.minY - winRect.minY)
                : .zero
            let layer = CALayer()
            layer.frame = CGRect(origin: localOrigin, size: stripScreenRect.size)
            layer.contentsScale = scale
            layer.cornerRadius = 8
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.borderWidth = 1.0 / scale
            layer.borderColor = NSColor(white: 1.0, alpha: 0.10).cgColor
            rootLayer.addSublayer(layer)
            self.horizonLayer = layer
            self.horizonSurface = DoubleBufferedIOSurface(
                widthPx: Int(stripScreenRect.width * scale),
                heightPx: Int(stripScreenRect.height * scale)
            )

        case .horizonCA:
            let card = CALayer()
            card.frame = CGRect(origin: .zero, size: winRect.size)
            card.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.047, blue: 0.059, alpha: 0.86).cgColor
            card.cornerRadius = 8
            card.cornerCurve = .continuous
            card.borderWidth = 1.0 / scale
            card.borderColor = NSColor(white: 1.0, alpha: 0.10).cgColor
            rootLayer.addSublayer(card)

            let labels = ["CPU", "MEM", "NET"]
            let colW: CGFloat = 166
            for i in 0..<3 {
                let x = 12 + CGFloat(i) * colW
                let lbl = makeTextLayer(frame: CGRect(x: x, y: 40, width: 42, height: 14), fontSize: 10, color: NSColor(white: 0.56, alpha: 1))
                lbl.string = labels[i]
                card.addSublayer(lbl)

                let val = makeTextLayer(frame: CGRect(x: x + 36, y: 38, width: 120, height: 18), fontSize: 12.5, color: NSColor(white: 0.93, alpha: 1))
                card.addSublayer(val)
                caTextLayers.append(val)
                caPrevStrings.append("")

                let chartRect = CGRect(x: x, y: 10, width: 150, height: 22)
                let shape = CAShapeLayer()
                shape.frame = chartRect
                shape.fillColor = nil
                shape.strokeColor = NSColor(white: 0.80, alpha: 0.90).cgColor
                shape.lineWidth = 1.25
                shape.contentsScale = scale
                card.addSublayer(shape)
                caChartLayers.append(shape)
                caChartRects.append(chartRect)
            }

        case .canvasIOSurface:
            // Zero-bitmap matte root layer!
            rootLayer.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.047, blue: 0.059, alpha: 1.0).cgColor
            self.atlasSmall = GlyphAtlas(fontSizePt: 11.0, scale: scale)
            self.atlasMed = GlyphAtlas(fontSizePt: 15.0, scale: scale)

            let safeLocal = CGRect(
                x: (visibleRect.minX - frameRect.minX) + 24,
                y: (visibleRect.minY - frameRect.minY) + 24,
                width: visibleRect.width - 48,
                height: (frameRect.height - safeTop - (visibleRect.minY - frameRect.minY)) - 48
            )
            // 3 compact high-signal instrument modules inside the matte canvas (no full-screen bitmap!)
            let modW = min(380.0, floor((safeLocal.width - 32.0) / 3.0))
            let modH: CGFloat = 136.0
            let totalW = modW * 3.0 + 32.0
            let startX = safeLocal.minX + floor((safeLocal.width - totalW) * 0.5)
            let startY = safeLocal.minY + floor((safeLocal.height - modH) * 0.5)

            for i in 0..<3 {
                let rect = CGRect(x: startX + CGFloat(i) * (modW + 16), y: startY, width: modW, height: modH)
                let layer = CALayer()
                layer.frame = rect
                layer.contentsScale = scale
                layer.cornerRadius = 8
                layer.cornerCurve = .continuous
                layer.masksToBounds = true
                layer.borderWidth = 1.0 / scale
                layer.borderColor = NSColor(white: 1.0, alpha: 0.09).cgColor
                rootLayer.addSublayer(layer)
                canvasLayers.append(layer)
                if let s = DoubleBufferedIOSurface(widthPx: Int(modW * scale), heightPx: Int(modH * scale)) {
                    canvasSurfaces.append(s)
                }
            }

        case .canvasCA:
            rootLayer.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.047, blue: 0.059, alpha: 1.0).cgColor
            let safeLocal = CGRect(
                x: (visibleRect.minX - frameRect.minX) + 24,
                y: (visibleRect.minY - frameRect.minY) + 24,
                width: visibleRect.width - 48,
                height: (frameRect.height - safeTop - (visibleRect.minY - frameRect.minY)) - 48
            )
            let modW = min(380.0, floor((safeLocal.width - 32.0) / 3.0))
            let modH: CGFloat = 136.0
            let totalW = modW * 3.0 + 32.0
            let startX = safeLocal.minX + floor((safeLocal.width - totalW) * 0.5)
            let startY = safeLocal.minY + floor((safeLocal.height - modH) * 0.5)
            let titles = ["CPU", "MEMORY", "NETWORK"]

            for i in 0..<3 {
                let card = CALayer()
                card.frame = CGRect(x: startX + CGFloat(i) * (modW + 16), y: startY, width: modW, height: modH)
                card.backgroundColor = NSColor(calibratedRed: 0.068, green: 0.074, blue: 0.090, alpha: 1.0).cgColor
                card.cornerRadius = 8
                card.cornerCurve = .continuous
                card.borderWidth = 1.0 / scale
                card.borderColor = NSColor(white: 1.0, alpha: 0.09).cgColor
                rootLayer.addSublayer(card)

                let titleLayer = makeTextLayer(frame: CGRect(x: 16, y: modH - 28, width: 90, height: 15), fontSize: 11, color: NSColor(white: 0.55, alpha: 1))
                titleLayer.string = titles[i]
                card.addSublayer(titleLayer)

                let valLayer = makeTextLayer(frame: CGRect(x: 16, y: modH - 52, width: modW - 32, height: 22), fontSize: 15, color: NSColor(white: 0.94, alpha: 1))
                card.addSublayer(valLayer)
                caTextLayers.append(valLayer)
                caPrevStrings.append("")

                let chartRect = CGRect(x: 16, y: 14, width: modW - 32, height: 58)
                let shape = CAShapeLayer()
                shape.frame = chartRect
                shape.fillColor = nil
                shape.strokeColor = NSColor(white: 0.80, alpha: 0.90).cgColor
                shape.lineWidth = 1.5
                shape.contentsScale = scale
                card.addSublayer(shape)
                caChartLayers.append(shape)
                caChartRects.append(chartRect)
            }

        case .metalEmpty:
            let dev = MTLCreateSystemDefaultDevice()
            self.metalDevice = dev
            self.metalQueue = dev?.makeCommandQueue()
            let ml = CAMetalLayer()
            ml.device = dev
            ml.pixelFormat = .bgra8Unorm
            ml.framebufferOnly = true
            ml.frame = rootLayer.bounds
            ml.contentsScale = scale
            ml.drawableSize = CGSize(width: winRect.width * scale, height: winRect.height * scale)
            rootLayer.addSublayer(ml)
            self.metalLayer = ml
            if let drawable = ml.nextDrawable(), let q = metalQueue, let cb = q.makeCommandBuffer() {
                let rpd = MTLRenderPassDescriptor()
                rpd.colorAttachments[0].texture = drawable.texture
                rpd.colorAttachments[0].loadAction = .clear
                rpd.colorAttachments[0].storeAction = .store
                rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.043, green: 0.047, blue: 0.059, alpha: 1.0)
                if let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
                    enc.endEncoding()
                }
                cb.present(drawable)
                cb.commit()
            }

        case .shell, .canvasFullBitmap:
            break
        }
    }

    private func makeTextLayer(frame: CGRect, fontSize: CGFloat, color: NSColor) -> CATextLayer {
        let tl = CATextLayer()
        tl.frame = frame
        tl.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
        tl.fontSize = fontSize
        tl.foregroundColor = color.cgColor
        tl.contentsScale = scale
        tl.truncationMode = .end
        return tl
    }

    func show() {
        window.orderBack(nil)
    }

    func teardown() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        horizonLayer?.contents = nil
        for l in canvasLayers { l.contents = nil }
        CATransaction.commit()
        window.orderOut(nil)
        window.close()
    }

    func render(engine: SyntheticEngine, force: Bool = false) -> RenderOutcome {
        if isOccluded && !force { return .skipped }
        if mode == .shell || mode == .metalEmpty { return .skipped }

        let pt = engine.latest()
        let key = "\(pt.cpu)|\(pt.pCore)|\(pt.eCore)|\(pt.memUsedTenthsGB)|\(pt.memPressure)|\(pt.netDownKBps)|\(pt.netUpKBps)"
        if !force && key == lastRenderedKey {
            return .skipped
        }
        lastRenderedKey = key

        let t0 = DispatchTime.now().uptimeNanoseconds

        switch mode {
        case .horizonIOSurface, .horizonFullWin:
            if let surf = horizonSurface, let aSmall = atlasSmall, let aMed = atlasMed, let layer = horizonLayer {
                var cpuHist = [UInt8](repeating: 0, count: 44)
                var memHist = [UInt8](repeating: 0, count: 44)
                var netHist = [UInt8](repeating: 0, count: 44)
                for i in 0..<44 {
                    let h = engine.historyValue(ageFromNewest: 43 - i)
                    cpuHist[i] = h.cpu
                    memHist[i] = h.memPct
                    netHist[i] = UInt8(min(100, Int(h.netDownKBps) * 100 / 22000))
                }
                let s = Int(scale)
                let front = surf.drawAndSwap { ptr, w, h, bpr in
                    // Matte translucent dark plate (rgba 11, 12, 15, 0.86)
                    fillRectBGRA(ptr, bufW: w, bufH: h, bpr: bpr, x: 0, y: 0, w: w, h: h, r: 11, g: 12, b: 15, a: 220)
                    let colW = w / 3
                    let padX = 12 * s
                    let topY = 10 * s
                    let chartY = 32 * s
                    let chartH = 22 * s
                    let chartW = colW - 22 * s

                    // Col 0: CPU
                    aSmall.drawText("CPU", x: padX, y: topY + 3 * s, r: 145, g: 150, b: 162, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    aMed.drawText(String(format: "%2u%%", pt.cpu), x: padX + 30 * s, y: topY, r: 238, g: 240, b: 245, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    drawDotMatrixChart(ptr, bufW: w, bufH: h, bpr: bpr, x: padX, y: chartY, w: chartW, h: chartH, values: cpuHist, dotPx: 2 * s, gapPx: 1 * s, r: 210, g: 216, b: 226)

                    // Col 1: MEM
                    let x1 = colW + padX
                    aSmall.drawText("MEM", x: x1, y: topY + 3 * s, r: 145, g: 150, b: 162, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    let memStr = String(format: "%.1fG", Double(pt.memUsedTenthsGB) / 10.0)
                    let mr: UInt8 = pt.memPressure > 0 ? 235 : 238
                    let mg: UInt8 = pt.memPressure > 0 ? 168 : 240
                    let mb: UInt8 = pt.memPressure > 0 ? 76 : 245
                    aMed.drawText(memStr, x: x1 + 30 * s, y: topY, r: mr, g: mg, b: mb, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    drawDotMatrixChart(ptr, bufW: w, bufH: h, bpr: bpr, x: x1, y: chartY, w: chartW, h: chartH, values: memHist, dotPx: 2 * s, gapPx: 1 * s, r: 180, g: 192, b: 210)

                    // Col 2: NET
                    let x2 = colW * 2 + padX
                    aSmall.drawText("NET", x: x2, y: topY + 3 * s, r: 145, g: 150, b: 162, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    aMed.drawText(formatNet(pt.netDownKBps), x: x2 + 26 * s, y: topY, r: 238, g: 240, b: 245, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                    drawDotMatrixChart(ptr, bufW: w, bufH: h, bpr: bpr, x: x2, y: chartY, w: chartW, h: chartH, values: netHist, dotPx: 2 * s, gapPx: 1 * s, r: 170, g: 195, b: 215)
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.contents = front
                CATransaction.commit()
            }

        case .canvasIOSurface:
            if let aSmall = atlasSmall, let aMed = atlasMed {
                var hists: [[UInt8]] = [
                    [UInt8](repeating: 0, count: 60),
                    [UInt8](repeating: 0, count: 60),
                    [UInt8](repeating: 0, count: 60)
                ]
                for i in 0..<60 {
                    let h = engine.historyValue(ageFromNewest: 59 - i)
                    hists[0][i] = h.cpu
                    hists[1][i] = h.memPct
                    hists[2][i] = UInt8(min(100, Int(h.netDownKBps) * 100 / 22000))
                }
                let titles = ["CPU", "MEMORY", "NETWORK"]
                let vals = [
                    String(format: "%2u%%   P:%2u%%  E:%2u%%", pt.cpu, pt.pCore, pt.eCore),
                    String(format: "%.1f GB  %@", Double(pt.memUsedTenthsGB) / 10.0, pt.memPressure == 0 ? "NOMINAL" : "WARN"),
                    "D \(formatNet(pt.netDownKBps))  U \(formatNet(pt.netUpKBps))"
                ]
                let s = Int(scale)
                var fronts: [IOSurfaceRef] = []
                for idx in 0..<min(canvasSurfaces.count, canvasLayers.count) {
                    let surf = canvasSurfaces[idx]
                    let front = surf.drawAndSwap { ptr, w, h, bpr in
                        fillRectBGRA(ptr, bufW: w, bufH: h, bpr: bpr, x: 0, y: 0, w: w, h: h, r: 17, g: 19, b: 23, a: 255)
                        aSmall.drawText(titles[idx], x: 16 * s, y: 14 * s, r: 138, g: 144, b: 156, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                        aMed.drawText(vals[idx], x: 16 * s, y: 34 * s, r: 238, g: 240, b: 246, a: 255, into: ptr, bufW: w, bufH: h, bytesPerRow: bpr)
                        drawDotMatrixChart(ptr, bufW: w, bufH: h, bpr: bpr, x: 16 * s, y: 66 * s, w: w - 32 * s, h: h - 80 * s, values: hists[idx], dotPx: 2 * s, gapPx: 2 * s, r: 204, g: 212, b: 224)
                    }
                    fronts.append(front)
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for idx in 0..<fronts.count {
                    canvasLayers[idx].contents = fronts[idx]
                }
                CATransaction.commit()
            }

        case .horizonCA, .canvasCA:
            let newStrings: [String]
            if mode == .horizonCA {
                newStrings = [
                    String(format: "%2u%%", pt.cpu),
                    String(format: "%.1f GB", Double(pt.memUsedTenthsGB) / 10.0),
                    formatNet(pt.netDownKBps)
                ]
            } else {
                newStrings = [
                    String(format: "%2u%%   P:%2u%%  E:%2u%%", pt.cpu, pt.pCore, pt.eCore),
                    String(format: "%.1f GB  %@", Double(pt.memUsedTenthsGB) / 10.0, pt.memPressure == 0 ? "NOMINAL" : "WARN"),
                    "D \(formatNet(pt.netDownKBps))  U \(formatNet(pt.netUpKBps))"
                ]
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for idx in 0..<min(3, caTextLayers.count) {
                if caPrevStrings[idx] != newStrings[idx] {
                    caTextLayers[idx].string = newStrings[idx]
                    caPrevStrings[idx] = newStrings[idx]
                }
                let rect = caChartRects[idx]
                let path = CGMutablePath()
                let pts = 50
                for s in 0..<pts {
                    let h = engine.historyValue(ageFromNewest: pts - 1 - s)
                    let norm: CGFloat
                    switch idx {
                    case 0: norm = CGFloat(h.cpu) / 100.0
                    case 1: norm = CGFloat(h.memPct) / 100.0
                    default: norm = min(1.0, CGFloat(h.netDownKBps) / 22000.0)
                    }
                    let px = CGFloat(s) / CGFloat(pts - 1) * rect.width
                    let py = norm * rect.height
                    if s == 0 { path.move(to: CGPoint(x: px, y: py)) } else { path.addLine(to: CGPoint(x: px, y: py)) }
                }
                caChartLayers[idx].path = path
            }
            CATransaction.commit()

        case .canvasFullBitmap:
            fullBitmapView?.engine = engine
            fullBitmapView?.needsDisplay = true
            return .deferred

        case .shell, .metalEmpty:
            return .skipped
        }

        let dtUs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000.0
        return .completed(dtUs)
    }
}

// MARK: - App Coordinator (Pure AppKit, Zero SwiftUI)

final class SpikeCoordinator: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var cfg: SpikeConfig
    let engine: SyntheticEngine
    var statusItem: NSStatusItem?
    var menu: NSMenu?
    var statsMenuItem: NSMenuItem?
    var controllers: [DisplaySurfaceController] = []
    var timer: DispatchSourceTimer?
    let tickQueue = DispatchQueue(label: "com.cbzehner.desktop-spike.tick", qos: .utility)

    var ticks: Int = 0
    var blits: Int = 0
    var skippedUnchanged: Int = 0
    var skippedOccluded: Int = 0
    var renderUsSamples: [Double] = []
    var startUptime: Double = ProcessInfo.processInfo.systemUptime
    var warmupUptime: Double = 0
    var warmupCpuSeconds: Double = 0
    var warmupFootprintMB: Double = 0
    var hidden: Bool = false
    var screenDebounceWork: DispatchWorkItem?

    init(cfg: SpikeConfig) {
        self.cfg = cfg
        self.engine = SyntheticEngine(unchanged: cfg.unchanged)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        rebuildDisplays()
        startTimer()
        self.warmupUptime = ProcessInfo.processInfo.systemUptime
        self.warmupCpuSeconds = currentProcessCPUSeconds()
        self.warmupFootprintMB = Double(currentPhysFootprint().current) / 1_048_576.0

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParamsChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOcclusionChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil
        )

        if let dur = cfg.durationS {
            DispatchQueue.main.asyncAfter(deadline: .now() + dur) { [weak self] in
                self?.finishAndExit()
            }
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "waveform.path.ecg.rectangle", accessibilityDescription: "Desktop Spike")
            btn.image?.isTemplate = true
        }
        let m = NSMenu()
        m.delegate = self
        let statsItem = NSMenuItem(title: "Self: measuring…", action: nil, keyEquivalent: "")
        statsItem.isEnabled = false
        m.addItem(statsItem)
        self.statsMenuItem = statsItem
        m.addItem(.separator())

        for mode in SpikeMode.allCases {
            let mi = NSMenuItem(title: mode.label, action: #selector(selectMode(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = mode.rawValue
            mi.state = (mode == cfg.mode) ? .on : .off
            m.addItem(mi)
        }
        m.addItem(.separator())

        let hideItem = NSMenuItem(title: "Hide Wallpaper", action: #selector(toggleHide(_:)), keyEquivalent: "h")
        hideItem.target = self
        m.addItem(hideItem)

        let shareItem = NSMenuItem(title: "SharingType = .none", action: #selector(toggleSharing(_:)), keyEquivalent: "")
        shareItem.target = self
        shareItem.state = cfg.sharingNone ? .on : .off
        m.addItem(shareItem)

        m.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Spike", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        m.addItem(quitItem)

        item.menu = m
        self.statusItem = item
        self.menu = m
    }

    func menuWillOpen(_ menu: NSMenu) {
        let (fp, peak) = currentPhysFootprint()
        let elapsed = max(0.1, ProcessInfo.processInfo.systemUptime - startUptime)
        let cpuPct = (currentProcessCPUSeconds() / elapsed) * 100.0
        let fpMB = Double(fp) / 1_048_576.0
        let peakMB = Double(peak) / 1_048_576.0
        let occCount = controllers.filter(\.isOccluded).count
        statsMenuItem?.title = String(
            format: "Self: %.2f%% CPU · %.1f MB (peak %.1f) · %d scr (%d occ)",
            cpuPct, fpMB, peakMB, controllers.count, occCount
        )
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = SpikeMode(rawValue: raw) else { return }
        cfg.mode = m
        for item in menu?.items ?? [] {
            if let r = item.representedObject as? String {
                item.state = (r == raw) ? .on : .off
            }
        }
        rebuildDisplays()
        if !hidden {
            startTimer()
        } else {
            stopTimer()
        }
    }

    @objc private func toggleHide(_ sender: NSMenuItem) {
        hidden.toggle()
        sender.title = hidden ? "Show Wallpaper" : "Hide Wallpaper"
        if hidden {
            stopTimer()
            teardownDisplays()
        } else {
            rebuildDisplays()
            startTimer()
        }
    }

    @objc private func toggleSharing(_ sender: NSMenuItem) {
        cfg.sharingNone.toggle()
        sender.state = cfg.sharingNone ? .on : .off
        for c in controllers {
            c.window.sharingType = cfg.sharingNone ? .none : .readOnly
        }
    }

    @objc private func quitApp() {
        finishAndExit()
    }

    @objc private func handleScreenParamsChanged() {
        screenDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.rebuildDisplays()
        }
        screenDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    @objc private func handleOcclusionChanged(_ note: Notification) {
        guard let win = note.object as? NSWindow else { return }
        for c in controllers where c.window === win {
            let wasOccluded = c.isOccluded
            c.isOccluded = !win.occlusionState.contains(.visible)
            if wasOccluded && !c.isOccluded {
                _ = c.render(engine: engine, force: true)
            }
        }
    }

    private func teardownDisplays() {
        for c in controllers { c.teardown() }
        controllers.removeAll()
    }

    private func rebuildDisplays() {
        teardownDisplays()
        if hidden || cfg.mode == .shell { return }

        let screens: [NSScreen]
        if cfg.mainOnly, let main = NSScreen.main ?? NSScreen.screens.first {
            screens = [main]
        } else {
            screens = NSScreen.screens
        }

        for scr in screens {
            let ctrl = DisplaySurfaceController(
                screen: scr,
                mode: cfg.mode,
                levelOffset: cfg.levelOffset,
                sharingNone: cfg.sharingNone
            )
            ctrl.onDeferredDrawComplete = { [weak self] us in
                guard let self = self else { return }
                self.blits += 1
                if self.renderUsSamples.count < 10_000 {
                    self.renderUsSamples.append(us)
                }
            }
            ctrl.show()
            if case .completed(let us) = ctrl.render(engine: engine, force: true) {
                blits += 1
                renderUsSamples.append(us)
            }
            controllers.append(ctrl)
        }
    }

    private func startTimer() {
        stopTimer()
        if cfg.mode == .shell || cfg.mode == .metalEmpty || cfg.intervalMs <= 0 { return }
        let t = DispatchSource.makeTimerSource(queue: tickQueue)
        let leewayMs = min(250, max(5, cfg.intervalMs / 8))
        t.schedule(
            deadline: .now() + .milliseconds(cfg.intervalMs),
            repeating: .milliseconds(cfg.intervalMs),
            leeway: .milliseconds(leewayMs)
        )
        t.setEventHandler { [weak self] in
            self?.handleTick()
        }
        t.resume()
        self.timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func handleTick() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.hidden else { return }
            _ = self.engine.nextSample()
            self.ticks += 1
            for c in self.controllers {
                if c.isOccluded {
                    self.skippedOccluded += 1
                    continue
                }
                switch c.render(engine: self.engine, force: false) {
                case .completed(let us):
                    self.blits += 1
                    if self.renderUsSamples.count < 10_000 {
                        self.renderUsSamples.append(us)
                    }
                case .deferred:
                    break
                case .skipped:
                    self.skippedUnchanged += 1
                }
            }
        }
    }

    private func finishAndExit() {
        stopTimer()
        let (fp, peak) = currentPhysFootprint()
        let cpuS = currentProcessCPUSeconds()
        let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - startUptime)
        let steadyElapsed = max(0.001, ProcessInfo.processInfo.systemUptime - warmupUptime)
        let steadyCpuS = max(0.0, cpuS - warmupCpuSeconds)
        let sorted = renderUsSamples.sorted()
        let avgUs = sorted.isEmpty ? 0.0 : sorted.reduce(0, +) / Double(sorted.count)
        let p95Us = sorted.isEmpty ? 0.0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]

        let displaySummaries: [[String: Any]] = NSScreen.screens.map { s in
            [
                "name": s.localizedName,
                "uuid": displayUUIDString(for: s),
                "frame": "\(Int(s.frame.width))x\(Int(s.frame.height))",
                "visibleFrame": "\(Int(s.visibleFrame.width))x\(Int(s.visibleFrame.height))@(\(Int(s.visibleFrame.minX)),\(Int(s.visibleFrame.minY)))",
                "backingScale": s.backingScaleFactor,
                "backingPx": "\(Int(s.frame.width * s.backingScaleFactor))x\(Int(s.frame.height * s.backingScaleFactor))",
                "safeTop": Int(max(s.frame.maxY - s.visibleFrame.maxY, s.safeAreaInsets.top))
            ]
        }

        let summary: [String: Any] = [
            "mode": cfg.mode.rawValue,
            "intervalMs": cfg.intervalMs,
            "elapsedS": (elapsed * 100).rounded() / 100,
            "screensRendered": controllers.count,
            "displays": displaySummaries,
            "ticks": ticks,
            "blits": blits,
            "skippedUnchanged": skippedUnchanged,
            "skippedOccluded": skippedOccluded,
            "avgRenderUs": (avgUs * 10).rounded() / 10,
            "p95RenderUs": (p95Us * 10).rounded() / 10,
            "physFootprintMB": (Double(fp) / 1_048_576.0 * 100).rounded() / 100,
            "physFootprintPeakMB": (Double(peak) / 1_048_576.0 * 100).rounded() / 100,
            "warmupFootprintMB": (warmupFootprintMB * 100).rounded() / 100,
            "footprintDeltaMB": (((Double(fp) / 1_048_576.0) - warmupFootprintMB) * 100).rounded() / 100,
            "cpuSeconds": (cpuS * 10000).rounded() / 10000,
            "avgCpuPctOneCore": ((cpuS / elapsed) * 100.0 * 1000).rounded() / 1000,
            "steadyCpuSeconds": (steadyCpuS * 10000).rounded() / 10000,
            "steadyCpuPctOneCore": ((steadyCpuS / steadyElapsed) * 100.0 * 1000).rounded() / 1000
        ]

        if cfg.jsonOut, let data = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            print(str)
            fflush(stdout)
        } else {
            print("DesktopSpike Summary (\(cfg.mode.rawValue)):")
            print(String(format: "  Footprint: %.2f MiB (peak %.2f MiB)", Double(fp)/1_048_576.0, Double(peak)/1_048_576.0))
            print(String(format: "  CPU: %.4fs over %.2fs (%.3f%% of 1 core)", cpuS, elapsed, (cpuS/elapsed)*100.0))
            print(String(format: "  Ticks: %d | Blits: %d | Skipped(unchanged=%d, occluded=%d) | Render avg=%.1f us p95=%.1f us", ticks, blits, skippedUnchanged, skippedOccluded, avgUs, p95Us))
        }

        teardownDisplays()
        NSApp.terminate(nil)
    }
}

// MARK: - Main Entry

let config = parseArgs()
let app = NSApplication.shared
app.setActivationPolicy(.accessory) // LSUIElement equivalent: no Dock icon, menu bar only
let delegate = SpikeCoordinator(cfg: config)
app.delegate = delegate
app.run()
