import CoreGraphics
import QuartzCore
import UnderlayRuntime

private func themeCGColor(_ c: RGBA8, alphaScale: Double = 1.0) -> CGColor {
    let a = min(1, max(0, (Double(c.a) / 255.0) * alphaScale))
    return CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: CGFloat(a))
}

private func disableChromeActions(_ layer: CALayer) {
    layer.actions = [
        "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
        "backgroundColor": NSNull(), "borderColor": NSNull(), "borderWidth": NSNull(),
        "cornerRadius": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
    ]
}

final class ThemeChromeTemplates {
    static let shared = ThemeChromeTemplates()

    private struct FrameKey: Hashable {
        let frameStyle: ThemeFrameStyle
        let scrim: RGBA8
        let border: RGBA8
        let accent: RGBA8
        let secondary: RGBA8
        let cornerRadiusPx: Int
        let scaleBucket: Int
        let isCompact: Bool
        let borderless: Bool
    }

    private struct ElbowKey: Hashable {
        let color: RGBA8
        let bg: RGBA8
        let scaleBucket: Int
    }

    private var frameCache: [FrameKey: CGImage] = [:]
    private var elbowCache: [ElbowKey: CGImage] = [:]

    func frameImage(
        frameStyle: ThemeFrameStyle,
        scrim: RGBA8,
        border: RGBA8,
        accent: RGBA8,
        secondary: RGBA8,
        cornerRadius: Double,
        scale: CGFloat,
        isCompact: Bool,
        borderless: Bool = false
    ) -> CGImage? {
        let sBucket = scale >= 1.5 ? 2 : 1
        let clampedRadius = cornerRadius.isFinite ? min(64.0, max(0.0, cornerRadius)) : 0.0
        let key = FrameKey(
            frameStyle: frameStyle, scrim: scrim, border: border, accent: accent, secondary: secondary,
            cornerRadiusPx: Int((clampedRadius * 2).rounded()), scaleBucket: sBucket, isCompact: isCompact,
            borderless: borderless
        )
        if let hit = frameCache[key] { return hit }
        if frameCache.count >= 64 { frameCache.removeAll() }

        let ptSize: CGFloat = isCompact ? 48 : 64
        let pxSize = Int(ptSize) * sBucket
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: pxSize, height: pxSize, bitsPerComponent: 8, bytesPerRow: pxSize * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        let s = CGFloat(sBucket)
        ctx.scaleBy(x: s, y: s)
        ctx.clear(CGRect(x: 0, y: 0, width: ptSize, height: ptSize))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let w = ptSize, h = ptSize

        if borderless {
            let r = CGFloat(min(14, max(0, clampedRadius)))
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(path); ctx.fillPath()
            guard let img = ctx.makeImage() else { return nil }
            frameCache[key] = img
            return img
        }

        switch frameStyle {
        case .terminalBox:
            let r = CGFloat(min(10, max(0, clampedRadius)))
            let rect = CGRect(x: 0.5, y: 0.5, width: w - 1, height: h - 1)
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(path); ctx.fillPath()
            ctx.setStrokeColor(themeCGColor(border))
            ctx.setLineWidth(1.0 / s)
            ctx.addPath(path); ctx.strokePath()

        case .esperFrame:
            // Blade Runner Esper console: asymmetric 45-degree chamfered inspection glass + chromatic offset registration
            let cut: CGFloat = isCompact ? 7 : 12
            let outer = CGMutablePath()
            outer.move(to: CGPoint(x: 0.5, y: 0.5))
            outer.addLine(to: CGPoint(x: w - cut, y: 0.5))
            outer.addLine(to: CGPoint(x: w - 0.5, y: cut))
            outer.addLine(to: CGPoint(x: w - 0.5, y: h - 0.5))
            outer.addLine(to: CGPoint(x: cut, y: h - 0.5))
            outer.addLine(to: CGPoint(x: 0.5, y: h - cut))
            outer.closeSubpath()

            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(outer); ctx.fillPath()

            // Subtle chromatic registration ghost offset by 1pt on top-right edge
            ctx.saveGState()
            ctx.translateBy(x: -1.0, y: 0.8)
            ctx.setStrokeColor(themeCGColor(secondary, alphaScale: 0.42))
            ctx.setLineWidth(1.0)
            ctx.addPath(outer); ctx.strokePath()
            ctx.restoreGState()

            // Primary warm amber chamfer border
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.92))
            ctx.setLineWidth(1.25)
            ctx.addPath(outer); ctx.strokePath()

