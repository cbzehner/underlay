import AppKit
import CoreGraphics
import CoreText
import IOSurface
import QuartzCore
import UnderlayRuntime
import TelemetryCore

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
        let font = NSFont.monospacedSystemFont(ofSize: pxSize, weight: .medium) as CTFont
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

final class GlyphAtlasCache {
    static let shared = GlyphAtlasCache()
    private var atlases: [String: GlyphAtlas] = [:]
    func atlas(size: CGFloat, scale: CGFloat) -> GlyphAtlas {
        let key = "\(Int((size * 10).rounded()))-\(Int((scale * 100).rounded()))"
        if let atlas = atlases[key] { return atlas }
        let atlas = GlyphAtlas(fontSizePt: size, scale: scale)
        atlases[key] = atlas
        return atlas
    }
}

final class SurfaceSlot {
    let layer = CALayer()
    let width: Int, height: Int
    let scale: CGFloat
    private var surfaces: [IOSurfaceRef]
    private var index = 0
    init?(frame: CGRect, scale: CGFloat) {
        self.scale = scale
        width = max(1, Int((frame.width * scale).rounded()))
        height = max(1, Int((frame.height * scale).rounded()))
        let row = (width * 4 + 63) & ~63
        let properties: [CFString: Any] = [kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: 4, kIOSurfaceBytesPerRow: row, kIOSurfaceAllocSize: row * height, kIOSurfacePixelFormat: 0x42475241]
        guard let first = IOSurfaceCreate(properties as CFDictionary), let second = IOSurfaceCreate(properties as CFDictionary) else { return nil }
        surfaces = [first, second]
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        layer.frame = frame
        layer.contentsScale = scale
        layer.isOpaque = false
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }
    func draw(_ body: (UnsafeMutablePointer<UInt8>, Int) -> Void) -> IOSurfaceRef? {
        let surface = surfaces[index]
        guard IOSurfaceLock(surface, [], nil) == KERN_SUCCESS else { return nil }
        defer { IOSurfaceUnlock(surface, [], nil) }
        let base = IOSurfaceGetBaseAddress(surface)
        body(base.assumingMemoryBound(to: UInt8.self), IOSurfaceGetBytesPerRow(surface))
        index = 1 - index
        return surface
    }
    func present(_ surface: IOSurfaceRef) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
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
}

private struct RenderSignature: Equatable {
    let telemetry: QuantizedTelemetry
    let details: [Int]
    let bars: [[Int]]
}