            // Inner hairline registration rule
            let inset: CGFloat = 3.5
            let innerCut = max(2, cut - 2)
            let inner = CGMutablePath()
            inner.move(to: CGPoint(x: inset, y: inset))
            inner.addLine(to: CGPoint(x: w - innerCut, y: inset))
            inner.addLine(to: CGPoint(x: w - inset, y: innerCut))
            inner.addLine(to: CGPoint(x: w - inset, y: h - inset))
            inner.addLine(to: CGPoint(x: innerCut, y: h - inset))
            inner.addLine(to: CGPoint(x: inset, y: h - innerCut))
            inner.closeSubpath()
            ctx.setStrokeColor(themeCGColor(accent, alphaScale: 0.28))
            ctx.setLineWidth(0.75)
            ctx.addPath(inner); ctx.strokePath()

            // Esper crop corner ticks (top-left & bottom-right)
            ctx.setStrokeColor(themeCGColor(accent, alphaScale: 0.95))
            ctx.setLineWidth(2.0)
            let tick: CGFloat = isCompact ? 6 : 9
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 1, y: h - 1 - tick)); ctx.addLine(to: CGPoint(x: 1, y: h - 1)); ctx.addLine(to: CGPoint(x: 1 + tick, y: h - 1))
            ctx.move(to: CGPoint(x: w - 1 - tick, y: 1)); ctx.addLine(to: CGPoint(x: w - 1, y: 1)); ctx.addLine(to: CGPoint(x: w - 1, y: 1 + tick))
            ctx.strokePath()

        case .quakeArmor:
            // Quake forged-iron & tarnished bronze beveled armor plate with 4 corner bolt rivets
            let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.fill(fullRect)

            // Outer dark iron lip
            ctx.setStrokeColor(CGColor(red: 0.04, green: 0.02, blue: 0.01, alpha: 0.95))
            ctx.setLineWidth(2.0)
            ctx.stroke(CGRect(x: 1, y: 1, width: w - 2, height: h - 2))

            // 3D beveled metallic ridge: bright warm bronze top & left, shadowed rust bottom & right
            let topLeftCol = themeCGColor(accent, alphaScale: 0.78)
            let botRightCol = themeCGColor(border, alphaScale: 0.45)
            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(topLeftCol)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 2.25, y: 2.25))
            ctx.addLine(to: CGPoint(x: 2.25, y: h - 2.25))
            ctx.addLine(to: CGPoint(x: w - 2.25, y: h - 2.25))
            ctx.strokePath()

            ctx.setStrokeColor(botRightCol)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 2.25, y: 2.25))
            ctx.addLine(to: CGPoint(x: w - 2.25, y: 2.25))
            ctx.addLine(to: CGPoint(x: w - 2.25, y: h - 2.25))
            ctx.strokePath()

            // Recessed inner groove
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.32))
            ctx.setLineWidth(0.75)
            ctx.stroke(CGRect(x: 4.5, y: 4.5, width: w - 9, height: h - 9))

            // Four metallic corner bolt rivets
            let rivetR: CGFloat = isCompact ? 1.8 : 2.3
            let off: CGFloat = isCompact ? 5.5 : 6.5
            let rivets = [
                CGPoint(x: off, y: off),
                CGPoint(x: w - off, y: off),
                CGPoint(x: off, y: h - off),
                CGPoint(x: w - off, y: h - off),
            ]
            for pt in rivets {
                // Dark recess ring
                ctx.setFillColor(CGColor(red: 0.05, green: 0.03, blue: 0.02, alpha: 0.95))
                ctx.fillEllipse(in: CGRect(x: pt.x - rivetR - 0.8, y: pt.y - rivetR - 0.8, width: (rivetR + 0.8) * 2, height: (rivetR + 0.8) * 2))
                // Bronze rivet head
                ctx.setFillColor(themeCGColor(accent, alphaScale: 0.88))
                ctx.fillEllipse(in: CGRect(x: pt.x - rivetR, y: pt.y - rivetR, width: rivetR * 2, height: rivetR * 2))
                // Specular highlight dot
                ctx.setFillColor(CGColor(red: 1.0, green: 0.93, blue: 0.78, alpha: 0.85))
                ctx.fillEllipse(in: CGRect(x: pt.x - rivetR * 0.5, y: pt.y + rivetR * 0.1, width: rivetR * 0.65, height: rivetR * 0.65))
            }

        case .spartanVisor:
            // Halo UNSC MJOLNIR symmetrical 45-degree chamfered tactical visor glass
            let cut: CGFloat = isCompact ? 7 : 11
            let oct = CGMutablePath()
            oct.move(to: CGPoint(x: cut, y: 0.75))
            oct.addLine(to: CGPoint(x: w - cut, y: 0.75))
            oct.addLine(to: CGPoint(x: w - 0.75, y: cut))
            oct.addLine(to: CGPoint(x: w - 0.75, y: h - cut))
            oct.addLine(to: CGPoint(x: w - cut, y: h - 0.75))
            oct.addLine(to: CGPoint(x: cut, y: h - 0.75))
            oct.addLine(to: CGPoint(x: 0.75, y: h - cut))
            oct.addLine(to: CGPoint(x: 0.75, y: cut))
            oct.closeSubpath()

            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(oct); ctx.fillPath()

            // Soft cyan visor halo stroke + crisp bright core
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.35))
            ctx.setLineWidth(3.0)
            ctx.addPath(oct); ctx.strokePath()

            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.92))
            ctx.setLineWidth(1.1)
            ctx.addPath(oct); ctx.strokePath()

            // Thick glowing angled corner brackets along the 4 chamfers
            ctx.setStrokeColor(themeCGColor(accent, alphaScale: 0.98))
            ctx.setLineWidth(2.4)
            let bExt: CGFloat = 5
            let corners: [[CGPoint]] = [
                [CGPoint(x: cut + bExt, y: 1.2), CGPoint(x: cut, y: 1.2), CGPoint(x: 1.2, y: cut), CGPoint(x: 1.2, y: cut + bExt)],
                [CGPoint(x: w - cut - bExt, y: 1.2), CGPoint(x: w - cut, y: 1.2), CGPoint(x: w - 1.2, y: cut), CGPoint(x: w - 1.2, y: cut + bExt)],
                [CGPoint(x: cut + bExt, y: h - 1.2), CGPoint(x: cut, y: h - 1.2), CGPoint(x: 1.2, y: h - cut), CGPoint(x: 1.2, y: h - cut - bExt)],
                [CGPoint(x: w - cut - bExt, y: h - 1.2), CGPoint(x: w - cut, y: h - 1.2), CGPoint(x: w - 1.2, y: h - cut), CGPoint(x: w - 1.2, y: h - cut - bExt)],
            ]
            for pts in corners {
                ctx.beginPath()
                ctx.move(to: pts[0])
                for p in pts.dropFirst() { ctx.addLine(to: p) }
                ctx.strokePath()
            }

        case .arcReactor:
            // Stark holographic floating glass with precision corner targeting reticles (+) and delicate cyan border
            let r: CGFloat = 3
            let rect = CGRect(x: 1, y: 1, width: w - 2, height: h - 2)
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(path); ctx.fillPath()

            // Delicate holographic glass hairline
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.42))
            ctx.setLineWidth(0.9)
            ctx.addPath(path); ctx.strokePath()

            // Corner holographic precision reticles (+) + micro brackets
            let arm: CGFloat = isCompact ? 6 : 9
            ctx.setStrokeColor(themeCGColor(accent, alphaScale: 0.95))
            ctx.setLineWidth(1.5)
            let cPts = [
                (CGPoint(x: 1.5, y: 1.5), CGFloat(1), CGFloat(1)),
                (CGPoint(x: w - 1.5, y: 1.5), CGFloat(-1), CGFloat(1)),
                (CGPoint(x: 1.5, y: h - 1.5), CGFloat(1), CGFloat(-1)),
                (CGPoint(x: w - 1.5, y: h - 1.5), CGFloat(-1), CGFloat(-1)),
            ]
            for (pt, dx, dy) in cPts {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: pt.x, y: pt.y + dy * arm))
                ctx.addLine(to: pt)
                ctx.addLine(to: CGPoint(x: pt.x + dx * arm, y: pt.y))
                ctx.strokePath()
                // Tiny glowing corner node dot
                ctx.setFillColor(themeCGColor(secondary, alphaScale: 0.95))
                ctx.fillEllipse(in: CGRect(x: pt.x + dx * 4.5 - 1.2, y: pt.y + dy * 4.5 - 1.2, width: 2.4, height: 2.4))
            }

        case .crtPhosphor:
            // 1980s monochrome P3 amber CRT glass with double-line ASCII box-drawing bezel & subtle outer tube edge
            let r: CGFloat = isCompact ? 2 : 5
            let outerRect = CGRect(x: 0.5, y: 0.5, width: w - 1, height: h - 1)
            let outerPath = CGPath(roundedRect: outerRect, cornerWidth: r, cornerHeight: r, transform: nil)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(outerPath); ctx.fillPath()

            // Phosphor glow under outer border
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.28))
            ctx.setLineWidth(3.5)
            ctx.addPath(outerPath); ctx.strokePath()

            // Crisp outer amber line
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.92))
            ctx.setLineWidth(1.1)
            ctx.addPath(outerPath); ctx.strokePath()

            // Inner double-line phosphor box border (ASCII ╔═══╗ feel)
            let inRect = CGRect(x: 3.5, y: 3.5, width: w - 7, height: h - 7)
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.42))
            ctx.setLineWidth(0.75)
            ctx.stroke(inRect)

            // Crisp corner '+' phosphor ticks
            ctx.setFillColor(themeCGColor(accent, alphaScale: 0.98))
            for cx in [3.5, w - 3.5] {
                for cy in [3.5, h - 3.5] {
                    ctx.fill(CGRect(x: cx - 1.5, y: cy - 1.5, width: 3.0, height: 3.0))
                }
            }

        case .lcarsElbow:
            // Authentic LCARS deep jet-black rounded interior well (zero hairline border — pure flat blocks carry chrome)
            let r: CGFloat = isCompact ? 10 : 12
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.addPath(path); ctx.fillPath()

        case .avionicsBezel:
            // Boeing/Airbus EFIS matte recessed instrument bezel + white corner instrument ticks
            let rect = CGRect(x: 0.5, y: 0.5, width: w - 1, height: h - 1)
            ctx.setFillColor(themeCGColor(scrim))
            ctx.fill(rect)

            // Outer dark cockpit housing lip
            ctx.setStrokeColor(CGColor(red: 0.02, green: 0.03, blue: 0.04, alpha: 0.95))
            ctx.setLineWidth(2.0)
            ctx.stroke(CGRect(x: 1, y: 1, width: w - 2, height: h - 2))

            // Crisp metallic slate inner display bezel
            ctx.setStrokeColor(themeCGColor(border, alphaScale: 0.85))
            ctx.setLineWidth(1.0)
            ctx.stroke(CGRect(x: 2.5, y: 2.5, width: w - 5, height: h - 5))

            // Four subtle instrument corner index ticks
            ctx.setStrokeColor(CGColor(red: 0.88, green: 0.92, blue: 0.96, alpha: 0.55))
            ctx.setLineWidth(1.0)
            let t: CGFloat = 5
            let corners: [(CGPoint, CGFloat, CGFloat)] = [
                (CGPoint(x: 2.5, y: 2.5), 1, 1),
                (CGPoint(x: w - 2.5, y: 2.5), -1, 1),
                (CGPoint(x: 2.5, y: h - 2.5), 1, -1),
                (CGPoint(x: w - 2.5, y: h - 2.5), -1, -1),
            ]
            for (pt, dx, dy) in corners {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: pt.x, y: pt.y + dy * t))
                ctx.addLine(to: pt)
                ctx.addLine(to: CGPoint(x: pt.x + dx * t, y: pt.y))
                ctx.strokePath()
            }
        }

        guard let img = ctx.makeImage() else { return nil }
        frameCache[key] = img
        return img
    }

    /// Tiny shared concave inner-sweep fillet for the LCARS top-left elbow (16x16pt @ scale).
    func lcarsInnerFillet(color: RGBA8, bg: RGBA8, scale: CGFloat) -> CGImage? {
        let sBucket = scale >= 1.5 ? 2 : 1
        let key = ElbowKey(color: color, bg: bg, scaleBucket: sBucket)
        if let hit = elbowCache[key] { return hit }
        if elbowCache.count >= 32 { elbowCache.removeAll() }

        let pt: CGFloat = 16
        let px = Int(pt) * sBucket
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.scaleBy(x: CGFloat(sBucket), y: CGFloat(sBucket))
        ctx.clear(CGRect(x: 0, y: 0, width: pt, height: pt))
        ctx.setAllowsAntialiasing(true)

        // CoreGraphics origin is bottom-left: top-left corner is (0, pt), inner sweep curves down-right to (pt, 0)
        // Fill the concave top-left wedge in `color`: (0, pt) -> (pt, pt) -> arc concave down to (0, 0) -> close!
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: pt))
        path.addLine(to: CGPoint(x: pt, y: pt))
        path.addArc(center: CGPoint(x: pt, y: 0), radius: pt, startAngle: .pi * 0.5, endAngle: .pi, clockwise: false)
        path.closeSubpath()
        ctx.setFillColor(themeCGColor(color, alphaScale: 1.0))
        ctx.addPath(path)
        ctx.fillPath()

        guard let img = ctx.makeImage() else { return nil }
        elbowCache[key] = img
        return img
    }
}

/// Manages per-panel architectural chrome layers using shared 9-slice templates + zero-backing-store solid CALayers.
final class PanelChromeView {
    let containerLayer = CALayer()
    private let frameLayer = CALayer()
    private let explicitChromeLayer = CALayer()
    private var accentLayers: [CALayer] = []
    private let elbowFilletLayer = CALayer()
    private let hazardBar = CAReplicatorLayer()

    private let frameStyle: ThemeFrameStyle
    private let themeDefaultChrome: ChromeStyle
    private let baseChrome: ChromeStyle
    private let baseHasExplicitChrome: Bool
    private let palette: ThemePalette
    private let chromeLayout: ResolvedPanelChrome
    private let scale: CGFloat
    private let panelSize: CGSize
    private let headerDividerTopOffset: CGFloat

    init(
        panelFrame: CGRect,
        panel: CompiledPanel,
        themeStyle: ThemeStyle,
        chromeLayout: ResolvedPanelChrome,
        headerBottomFromTop: CGFloat?,
        scale: CGFloat
    ) {
        self.frameStyle = themeStyle.frameStyle
        self.themeDefaultChrome = PackTheme.theme(for: themeStyle.themeID).chrome
        self.baseChrome = panel.chrome
        self.baseHasExplicitChrome = panel.hasExplicitChrome
        self.palette = themeStyle.palette
        self.chromeLayout = chromeLayout
        self.scale = scale
        self.panelSize = panelFrame.size
        self.headerDividerTopOffset = headerBottomFromTop.map { $0 + CGFloat(panel.gap) * 0.5 } ?? 34.0

        containerLayer.frame = panelFrame
        containerLayer.isOpaque = false
        containerLayer.allowsGroupOpacity = false
        containerLayer.masksToBounds = false
        disableChromeActions(containerLayer)

        frameLayer.frame = CGRect(origin: .zero, size: panelFrame.size)
        frameLayer.contentsCenter = CGRect(x: 0.32, y: 0.32, width: 0.36, height: 0.36)
        frameLayer.contentsScale = scale >= 1.5 ? 2.0 : 1.0
        disableChromeActions(frameLayer)
        containerLayer.addSublayer(frameLayer)

        explicitChromeLayer.frame = CGRect(origin: .zero, size: panelFrame.size)
        explicitChromeLayer.contentsCenter = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        explicitChromeLayer.contentsScale = 2.0
        explicitChromeLayer.isHidden = true
        disableChromeActions(explicitChromeLayer)
        containerLayer.addSublayer(explicitChromeLayer)

        elbowFilletLayer.isHidden = true
        elbowFilletLayer.contentsScale = scale >= 1.5 ? 2.0 : 1.0
        disableChromeActions(elbowFilletLayer)
        containerLayer.addSublayer(elbowFilletLayer)

        buildStructuralAccents(panel: panel)

        // Hazard alert stripe bar (always top-most chrome layer, shown on alert override)
        let tileW: CGFloat = 16
        hazardBar.frame = CGRect(x: 0, y: max(0, panelFrame.height - 6), width: panelFrame.width, height: 6)
        hazardBar.masksToBounds = true
        hazardBar.instanceCount = max(1, Int(ceil(panelFrame.width / tileW)))
        hazardBar.instanceTransform = CATransform3DMakeTranslation(tileW, 0, 0)
        let hazardTile = CALayer()
        hazardTile.frame = CGRect(x: 0, y: 0, width: tileW, height: 6)
        hazardTile.contents = ChromeTemplates.shared.image(for: .hazard, color: RGBA8(r: 255, g: 82, b: 42))
        disableChromeActions(hazardTile)
        hazardBar.addSublayer(hazardTile)
        hazardBar.isHidden = (panel.chrome != .hazard)
        disableChromeActions(hazardBar)
        containerLayer.addSublayer(hazardBar)

        apply(effectivePanel: panel)
    }