final class DisplaySurfaceController {
    let identity: DisplayIdentity
    let window: DesktopWindow
    let layout: DisplayLayout
    private var slots: [SurfaceSlot] = []
    private var signature: RenderSignature?
    var isOccluded: Bool { !window.occlusionState.contains(.visible) }
    init?(screen: NSScreen, layout: DisplayLayout, hideInScreenCapture: Bool) {
        guard layout != .off, let identity = DisplayIdentity(screen: screen) else { return nil }
        self.identity = identity; self.layout = layout
        let visible = screen.visibleFrame
        let right = visible.minX > screen.frame.minX + 1
        let bounds = layout == .horizon ? NSRect(x: right ? visible.maxX - 538 : visible.minX + 18, y: visible.minY + 18, width: 520, height: 64) : screen.frame
        window = DesktopWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.ignoresMouseEvents = true; window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isOpaque = false; window.backgroundColor = .clear
        window.sharingType = hideInScreenCapture ? .none : .readOnly
        let view = NSView(frame: NSRect(origin: .zero, size: bounds.size))
        view.wantsLayer = true
        let root = CALayer()
        withDisabledActions {
            root.frame = view.bounds; root.isOpaque = false; root.backgroundColor = nil
            view.layer = root
        }
        window.contentView = view
        let x = visible.minX - bounds.minX + 18, y = visible.minY - bounds.minY + 18
        let frames = layout == .horizon ? [CGRect(origin: .zero, size: bounds.size)] : [CGRect(x: x, y: y, width: 300, height: 104), CGRect(x: x + 318, y: y, width: 300, height: 104), CGRect(x: visible.maxX - bounds.minX - 298, y: y, width: 280, height: 88)]
        for frame in frames {
            guard let slot = SurfaceSlot(frame: frame, scale: screen.backingScaleFactor) else { return nil }
            withDisabledActions { root.addSublayer(slot.layer) }
            slots.append(slot)
        }
        window.orderFrontRegardless()
    }
    func teardown() { window.orderOut(nil); slots.removeAll() }
    private func bars(_ values: [Double], count: Int, maxValue: Double = 1) -> [Int] {
        let tail = values.suffix(count).map { Int((min(1, max(0, $0 / maxValue)) * 8).rounded()) }
        return Array(repeating: 0, count: max(0, count - tail.count)) + tail
    }
    func render(frame: RenderFrame, force: Bool = false) -> Double? {
        let s = frame.snapshot, q = s.quantized
        let cpu = bars(frame.cpuHistory, count: layout == .horizon ? 18 : 36)
        let memory = bars(frame.memoryHistory, count: layout == .horizon ? 18 : 36)
        let netMax = max(1024, max(frame.netRxHistory.suffix(32).max() ?? 0, frame.netTxHistory.suffix(32).max() ?? 0))
        let rx = bars(frame.netRxHistory, count: 32, maxValue: netMax), tx = bars(frame.netTxHistory, count: 32, maxValue: netMax)
        func tenthsGiB(_ bytes: UInt64) -> Int { Int((Double(bytes) / 1_073_741_824 * 10).rounded()) }
        let detail = layout == .canvas ? [Int((s.cpu.user * 100).rounded()), Int((s.cpu.system * 100).rounded())] + s.cpu.perCoreBusy.map { Int(($0 * 8).rounded()) } + [s.memory.appBytes, s.memory.wiredBytes, s.memory.compressedBytes, s.memory.swapUsedBytes].map { tenthsGiB($0) } : [s.memory.swapUsedBytes >= 1_073_741_824 ? tenthsGiB(s.memory.swapUsedBytes) : -1]
        let next = RenderSignature(telemetry: q, details: detail, bars: layout == .horizon ? [cpu, memory] : [cpu, memory, rx, tx])
        guard force || next != signature else { return nil }
        let start = DispatchTime.now().uptimeNanoseconds
        let pressure: String
        let pressureColor: (UInt8, UInt8, UInt8)
        switch s.memory.pressure {
        case .normal: (pressure, pressureColor) = ("NORM", (145, 155, 170))
        case .warning: (pressure, pressureColor) = ("WARN", (235, 168, 76))
        case .critical: (pressure, pressureColor) = ("CRIT", (225, 78, 93))
        case .unknown: (pressure, pressureColor) = ("N/A", (145, 155, 170))
        }
        func rate(_ kb: Int) -> String { kb == 0 ? "0 B/s" : kb < 1024 ? "\(kb) K/s" : String(format: "%.1f M/s", Double(kb) / 1024) }
        func gib(_ bytes: UInt64) -> String { String(format: "%.1f", Double(tenthsGiB(bytes)) / 10.0) }
        for (i, slot) in slots.enumerated() {
            let scale = slot.scale, atlas = GlyphAtlasCache.shared.atlas(size: 11, scale: scale)
            guard let surface = slot.draw({ ptr, row in
                func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: (UInt8, UInt8, UInt8, UInt8)) {
                    fillRectBGRA(ptr, bufW: slot.width, bufH: slot.height, bpr: row, x: Int(x * scale), y: Int(y * scale), w: max(1, Int(w * scale)), h: max(1, Int(h * scale)), r: color.0, g: color.1, b: color.2, a: color.3)
                }
                func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ color: (UInt8, UInt8, UInt8) = (230, 233, 238)) {
                    atlas.drawText(value, x: Int(x * scale), y: Int(y * scale), r: color.0, g: color.1, b: color.2, a: 255, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: row)
                }
                func chart(_ values: [Int], _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: (UInt8, UInt8, UInt8, UInt8)) {
                    guard !values.isEmpty else { return }
                    let step = width / CGFloat(values.count)
                    for (j, value) in values.enumerated() where value > 0 {
                        let bh = max(1 / scale, height * CGFloat(value) / 8)
                        rect(x + CGFloat(j) * step, y + height - bh, max(1, step - 1), bh, color)
                    }
                }
                rect(0, 0, CGFloat(slot.width) / scale, CGFloat(slot.height) / scale, (11, 12, 15, 214))
                let w = CGFloat(slot.width) / scale, h = CGFloat(slot.height) / scale
                rect(0, 0, w, 1 / scale, (55, 59, 67, 255)); rect(0, h - 1 / scale, w, 1 / scale, (55, 59, 67, 255)); rect(0, 0, 1 / scale, h, (55, 59, 67, 255)); rect(w - 1 / scale, 0, 1 / scale, h, (55, 59, 67, 255))
                if layout == .horizon {
                    text(String(format: "CPU %3d%%", q.cpuPercent), 12, 12); chart(cpu, 84, 13, 88, 13, (165, 183, 203, 255))
                    text(String(format: "MEM %3d%%", q.memoryPercent), 186, 12); text(pressure, 262, 12, pressureColor); chart(memory, 308, 13, 88, 13, (165, 183, 203, 255))
                    let swap = s.memory.swapUsedBytes >= 1_073_741_824 ? "  SWP \(gib(s.memory.swapUsedBytes))G" : ""
                    text("NET \(q.networkInterface)  DN \(rate(q.rxKBPerSec))  UP \(rate(q.txKBPerSec))\(swap)", 12, 37)
                } else if i == 0 {
                    text("CPU \(q.cpuPercent)%  USR \(Int((s.cpu.user * 100).rounded())) SYS \(Int((s.cpu.system * 100).rounded()))", 12, 12)
                    chart(cpu, 12, 34, 276, 34, (165, 183, 203, 255)); chart(s.cpu.perCoreBusy.map { Int(($0 * 8).rounded()) }, 12, 76, 276, 16, (120, 150, 175, 255))
                } else if i == 1 {
                    text("MEM \(q.memoryPercent)%", 12, 12); text(pressure, 100, 12, pressureColor)
                    text("APP \(gib(s.memory.appBytes)) WIR \(gib(s.memory.wiredBytes))", 12, 30)
                    text("CMP \(gib(s.memory.compressedBytes)) SWP \(gib(s.memory.swapUsedBytes))", 12, 46)
                    chart(memory, 12, 66, 276, 26, (165, 183, 203, 255))
                } else {
                    text("NET \(q.networkInterface)", 12, 12); text("DN \(rate(q.rxKBPerSec))  UP \(rate(q.txKBPerSec))", 12, 30)
                    chart(rx, 12, 50, 124, 26, (165, 183, 203, 255)); chart(tx, 144, 50, 124, 26, (120, 150, 175, 255))
                }
            }) else { return nil }
            slot.present(surface)
        }
        signature = next
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
    }
}