    private func makeSolidLayer(_ frame: CGRect, cornerRadius: CGFloat = 0, corners: CACornerMask = []) -> CALayer {
        let l = CALayer()
        // Pixel-snap frame to prevent seams between abutting opaque LCARS / metallic blocks
        let s = max(1.0, scale)
        let x0 = (frame.minX * s).rounded() / s
        let y0 = (frame.minY * s).rounded() / s
        let x1 = (frame.maxX * s).rounded() / s
        let y1 = (frame.maxY * s).rounded() / s
        l.frame = CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
        l.cornerRadius = cornerRadius
        if !corners.isEmpty { l.maskedCorners = corners }
        disableChromeActions(l)
        containerLayer.addSublayer(l)
        accentLayers.append(l)
        return l
    }

    private func buildStructuralAccents(panel: CompiledPanel) {
        let w = panelSize.width
        let h = panelSize.height
        let compact = chromeLayout.isCompact

        switch frameStyle {
        case .terminalBox:
            break

        case .esperFrame:
            // Blade Runner: split neon amber + electric cyan top accent strip
            let cut: CGFloat = compact ? 8 : 13
            let spanW = max(12, w - cut - 4)
            let split = spanW * 0.62
            _ = makeSolidLayer(CGRect(x: 2, y: h - 3.5, width: split, height: 2.2))
            _ = makeSolidLayer(CGRect(x: 2 + split + 3, y: h - 3.5, width: max(4, spanW - split - 3), height: 2.2))

        case .quakeArmor:
            // Quake: stamped metallic dark-iron embossed header plate + brass lower lip
            if !compact && chromeLayout.hasHeaderWidget && h >= 72 {
                let plateH: CGFloat = 26
                let plate = makeSolidLayer(CGRect(x: 4, y: h - plateH - 3, width: max(0, w - 8), height: plateH))
                plate.backgroundColor = CGColor(red: 0.16, green: 0.11, blue: 0.08, alpha: 0.94)
                _ = makeSolidLayer(CGRect(x: 4, y: h - plateH - 4.5, width: max(0, w - 8), height: 1.5))
            }

        case .spartanVisor:
            // Halo Spartan Visor: split glowing cyan top brow rail + subtle bottom visor center rail
            let cut: CGFloat = compact ? 9 : 14
            let browW = max(10, (w - cut * 2 - 14) * 0.5)
            _ = makeSolidLayer(CGRect(x: cut + 2, y: h - 3.5, width: browW, height: 2.5))
            _ = makeSolidLayer(CGRect(x: w - cut - 2 - browW, y: h - 3.5, width: browW, height: 2.5))
            if !compact {
                let footW = max(16, w * 0.34)
                _ = makeSolidLayer(CGRect(x: (w - footW) * 0.5, y: 1.5, width: footW, height: 2.0))
            }

        case .arcReactor:
            // Stark holographic glass: subtle top cyan calibration line + glowing Stark gold side notches
            _ = makeSolidLayer(CGRect(x: 16, y: h - 2.0, width: max(8, w - 32), height: 1.0))
            if !compact && h >= 80 {
                let notchH: CGFloat = min(28, h * 0.18)
                _ = makeSolidLayer(CGRect(x: 1.0, y: (h - notchH) * 0.5, width: 2.0, height: notchH))
                _ = makeSolidLayer(CGRect(x: w - 3.0, y: (h - notchH) * 0.5, width: 2.0, height: notchH))
            }

        case .crtPhosphor:
            // Noir CRT: crisp phosphor header underline rule placed cleanly in the gap below the header widget
            if !compact && chromeLayout.hasHeaderWidget && h >= 72 {
                let divY = max(8, h - headerDividerTopOffset)
                _ = makeSolidLayer(CGRect(x: 8, y: divY, width: max(8, w - 16), height: 1.0))
            }

        case .lcarsElbow:
            if !compact && chromeLayout.lcarsRailWidth >= 10 && w >= 240 && h >= 92 {
                let railW = CGFloat(chromeLayout.lcarsRailWidth)
                let topBarH: CGFloat = chromeLayout.hasHeaderWidget ? 18 : 10
                let botBarH: CGFloat = 6
                let gap: CGFloat = 3

                // 0: Top-left elbow stem (vertical upper rail + top-left rounded corner)
                let stemH = max(32, (h - botBarH - gap * 2) * 0.34)
                _ = makeSolidLayer(
                    CGRect(x: 0, y: h - stemH, width: railW, height: stemH),
                    cornerRadius: 10,
                    corners: [.layerMinXMaxYCorner]
                )
                // 1: Top horizontal left elbow arm joining rail cleanly before cutout title
                let leftArmW: CGFloat = chromeLayout.hasHeaderWidget ? 14 : min(48, max(24, w * 0.14))
                _ = makeSolidLayer(
                    CGRect(x: railW - 1, y: h - topBarH, width: leftArmW + 1, height: topBarH)
                )
                // 2: Bold right half-round pill endcap on top bar
                let rightCapW: CGFloat = 34
                _ = makeSolidLayer(
                    CGRect(x: w - rightCapW, y: h - topBarH, width: rightCapW, height: topBarH),
                    cornerRadius: topBarH * 0.5,
                    corners: [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                )
                // 3: Middle left-rail color block (lilac / violet)
                let remainH = max(8, h - stemH - botBarH - gap * 3)
                let midH = max(8, remainH * 0.54)
                let midY = h - stemH - gap - midH
                _ = makeSolidLayer(CGRect(x: 0, y: midY, width: railW, height: midH))
                // 4: Lower left-rail color block (peach / slate) connecting to bottom bar
                let lowTopY = midY - gap
                let lowH = max(8, lowTopY)
                _ = makeSolidLayer(
                    CGRect(x: 0, y: 0, width: railW, height: lowH),
                    cornerRadius: 8,
                    corners: [.layerMinXMinYCorner]
                )
                // 5: Bottom horizontal LCARS footer bar with rounded right pill cap
                let botW = max(32, w * 0.42)
                _ = makeSolidLayer(
                    CGRect(x: railW - 1, y: 0, width: botW, height: botBarH),
                    cornerRadius: botBarH * 0.5,
                    corners: [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                )

                // Concave sweeping inner-elbow fillet tucked seamlessly at (railW, h - topBarH - filletSize)
                let filletSize: CGFloat = 14
                elbowFilletLayer.frame = CGRect(x: railW - 0.5, y: h - topBarH - filletSize + 0.5, width: filletSize, height: filletSize)
                elbowFilletLayer.isHidden = false
            } else {
                // Compact strip degrade: sleek left & right LCARS half-round pill endcaps
                let capW = max(6, CGFloat(chromeLayout.lcarsRailWidth))
                _ = makeSolidLayer(
                    CGRect(x: 0, y: 0, width: capW, height: h),
                    cornerRadius: min(capW, h * 0.5),
                    corners: [.layerMinXMinYCorner, .layerMinXMaxYCorner]
                )
                _ = makeSolidLayer(
                    CGRect(x: w - capW, y: 0, width: capW, height: h),
                    cornerRadius: min(capW, h * 0.5),
                    corners: [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                )
            }

        case .avionicsBezel:
            // Flight Deck: crisp horizontal EFIS divider placed cleanly in the gap below the FMA header row
            if !compact && chromeLayout.hasHeaderWidget && h >= 72 {
                let divY = max(8, h - headerDividerTopOffset)
                _ = makeSolidLayer(CGRect(x: 6, y: divY, width: max(8, w - 12), height: 1.0))
                _ = makeSolidLayer(CGRect(x: w * 0.5 - 12, y: divY - 0.5, width: 24, height: 2.0))
            }
        }
    }

    func apply(effectivePanel eff: CompiledPanel, palette overridePalette: ThemePalette? = nil) {
        let activePalette = overridePalette ?? palette
        let isAlert = (eff.chrome == .hazard)
        let safeCornerRadius: CGFloat = eff.cornerRadius.isFinite ? CGFloat(max(0.0, eff.cornerRadius)) : 0
        let explicitChrome: ChromeStyle?
        if eff.chrome == .none {
            explicitChrome = ChromeStyle.none
        } else if !isAlert && (baseHasExplicitChrome || eff.chrome != themeDefaultChrome) {
            explicitChrome = eff.chrome
        } else if isAlert && baseHasExplicitChrome && baseChrome != .hazard {
            // Keep explicit uniform-inset chrome under rule alerts so themed accents do not overlap content
            explicitChrome = baseChrome
        } else {
            explicitChrome = nil
        }

        if let explicit = explicitChrome {
            for layer in accentLayers { layer.isHidden = true }
            elbowFilletLayer.isHidden = true
            hazardBar.isHidden = !isAlert

            switch explicit {
            case .none:
                // Honor explicit schema v1 `chrome: "none"` (borderless scrim with arbitrary cornerRadius)
                frameLayer.contents = nil
                frameLayer.backgroundColor = themeCGColor(eff.scrim)
                frameLayer.cornerRadius = safeCornerRadius
                frameLayer.borderWidth = 0
                explicitChromeLayer.isHidden = true
            case .chamfer, .brackets, .elbow:
                frameLayer.backgroundColor = nil
                frameLayer.cornerRadius = 0
                frameLayer.contents = ThemeChromeTemplates.shared.frameImage(
                    frameStyle: .terminalBox,
                    scrim: eff.scrim,
                    border: eff.border,
                    accent: eff.accent,
                    secondary: activePalette.sky,
                    cornerRadius: eff.cornerRadius,
                    scale: scale,
                    isCompact: chromeLayout.isCompact,
                    borderless: true
                )
                frameLayer.borderWidth = 0
                explicitChromeLayer.contents = ChromeTemplates.shared.image(for: explicit, color: eff.border)
                explicitChromeLayer.isHidden = false
            case .box, .block, .hazard:
                // Explicit `.box` or `.block` (backing-free CALayer honors arbitrary cornerRadius)
                frameLayer.contents = nil
                frameLayer.backgroundColor = themeCGColor(eff.scrim)
                frameLayer.cornerRadius = safeCornerRadius
                frameLayer.borderColor = themeCGColor(eff.border)
                frameLayer.borderWidth = (explicit == .block ? 2.0 : 1.0) / max(1.0, scale)
                explicitChromeLayer.isHidden = true
            }
            return
        }

        // Active theme architectural chrome (default or `.hazard` alert overlay)
        frameLayer.backgroundColor = nil
        frameLayer.cornerRadius = 0
        frameLayer.borderWidth = 0
        explicitChromeLayer.isHidden = true
        for layer in accentLayers { layer.isHidden = false }

        let secondaryAccent: RGBA8
        switch frameStyle {
        case .esperFrame: secondaryAccent = activePalette.ok
        case .arcReactor: secondaryAccent = activePalette.violet
        case .lcarsElbow: secondaryAccent = activePalette.violet
        default: secondaryAccent = activePalette.sky
        }

        frameLayer.contents = ThemeChromeTemplates.shared.frameImage(
            frameStyle: frameStyle,
            scrim: eff.scrim,
            border: eff.border,
            accent: eff.accent,
            secondary: secondaryAccent,
            cornerRadius: eff.cornerRadius,
            scale: scale,
            isCompact: chromeLayout.isCompact
        )

        let opaqueAccent = RGBA8(r: eff.accent.r, g: eff.accent.g, b: eff.accent.b, a: 255)
        let opaqueLilac = RGBA8(r: activePalette.violet.r, g: activePalette.violet.g, b: activePalette.violet.b, a: 255)
        let opaquePeach = RGBA8(r: activePalette.slate.r, g: activePalette.slate.g, b: activePalette.slate.b, a: 255)
        let opaqueSky = RGBA8(r: activePalette.sky.r, g: activePalette.sky.g, b: activePalette.sky.b, a: 255)

        switch frameStyle {
        case .terminalBox:
            break
        case .esperFrame:
            if accentLayers.count >= 2 {
                accentLayers[0].backgroundColor = themeCGColor(isAlert ? eff.border : activePalette.slate, alphaScale: 0.92)
                accentLayers[1].backgroundColor = themeCGColor(isAlert ? eff.accent : activePalette.ok, alphaScale: 0.92)
            }
        case .quakeArmor:
            if accentLayers.count >= 2 {
                accentLayers[1].backgroundColor = themeCGColor(isAlert ? eff.border : eff.accent, alphaScale: 0.72)
            }
        case .spartanVisor:
            for (idx, layer) in accentLayers.enumerated() {
                layer.backgroundColor = themeCGColor(isAlert ? eff.border : (idx < 2 ? activePalette.sky : eff.accent), alphaScale: idx < 2 ? 0.92 : 0.65)
            }
        case .arcReactor:
            if accentLayers.count >= 1 {
                accentLayers[0].backgroundColor = themeCGColor(isAlert ? eff.border : activePalette.sky, alphaScale: 0.55)
            }
            if accentLayers.count >= 3 {
                accentLayers[1].backgroundColor = themeCGColor(isAlert ? eff.accent : activePalette.violet, alphaScale: 0.92)
                accentLayers[2].backgroundColor = themeCGColor(isAlert ? eff.accent : activePalette.violet, alphaScale: 0.92)
            }
        case .crtPhosphor:
            if let rule = accentLayers.first {
                rule.backgroundColor = themeCGColor(isAlert ? eff.border : activePalette.hairline, alphaScale: 0.75)
            }
        case .lcarsElbow:
            if accentLayers.count >= 6 {
                let primaryRail = isAlert ? RGBA8(r: eff.border.r, g: eff.border.g, b: eff.border.b, a: 255) : opaqueAccent
                accentLayers[0].backgroundColor = themeCGColor(primaryRail)
                accentLayers[1].backgroundColor = themeCGColor(primaryRail)
                accentLayers[2].backgroundColor = themeCGColor(isAlert ? primaryRail : opaqueSky)
                accentLayers[3].backgroundColor = themeCGColor(opaqueLilac)
                accentLayers[4].backgroundColor = themeCGColor(opaquePeach)
                accentLayers[5].backgroundColor = themeCGColor(opaquePeach)
                elbowFilletLayer.contents = ThemeChromeTemplates.shared.lcarsInnerFillet(color: primaryRail, bg: eff.scrim, scale: scale)
                elbowFilletLayer.isHidden = false
            } else if accentLayers.count >= 2 {
                accentLayers[0].backgroundColor = themeCGColor(isAlert ? RGBA8(r: eff.border.r, g: eff.border.g, b: eff.border.b, a: 255) : opaqueAccent)
                accentLayers[1].backgroundColor = themeCGColor(opaqueLilac)
                elbowFilletLayer.isHidden = true
            }
        case .avionicsBezel:
            if accentLayers.count >= 2 {
                accentLayers[0].backgroundColor = themeCGColor(activePalette.hairline, alphaScale: 0.9)
                accentLayers[1].backgroundColor = themeCGColor(isAlert ? eff.border : activePalette.ink, alphaScale: 0.75)
            }
        }

        hazardBar.isHidden = !isAlert
    }
}
