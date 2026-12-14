import AppKit
import CoreGraphics
import CoreText
import Foundation
import TelemetryCore
import UnderlayRuntime

// MARK: - Shared Pixel & Color Helpers

private func drawCenteredCGLabel(
    ctx: CGContext, text: String, center: CGPoint,
    fontName: String, size: CGFloat, color: RGBA8
) {
    let font = (NSFont(name: fontName, size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)) as CTFont
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): renderCGColor(color),
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
    let x = center.x - bounds.midX
    let y = center.y - bounds.midY
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func renderCGColor(_ c: RGBA8, alphaScale: Double = 1.0) -> CGColor {
    let a = min(1, max(0, (Double(c.a) / 255.0) * alphaScale))
    return CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: CGFloat(a))
}

func renderBlend(_ a: RGBA8, _ b: RGBA8, t: Double) -> RGBA8 {
    let k = min(1, max(0, t))
    return RGBA8(
        r: UInt8((Double(a.r) * (1 - k) + Double(b.r) * k).rounded()),
        g: UInt8((Double(a.g) * (1 - k) + Double(b.g) * k).rounded()),
        b: UInt8((Double(a.b) * (1 - k) + Double(b.b) * k).rounded()),
        a: UInt8((Double(a.a) * (1 - k) + Double(b.a) * k).rounded())
    )
}

@inline(__always)
func fillBGRA(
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

/// Darkens every `pitch`th device-pixel row directly in the CGContext for zero-moiré CRT / Esper scanlines.
func applyBakedScanlinesCG(ctx: CGContext, width: CGFloat, height: CGFloat, alpha: CGFloat, pitch: Int = 3) {
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: alpha))
    var y = 0
    let maxH = Int(height)
    while y < maxH {
        ctx.fill(CGRect(x: 0, y: CGFloat(y), width: width, height: 1))
        y += pitch
    }
}

// MARK: - Theme-Aware Rendering Marks on DisplaySurfaceController

extension DisplaySurfaceController {
    var themeStyle: ThemeStyle { currentThemeStyle }

    func themedTonePalette(_ tone: TableTone, normalInk: RGBA8, accent: RGBA8) -> (text: RGBA8, fill: RGBA8, border: RGBA8) {
        let pal = themeStyle.palette
        if themeStyle.monochromeAmber {
            // Strict 3-intensity P3 amber phosphor encoding (dim / medium / bright / overheated critical)
            switch tone {
            case .ok:
                return (
                    text: pal.ok,
                    fill: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 42),
                    border: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 150)
                )
            case .warning:
                return (
                    text: pal.ink,
                    fill: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 62),
                    border: RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 190)
                )
            case .critical:
                return (
                    text: pal.crit,
                    fill: RGBA8(r: pal.crit.r, g: pal.crit.g, b: pal.crit.b, a: 66),
                    border: RGBA8(r: pal.crit.r, g: pal.crit.g, b: pal.crit.b, a: 215)
                )
            case .accent:
                return (
                    text: pal.ink,
                    fill: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 48),
                    border: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 155)
                )
            case .muted:
                return (
                    text: pal.muted,
                    fill: RGBA8(r: pal.muted.r, g: pal.muted.g, b: pal.muted.b, a: 28),
                    border: RGBA8(r: pal.muted.r, g: pal.muted.g, b: pal.muted.b, a: 96)
                )
            case .neutral:
                return (
                    text: normalInk,
                    fill: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 26),
                    border: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 84)
                )
            }
        }

        switch tone {
        case .ok:
            let c = pal.ok
            return (text: c, fill: RGBA8(r: c.r, g: c.g, b: c.b, a: 36), border: RGBA8(r: c.r, g: c.g, b: c.b, a: 120))
        case .warning:
            let c = pal.warn
            return (text: c, fill: RGBA8(r: c.r, g: c.g, b: c.b, a: 40), border: RGBA8(r: c.r, g: c.g, b: c.b, a: 135))
        case .critical:
            let c = pal.crit
            return (text: c, fill: RGBA8(r: c.r, g: c.g, b: c.b, a: 48), border: RGBA8(r: c.r, g: c.g, b: c.b, a: 155))
        case .accent:
            return (text: accent, fill: RGBA8(r: accent.r, g: accent.g, b: accent.b, a: 38), border: RGBA8(r: accent.r, g: accent.g, b: accent.b, a: 125))
        case .muted:
            let c = pal.muted
            return (text: c, fill: RGBA8(r: c.r, g: c.g, b: c.b, a: 28), border: RGBA8(r: c.r, g: c.g, b: c.b, a: 84))
        case .neutral:
            return (text: normalInk, fill: RGBA8(r: normalInk.r, g: normalInk.g, b: normalInk.b, a: 22), border: RGBA8(r: normalInk.r, g: normalInk.g, b: normalInk.b, a: 68))
        }
    }

    // MARK: - Header & Body Text Rendering

    func renderThemedText(
        widget w: CompiledWidget,
        slot: SurfaceSlot,
        rendered: String,
        color: RGBA8,
        panelAccent: RGBA8,
        chromeLayout: ResolvedPanelChrome
    ) {
        let style = themeStyle
        let pal = style.palette
        let isHeader = (w.role == .header)
        let leftFontStyle: ThemeFontStyle = isHeader ? style.headerFont : style.bodyFont
        let rightFontStyle: ThemeFontStyle = style.bodyFont
        let leftAtlas = GlyphAtlasCache.shared.atlas(size: CGFloat(w.fontSize), scale: slot.scale, fontStyle: leftFontStyle, bold: isHeader)

        slot.drawAndPresent { ptr, bpr in
            // Reserve space on the right for LCARS pill endcap only when full LCARS rail chrome is active
            let rightInsetPx: Int = (isHeader && style.headerStyle == .lcarsCutout && !chromeLayout.isCompact && chromeLayout.lcarsRailWidth >= 10)
                ? Int((36.0 * slot.scale).rounded())
                : 0
            let usableW = max(8, slot.width - rightInsetPx)

            if let tabIdx = rendered.firstIndex(of: "\t") {
                var leftText = String(rendered[..<tabIdx])
                var rightText = String(rendered[rendered.index(after: tabIdx)...])
                let subSize = max(9.5, CGFloat(w.fontSize) - 3.0)
                let subAtlas = GlyphAtlasCache.shared.atlas(size: subSize, scale: slot.scale, fontStyle: rightFontStyle, bold: false)

                var leftColor = color
                var startX = 0
                let drawY = max(0, (slot.height - leftAtlas.cellH) / 2)

                if isHeader {
                    switch style.headerStyle {
                    case .minimal:
                        break
                    case .esperSerial:
                        let tag = String(format: "%02d", chromeLayout.panelIndex)
                        let tagAtlas = GlyphAtlasCache.shared.atlas(size: max(9.0, CGFloat(w.fontSize) - 3.5), scale: slot.scale, fontStyle: .ptMono, bold: true)
                        let tagW = tagAtlas.measureWidth(tag) + Int((6 * slot.scale).rounded())
                        let tagH = min(slot.height - 2, tagAtlas.cellH + Int((2 * slot.scale).rounded()))
                        let tagY = max(0, (slot.height - tagH) / 2)
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: 0, y: tagY, w: tagW, h: tagH, color: RGBA8(r: pal.slate.r, g: pal.slate.g, b: pal.slate.b, a: 220))
                        tagAtlas.drawText(tag, x: Int((3 * slot.scale).rounded()), y: tagY + max(0, (tagH - tagAtlas.cellH) / 2), color: RGBA8(r: 14, g: 9, b: 12, a: 255), into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        startX = tagW + Int((5 * slot.scale).rounded())
                        leftText = "// " + leftText
                    case .quakePlate:
                        leftColor = pal.ink
                    case .visorBrow:
                        leftText = "▸ " + leftText
                        leftColor = pal.ink
                    case .reactorCallout:
                        // Stark drafting callout dot + 45-degree elbow leader before title
                        let dotR = max(2, Int((2.5 * slot.scale).rounded()))
                        let midY = slot.height / 2
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: 1, y: midY - dotR, w: dotR * 2, h: dotR * 2, color: pal.sky)
                        let leaderW = max(6, Int((8 * slot.scale).rounded()))
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: 1 + dotR * 2 + 1, y: midY, w: leaderW, h: max(1, Int(slot.scale)), color: RGBA8(r: pal.sky.r, g: pal.sky.g, b: pal.sky.b, a: 185))
                        startX = 1 + dotR * 2 + leaderW + Int((5 * slot.scale).rounded())
                    case .crtBar:
                        leftText = "> " + leftText
                        leftColor = pal.ink
                    case .lcarsCutout:
                        // Bold condensed title in warm LCARS accent + deterministic 4-digit station code in lilac
                        leftColor = panelAccent
                        let codeAtlas = GlyphAtlasCache.shared.atlas(size: max(9.5, CGFloat(w.fontSize) - 2.5), scale: slot.scale, fontStyle: .dinCondensed, bold: true)
                        let codeStr = chromeLayout.serialCode
                        let codeW = codeAtlas.measureWidth(codeStr)
                        let codeY = max(0, (slot.height - codeAtlas.cellH) / 2)
                        codeAtlas.drawText(codeStr, x: 0, y: codeY, color: pal.violet, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        startX = codeW + Int((6 * slot.scale).rounded())
                    case .avionicsFma:
                        leftColor = pal.ink
                    }
                }

                let minGap = max(8, Int((10 * slot.scale).rounded()))
                if isHeader {
                    let space = usableW - startX - leftAtlas.measureWidth(leftText) - minGap
                    rightText = subAtlas.headerDetails(rightText, maxPixelWidth: space)
                }
                let rightW = subAtlas.measureWidth(rightText)
                let maxLeftW = max(24, usableW - startX - rightW - (rightText.isEmpty ? 0 : minGap))
                let clippedLeft = leftAtlas.truncate(leftText, maxPixelWidth: maxLeftW)
                leftAtlas.drawText(clippedLeft, x: startX, y: drawY, color: leftColor, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)

                let drawnLeftEnd = startX + leftAtlas.measureWidth(clippedLeft)
                if isHeader && style.headerStyle == .crtBar {
                    // Phosphor terminal cursor block right after title
                    let curW = max(4, Int((5 * slot.scale).rounded()))
                    let curH = max(8, leftAtlas.cellH - Int((4 * slot.scale).rounded()))
                    let curX = drawnLeftEnd + Int((4 * slot.scale).rounded())
                    if curX + curW + minGap < usableW - rightW {
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: curX, y: drawY + max(0, (leftAtlas.cellH - curH) / 2), w: curW, h: curH, color: pal.ok)
                    }
                }

                let rx = max(drawnLeftEnd + minGap, usableW - rightW)
                let availRightW = max(0, usableW - rx)
                if availRightW >= min(rightW, subAtlas.cellW * 3), availRightW > 0 {
                    let clippedRight = subAtlas.truncate(rightText, maxPixelWidth: availRightW)
                    let clippedW = subAtlas.measureWidth(clippedRight)
                    let finalRx = max(drawnLeftEnd + minGap, usableW - clippedW)
                    let ry = max(0, (slot.height - subAtlas.cellH) / 2)
                    let rightColor: RGBA8
                    switch style.headerStyle {
                    case .avionicsFma: rightColor = pal.sky
                    case .lcarsCutout: rightColor = pal.slate
                    default: rightColor = pal.muted
                    }
                    if isHeader && style.headerStyle == .avionicsFma {
                        // FMA vertical divider tick separating left mode and right telemetry
                        let divX = finalRx - Int((6 * slot.scale).rounded())
                        if divX > drawnLeftEnd + 3 {
                            fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: divX, y: 2, w: max(1, Int(slot.scale)), h: max(4, slot.height - 4), color: RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 95))
                        }
                    }
                    subAtlas.drawText(clippedRight, x: finalRx, y: ry, color: rightColor, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                }
            } else {
                let drawColor = (isHeader && style.headerStyle == .lcarsCutout) ? panelAccent : color
                let clipped = leftAtlas.truncate(rendered, maxPixelWidth: usableW)
                let textWidth = leftAtlas.measureWidth(clipped)
                let drawX: Int
                switch w.align {
                case .leading: drawX = 0
                case .center: drawX = max(0, (usableW - textWidth) / 2)
                case .trailing: drawX = max(0, usableW - textWidth)
                }
                let drawY = max(0, (slot.height - leftAtlas.cellH) / 2)
                leftAtlas.drawText(clipped, x: drawX, y: drawY, color: drawColor, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
            }
        }
    }

    // MARK: - 8 Bespoke Pill / Badge Styles

    func drawThemedPill(
        text: String, tone: TableTone, normalInk: RGBA8, accent: RGBA8,
        colX: Int, colW: Int, align: TextAlign, y: Int, height: Int,
        atlas: GlyphAtlas, padX: Int,
        into ptr: UnsafeMutablePointer<UInt8>, bufW: Int, bufH: Int, bpr: Int
    ) {
        guard !text.isEmpty, colW >= atlas.cellW + padX * 2, height >= atlas.cellH else { return }
        let clipped = atlas.truncate(text, maxPixelWidth: max(atlas.cellW, colW - padX * 2))
        guard !clipped.isEmpty else { return }
        let textW = atlas.measureWidth(clipped)
        let pillW = min(colW, textW + padX * 2)
        let x: Int
        switch align {
        case .leading: x = colX
        case .center: x = colX + max(0, (colW - pillW) / 2)
        case .trailing: x = colX + max(0, colW - pillW)
        }
        let palette = themedTonePalette(tone, normalInk: normalInk, accent: accent)
        let tx = x + max(1, (pillW - textW) / 2)
        let ty = y + max(0, (height - atlas.cellH) / 2)

        switch themeStyle.pillStyle {
        case .chamferOutline:
            if pillW >= 4 && height >= 4 {
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + 1, y: y, w: pillW - 2, h: height, color: palette.fill)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + 1, w: 1, h: height - 2, color: palette.fill)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - 1, y: y + 1, w: 1, h: height - 2, color: palette.fill)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + 1, y: y, w: pillW - 2, h: 1, color: palette.border)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + 1, y: y + height - 1, w: pillW - 2, h: 1, color: palette.border)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + 1, w: 1, h: height - 2, color: palette.border)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - 1, y: y + 1, w: 1, h: height - 2, color: palette.border)
            } else {
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: palette.fill)
            }
            atlas.drawText(clipped, x: tx, y: ty, color: palette.text, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .neonBarTag:
            // Blade Runner Esper evidence tag: sharp 0pt dark box + bright 2px left neon stripe
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: RGBA8(r: palette.fill.r, g: palette.fill.g, b: palette.fill.b, a: 48))
            let barW = max(2, Int((2.0 * atlas.scale).rounded()))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: barW, h: height, color: palette.text)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + height - 1, w: pillW, h: 1, color: RGBA8(r: palette.border.r, g: palette.border.g, b: palette.border.b, a: 90))
            atlas.drawText(clipped, x: min(x + pillW - textW, tx + 1), y: ty, color: palette.text, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .armorStencil:
            // Quake forged metallic stencil tag: 0pt bevel top bright + bottom dark shadow
            let plateBg = RGBA8(r: palette.fill.r, g: palette.fill.g, b: palette.fill.b, a: 68)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: plateBg)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: 1, color: RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 170))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: 1, h: height, color: RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 140))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + height - 1, w: pillW, h: 1, color: RGBA8(r: 0, g: 0, b: 0, a: 210))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - 1, y: y, w: 1, h: height, color: RGBA8(r: 0, g: 0, b: 0, a: 190))
            atlas.drawText(clipped, x: tx, y: ty, color: palette.text, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .visorBracket:
            // Halo Spartan HUD: open tactical corner brackets [ ]
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + 1, y: y + 1, w: max(1, pillW - 2), h: max(1, height - 2), color: RGBA8(r: palette.fill.r, g: palette.fill.g, b: palette.fill.b, a: 34))
            let bLen = max(3, min(6, pillW / 4))
            let brkCol = palette.text
            // Left bracket [
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: 1, h: height, color: brkCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: bLen, h: 1, color: brkCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + height - 1, w: bLen, h: 1, color: brkCol)
            // Right bracket ]
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - 1, y: y, w: 1, h: height, color: brkCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - bLen, y: y, w: bLen, h: 1, color: brkCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - bLen, y: y + height - 1, w: bLen, h: 1, color: brkCol)
            atlas.drawText(clipped, x: tx, y: ty, color: palette.text, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .holoChip:
            // Arc Reactor: translucent floating holographic chip with bright corner pins
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: RGBA8(r: palette.fill.r, g: palette.fill.g, b: palette.fill.b, a: 28))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: 1, color: RGBA8(r: palette.border.r, g: palette.border.g, b: palette.border.b, a: 72))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + height - 1, w: pillW, h: 1, color: RGBA8(r: palette.border.r, g: palette.border.g, b: palette.border.b, a: 72))
            let pin = max(2, Int((1.5 * atlas.scale).rounded()))
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pin, h: pin, color: palette.text)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - pin, y: y + height - pin, w: pin, h: pin, color: palette.text)
            atlas.drawText(clipped, x: tx, y: ty, color: palette.text, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .crtReverseVideo:
            // Noir CRT: authentic reverse-video solid amber block with jet-black text!
            let solidBg: RGBA8
            let inkCol: RGBA8
            if tone == .muted || tone == .neutral {
                solidBg = RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 45)
                inkCol = palette.text
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: solidBg)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: 1, color: palette.border)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + height - 1, w: pillW, h: 1, color: palette.border)
            } else {
                solidBg = RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 235)
                inkCol = RGBA8(r: 9, g: 7, b: 4, a: 255)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: solidBg)
            }
            atlas.drawText(clipped, x: tx, y: ty, color: inkCol, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .lcarsPill:
            // Star Trek LCARS: fully rounded solid pastel-neon lozenge with jet-black text!
            let fillCol: RGBA8 = (tone == .muted)
                ? RGBA8(r: themeStyle.palette.slate.r, g: themeStyle.palette.slate.g, b: themeStyle.palette.slate.b, a: 185)
                : RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 245)
            let darkInk = RGBA8(r: 9, g: 7, b: 15, a: 255)
            let r = min(height / 2, max(2, pillW / 4))
            // Crisp scanline-rounded pill fill
            for row in 0..<height {
                let dy = CGFloat(row) + 0.5 - CGFloat(height) * 0.5
                let rad = CGFloat(r)
                let inset: Int
                if abs(dy) < rad {
                    inset = max(0, Int((rad - sqrt(max(0, rad * rad - dy * dy))).rounded()))
                } else {
                    inset = r
                }
                let rx = x + inset
                let rw = max(1, pillW - inset * 2)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: rx, y: y + row, w: rw, h: 1, color: fillCol)
            }
            atlas.drawText(clipped, x: tx, y: ty, color: darkInk, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)

        case .fmaAnnunciator:
            // Aviation Flight Deck FMA: crisp 0pt rectangular annunciator box
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: height, color: RGBA8(r: 4, g: 6, b: 10, a: 210))
            let bCol = RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 190)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: pillW, h: 1, color: bCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y + height - 1, w: pillW, h: 1, color: bCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x, y: y, w: 1, h: height, color: bCol)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: x + pillW - 1, y: y, w: 1, h: height, color: bCol)
            atlas.drawText(clipped, x: tx, y: ty, color: palette.text, into: ptr, bufW: bufW, bufH: bufH, bytesPerRow: bpr)
        }
    }

    // MARK: - 8 Bespoke Quota Meter Styles

    func drawThemedMeter(
        cell: ProjectedTableCell, normalInk: RGBA8, accent: RGBA8,
        colX: Int, colW: Int, rowTop: Int, rowH: Int, scale: CGFloat,
        into ptr: UnsafeMutablePointer<UInt8>, bufW: Int, bufH: Int, bpr: Int
    ) {
        guard colW >= 8, rowH >= 6 else { return }
        let val = min(1.0, max(0.0, cell.meterValue ?? 0.0))
        let hasSub = cell.meterSubValue != nil
        let mainH = max(4, Int((6.5 * scale).rounded()))
        let subH = hasSub ? max(2, Int((2.0 * scale).rounded())) : 0
        let subGap = hasSub ? max(1, Int((2.0 * scale).rounded())) : 0
        let totalH = mainH + subGap + subH
        let barY = rowTop + max(1, (rowH - totalH) / 2)
        let palette = themedTonePalette(cell.tone, normalInk: normalInk, accent: accent)
        let pal = themeStyle.palette
        let fillColor = RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 230)
        let trackColor = RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 28)

        switch themeStyle.meterStyle {
        case .flat:
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY, w: colW, h: mainH, color: trackColor)
            let fillW = Int((Double(colW) * val).rounded())
            if fillW > 0 { fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY, w: fillW, h: mainH, color: fillColor) }
            drawPaceTick(marker: cell.meterMarker, color: RGBA8(r: 255, g: 255, b: 255, a: 245))

        case .inspectionRuler:
            // Blade Runner: photographic graduated ruler along bottom + glowing neon fill + cyan optical index
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY, w: colW, h: mainH, color: trackColor)
            let fillW = Int((Double(colW) * val).rounded())
            if fillW > 0 { fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY, w: fillW, h: mainH, color: fillColor) }
            let tickStep = max(6, colW / 10)
            var tx = colX
            while tx < colX + colW {
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: tx, y: barY + mainH - 2, w: 1, h: 2, color: RGBA8(r: pal.slate.r, g: pal.slate.g, b: pal.slate.b, a: 165))
                tx += tickStep
            }
            drawPaceTick(marker: cell.meterMarker, color: pal.ok)

        case .cartridgePips:
            // Quake: chunky rectangular brass/ember cartridge pips with partial fill on active pip
            let pipCount = max(6, min(14, colW / max(6, Int((7 * scale).rounded()))))
            let gap = max(1, Int((1.5 * scale).rounded()))
            let pipW = max(2, (colW - gap * (pipCount - 1)) / pipCount)
            let exact = val * Double(pipCount)
            for i in 0..<pipCount {
                let px = colX + i * (pipW + gap)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: px, y: barY, w: pipW, h: mainH, color: RGBA8(r: 255, g: 200, b: 140, a: 26))
                let frac = min(1.0, max(0.0, exact - Double(i)))
                if frac > 0.02 {
                    let fw = max(1, Int((Double(pipW) * frac).rounded()))
                    fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: px, y: barY, w: fw, h: mainH, color: fillColor)
                    fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: px, y: barY, w: fw, h: 1, color: RGBA8(r: 255, g: 242, b: 210, a: 150))
                }
            }
            drawPaceTick(marker: cell.meterMarker, color: pal.ink)

        case .shieldBar:
            // Halo Spartan Visor: faceted shield bar with clipped angled ends and segment notches
            let cut = max(1, mainH / 3)
            for row in 0..<mainH {
                let xOff = (row < cut) ? (cut - row) : 0
                let rw = max(1, colW - xOff * 2)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX + xOff, y: barY + row, w: rw, h: 1, color: RGBA8(r: pal.sky.r, g: pal.sky.g, b: pal.sky.b, a: 36))
                let fillW = min(rw, Int((Double(colW) * val).rounded()) - xOff)
                if fillW > 0 {
                    fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX + xOff, y: barY + row, w: fillW, h: 1, color: fillColor)
                }
            }
            // Fine tactical notch cuts every 20%
            for k in 1..<5 {
                let nx = colX + (colW * k) / 5
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: nx, y: barY, w: 1, h: mainH, color: RGBA8(r: 5, g: 20, b: 34, a: 220))
            }
            drawPaceTick(marker: cell.meterMarker, color: pal.sky)

        case .holoRail:
            // Arc Reactor: sleek fine holographic dual-rail + bright glowing tip node + circular reticle pace marker
            let railH = max(2, mainH / 2)
            let railY = barY + (mainH - railH) / 2
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: railY, w: colW, h: railH, color: RGBA8(r: pal.sky.r, g: pal.sky.g, b: pal.sky.b, a: 42))
            let fillW = Int((Double(colW) * val).rounded())
            if fillW > 0 {
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: railY, w: fillW, h: railH, color: fillColor)
                // Bright tip node
                let node = max(3, mainH)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX + max(0, fillW - node / 2), y: barY, w: node, h: mainH, color: pal.ink)
            }
            if let marker = cell.meterMarker {
                let m = min(1.0, max(0.0, marker))
                let mx = colX + min(max(2, colW - 3), Int((Double(colW) * m).rounded()))
                let r = max(2, mainH / 2 + 1)
                // Hollow Stark gold target reticle box
                let gc = pal.violet
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: mx - r, y: barY - 1, w: r * 2 + 1, h: 1, color: gc)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: mx - r, y: barY + mainH, w: r * 2 + 1, h: 1, color: gc)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: mx - r, y: barY - 1, w: 1, h: mainH + 2, color: gc)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: mx + r, y: barY - 1, w: 1, h: mainH + 2, color: gc)
            }

        case .asciiBracket:
            // Noir CRT: bracketed phosphor block cells [██████░░░░]
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY - 1, w: 2, h: mainH + 2, color: pal.ok)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX + colW - 2, y: barY - 1, w: 2, h: mainH + 2, color: pal.ok)
            let innerX = colX + 4, innerW = max(2, colW - 8)
            let cellPitch = max(4, Int((5 * scale).rounded()))
            let cells = max(2, innerW / cellPitch)
            let lit = Int((val * Double(cells)).rounded())
            for i in 0..<cells {
                let cx = innerX + i * cellPitch
                let cw = max(2, cellPitch - max(1, Int(scale)))
                let col = i < lit ? fillColor : RGBA8(r: pal.muted.r, g: pal.muted.g, b: pal.muted.b, a: 44)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: cx, y: barY, w: cw, h: mainH, color: col)
            }
            drawPaceTick(marker: cell.meterMarker, color: pal.ink)

        case .lcarsPillBar:
            // Star Trek LCARS: fat fully rounded capsule meter with black pace cutout notch!
            let r = max(2, mainH / 2)
            let fillW = Int((Double(colW) * val).rounded())
            for row in 0..<mainH {
                let dy = CGFloat(row) + 0.5 - CGFloat(mainH) * 0.5
                let inset = abs(dy) < CGFloat(r) ? max(0, Int((CGFloat(r) - sqrt(max(0, CGFloat(r * r) - dy * dy))).rounded())) : r
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX + inset, y: barY + row, w: max(1, colW - inset * 2), h: 1, color: RGBA8(r: pal.slate.r, g: pal.slate.g, b: pal.slate.b, a: 40))
                if fillW > inset * 2 {
                    fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX + inset, y: barY + row, w: max(1, fillW - inset * 2), h: 1, color: fillColor)
                }
            }
            if let marker = cell.meterMarker {
                let m = min(1.0, max(0.0, marker))
                let tickW = max(3, Int((2.5 * scale).rounded()))
                let tickX = colX + min(max(0, colW - tickW), Int((Double(colW) * m).rounded()))
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: tickX, y: barY - 1, w: tickW, h: mainH + 2, color: RGBA8(r: 9, g: 7, b: 15, a: 255))
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: tickX + tickW / 2, y: barY - 2, w: max(1, Int(scale)), h: mainH + 4, color: pal.ink)
            }

        case .efisTape:
            // Flight Deck EFIS: graduated white instrument tape + bright MAGENTA V-speed pace bug!
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY, w: colW, h: mainH, color: RGBA8(r: 255, g: 255, b: 255, a: 24))
            let fillW = Int((Double(colW) * val).rounded())
            if fillW > 0 { fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: barY, w: fillW, h: mainH, color: fillColor) }
            // Crisp white 25% graduation ticks
            for k in 1..<4 {
                let tx = colX + (colW * k) / 4
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: tx, y: barY, w: 1, h: mainH, color: RGBA8(r: 244, g: 247, b: 250, a: 135))
            }
            // Bright avionics magenta diamond/bug at pace marker
            if let marker = cell.meterMarker {
                let m = min(1.0, max(0.0, marker))
                let mx = colX + min(max(2, colW - 3), Int((Double(colW) * m).rounded()))
                let pad = max(2, Int((2 * scale).rounded()))
                let mag = pal.violet // #e879f9 avionics magenta
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: mx - 1, y: barY - pad, w: 3, h: mainH + pad * 2, color: mag)
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: mx - 2, y: barY - pad + 1, w: 5, h: max(2, pad), color: mag)
            }
        }

        if let subVal = cell.meterSubValue, subH > 0 {
            let subY = barY + mainH + subGap
            let subTrack = RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 18)
            let subFill = RGBA8(r: palette.text.r, g: palette.text.g, b: palette.text.b, a: 170)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: subY, w: colW, h: subH, color: subTrack)
            let subW = Int((Double(colW) * min(1.0, max(0.0, subVal))).rounded())
            if subW > 0 {
                fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: colX, y: subY, w: subW, h: subH, color: subFill)
            }
        }

        func drawPaceTick(marker: Double?, color: RGBA8) {
            guard let marker else { return }
            let m = min(1.0, max(0.0, marker))
            let tickW = max(2, Int((1.5 * scale).rounded()))
            let padY = max(1, Int((1.5 * scale).rounded()))
            let tickX = colX + min(max(0, colW - tickW), Int((Double(colW) * m).rounded()))
            let tickY = max(rowTop, barY - padY)
            let tickH = min(rowH, mainH + padY * 2)
            fillBGRA(ptr, bpr: bpr, bufW: bufW, bufH: bufH, x: tickX, y: tickY, w: tickW, h: tickH, color: color)
        }
    }

    // MARK: - 8 Bespoke Plot Marks

    func renderThemedPlotBody(
        ctx: CGContext, pw: Int, ph: Int,
        widget w: CompiledWidget,
        rxSeries: [Double], txSeries: [Double],
        maxSamples: Int, maxV: Double, deadband: Double,
        isMirror: Bool, isSignedWatts: Bool, isRate: Bool,
        primary: RGBA8, secondary: RGBA8,
        frame: RenderFrame
    ) {
        let wF = CGFloat(pw), hF = CGFloat(ph)
        guard wF >= 8, hF >= 8 else { return }
        let pal = themeStyle.palette

        switch themeStyle.plotMark {
        case .standard:
            drawStandardGrid(ctx: ctx, wF: wF, hF: hF, color: pal.ink, alpha: 0.08)
            if isMirror {
                let midY = (hF * 0.5).rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(pal.ink, alphaScale: 0.18))
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: midY)); ctx.addLine(to: CGPoint(x: wF, y: midY)); ctx.strokePath()
                let halfH = hF * 0.5 - 3
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF, baseY: midY, spanY: halfH, upward: true, color: primary, brailleDots: false, glow: false)
                drawThemeCurve(ctx: ctx, samples: txSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF, baseY: midY, spanY: halfH, upward: false, color: secondary, brailleDots: false, glow: false)
            } else {
                let style = w.style ?? (w.kind == .trace ? .line : .braille)
                ctx.setStrokeColor(renderCGColor(pal.ink, alphaScale: 0.14))
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: 0.5)); ctx.addLine(to: CGPoint(x: wF, y: 0.5)); ctx.strokePath()
                if style == .lagometer {
                    let pitch: CGFloat = 4
                    let slots = max(1, Int(wF / pitch))
                    let tail = Array(rxSeries.suffix(slots))
                    let startX = wF - CGFloat(tail.count) * pitch
                    for (i, val) in tail.enumerated() {
                        let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                        let bh = CGFloat(norm) * (hF - 3)
                        guard bh >= 1 else { continue }
                        let barCol = norm > 0.78 ? secondary : (norm > 0.45 ? pal.warn : primary)
                        ctx.setFillColor(renderCGColor(barCol))
                        ctx.fill(CGRect(x: startX + CGFloat(i) * pitch, y: 1, width: pitch - 1, height: bh))
                    }
                } else {
                    drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF, baseY: 1.5, spanY: hF - 4, upward: true, color: primary, brailleDots: style == .braille, glow: false)
                }
            }

        case .esperExposure:
            // Blade Runner Esper console: photographic ruler ticks + neon double-glow trace + Esper crop brackets around peak!
            drawStandardGrid(ctx: ctx, wF: wF, hF: hF, color: pal.slate, alpha: 0.14)
            // Bottom photographic exposure ruler ticks
            ctx.setStrokeColor(renderCGColor(pal.slate, alphaScale: 0.42))
            ctx.setLineWidth(1)
            var tx: CGFloat = 4
            var idx = 0
            while tx < wF {
                let th: CGFloat = (idx % 5 == 0) ? 6 : 3
                ctx.beginPath(); ctx.move(to: CGPoint(x: tx, y: 0)); ctx.addLine(to: CGPoint(x: tx, y: th)); ctx.strokePath()
                tx += 10; idx += 1
            }

            if isMirror {
                let midY = (hF * 0.5).rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(pal.slate, alphaScale: 0.35))
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: midY)); ctx.addLine(to: CGPoint(x: wF, y: midY)); ctx.strokePath()
                let halfH = hF * 0.5 - 6
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF, baseY: midY, spanY: halfH, upward: true, color: primary, brailleDots: false, glow: true)
                drawThemeCurve(ctx: ctx, samples: txSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF, baseY: midY, spanY: halfH, upward: false, color: secondary, brailleDots: false, glow: true)
            } else {
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF, baseY: 7, spanY: hF - 12, upward: true, color: primary, brailleDots: false, glow: true)
                // Esper crop brackets locked onto the newest sample
                if let latest = rxSeries.last {
                    let norm = latest < deadband ? 0 : min(1, max(0, latest / maxV))
                    let lx = wF - 6
                    let ly = 7 + CGFloat(norm) * (hF - 12)
                    drawCropReticle(ctx: ctx, center: CGPoint(x: min(wF - 14, lx - 6), y: max(14, min(hF - 14, ly))), halfW: 11, halfH: 9, color: pal.slate)
                }
            }
            applyBakedScanlinesCG(ctx: ctx, width: wF, height: hF, alpha: 0.10, pitch: 3)

        case .lagometer:
            // Authentic Quake III Lagometer: hard integer-width vertical sample teeth in forged bronze/gold/ember!
            drawStandardGrid(ctx: ctx, wF: wF, hF: hF, color: pal.hairline, alpha: 0.14)
            let pitch: CGFloat = 4
            let slots = max(1, Int(wF / pitch))
            if isMirror {
                let midY = (hF * 0.5).rounded()
                let halfH = max(4, hF * 0.5 - 3)
                ctx.setFillColor(renderCGColor(pal.hairline, alphaScale: 0.55))
                ctx.fill(CGRect(x: 0, y: midY - 1, width: wF, height: 2))
                let rxTail = Array(rxSeries.suffix(slots))
                let txTail = Array(txSeries.suffix(slots))
                let rxStart = wF - CGFloat(rxTail.count) * pitch
                for (i, val) in rxTail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * halfH
                    guard bh >= 1 else { continue }
                    let col = norm > 0.78 ? pal.crit : (norm > 0.45 ? pal.violet : primary)
                    ctx.setFillColor(renderCGColor(col))
                    ctx.fill(CGRect(x: rxStart + CGFloat(i) * pitch, y: midY + 1, width: pitch - 1, height: bh))
                }
                let txStart = wF - CGFloat(txTail.count) * pitch
                for (i, val) in txTail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * halfH
                    guard bh >= 1 else { continue }
                    let col = norm > 0.78 ? pal.crit : secondary
                    ctx.setFillColor(renderCGColor(col))
                    ctx.fill(CGRect(x: txStart + CGFloat(i) * pitch, y: midY - 1 - bh, width: pitch - 1, height: bh))
                }
            } else {
                ctx.setFillColor(renderCGColor(pal.hairline, alphaScale: 0.5))
                ctx.fill(CGRect(x: 0, y: 0, width: wF, height: 2))
                let tail = Array(rxSeries.suffix(slots))
                let startX = wF - CGFloat(tail.count) * pitch
                for (i, val) in tail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * (hF - 4)
                    guard bh >= 1 else { continue }
                    let col = norm > 0.80 ? pal.crit : (norm > 0.52 ? pal.violet : primary)
                    ctx.setFillColor(renderCGColor(col))
                    ctx.fill(CGRect(x: startX + CGFloat(i) * pitch, y: 2, width: pitch - 1, height: bh))
                    // Bright metallic top cap pixel on each bar
                    ctx.setFillColor(renderCGColor(pal.ink, alphaScale: 0.65))
                    ctx.fill(CGRect(x: startX + CGFloat(i) * pitch, y: 2 + bh - 1.5, width: pitch - 1, height: 1.5))
                }
            }

        case .visorTrace:
            // Halo Spartan Visor: rangefinder left/right margin ticks + crisp dark-underlay glowing cyan curve + chevron pointer
            drawStandardGrid(ctx: ctx, wF: wF, hF: hF, color: pal.sky, alpha: 0.14)
            ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.45))
            ctx.setLineWidth(1)
            for frac in [0.2, 0.4, 0.6, 0.8] as [CGFloat] {
                let ty = (hF * frac).rounded() + 0.5
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 0, y: ty)); ctx.addLine(to: CGPoint(x: 5, y: ty))
                ctx.move(to: CGPoint(x: wF - 5, y: ty)); ctx.addLine(to: CGPoint(x: wF, y: ty))
                ctx.strokePath()
            }
            if isMirror {
                let midY = (hF * 0.5).rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.32))
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: midY)); ctx.addLine(to: CGPoint(x: wF, y: midY)); ctx.strokePath()
                let halfH = hF * 0.5 - 4
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF - 8, baseY: midY, spanY: halfH, upward: true, color: primary, brailleDots: false, glow: true)
                drawThemeCurve(ctx: ctx, samples: txSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF - 8, baseY: midY, spanY: halfH, upward: false, color: secondary, brailleDots: false, glow: true)
            } else {
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF - 10, baseY: 2, spanY: hF - 5, upward: true, color: primary, brailleDots: false, glow: true)
                if let latest = rxSeries.last {
                    let norm = latest < deadband ? 0 : min(1, max(0, latest / maxV))
                    let py = 2 + CGFloat(norm) * (hF - 5)
                    // Sharp Spartan chevron tip pointer
                    ctx.setFillColor(renderCGColor(pal.sky))
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: wF - 8, y: py))
                    ctx.addLine(to: CGPoint(x: wF - 2, y: py + 3.5))
                    ctx.addLine(to: CGPoint(x: wF - 2, y: py - 3.5))
                    ctx.closePath()
                    ctx.fillPath()
                }
            }

        case .reactorDial:
            // Stark Arc Reactor: live concentric multi-ring radial gauge + per-core outer ticks paired with holographic trace!
            let showDial = !isMirror && wF >= 170 && hF >= 54
            if showDial {
                let dialBoxW = min(hF * 1.15, wF * 0.34)
                let radius = max(16, min(dialBoxW, hF) * 0.44)
                let center = CGPoint(x: dialBoxW * 0.5, y: hF * 0.5)
                let liveVal = rxSeries.last.map { min(1.0, max(0.0, $0 / maxV)) } ?? 0.0
                let isCPU = w.bind.contains(.cpuHistory)

                // Outer radial core/calibration ring
                let outerR = radius + 4.5
                let tickCount = isCPU ? max(8, frame.snapshot.cpu.perCoreBusy.count) : 24
                for i in 0..<tickCount {
                    let a0 = CGFloat(Double(i) / Double(tickCount)) * 2 * .pi - .pi * 0.5
                    let load: Double = (isCPU && i < frame.snapshot.cpu.perCoreBusy.count) ? frame.snapshot.cpu.perCoreBusy[i] : 0.25
                    let tickLen: CGFloat = isCPU ? (2.0 + CGFloat(load) * 4.0) : 2.5
                    let col: RGBA8 = isCPU ? (load > 0.75 ? pal.warn : pal.sky) : pal.sky
                    ctx.setStrokeColor(renderCGColor(col, alphaScale: isCPU ? (0.35 + load * 0.65) : 0.35))
                    ctx.setLineWidth(isCPU ? 1.8 : 1.0)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: center.x + cos(a0) * outerR, y: center.y + sin(a0) * outerR))
                    ctx.addLine(to: CGPoint(x: center.x + cos(a0) * (outerR + tickLen), y: center.y + sin(a0) * (outerR + tickLen)))
                    ctx.strokePath()
                }

                // Open annulus track (270-degree Stark arc sweep)
                let startA: CGFloat = 225 * .pi / 180
                let sweepA: CGFloat = -270 * .pi / 180
                let endA = startA + sweepA
                let liveEndA = startA + sweepA * CGFloat(liveVal)

                ctx.setLineCap(.butt)
                ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.20))
                ctx.setLineWidth(5.5)
                ctx.beginPath(); ctx.addArc(center: center, radius: radius, startAngle: startA, endAngle: endA, clockwise: true); ctx.strokePath()

                // Glowing outer cyan live sweep
                if liveVal > 0.01 {
                    ctx.setStrokeColor(renderCGColor(primary, alphaScale: 0.30))
                    ctx.setLineWidth(9.0)
                    ctx.beginPath(); ctx.addArc(center: center, radius: radius, startAngle: startA, endAngle: liveEndA, clockwise: true); ctx.strokePath()

                    ctx.setStrokeColor(renderCGColor(primary, alphaScale: 0.98))
                    ctx.setLineWidth(4.5)
                    ctx.beginPath(); ctx.addArc(center: center, radius: radius, startAngle: startA, endAngle: liveEndA, clockwise: true); ctx.strokePath()

                    // Bright glowing tip dot
                    let tip = CGPoint(x: center.x + cos(liveEndA) * radius, y: center.y + sin(liveEndA) * radius)
                    ctx.setFillColor(renderCGColor(pal.ink))
                    ctx.fillEllipse(in: CGRect(x: tip.x - 2.8, y: tip.y - 2.8, width: 5.6, height: 5.6))
                }

                // Inner dashed Stark Gold ring (secondary metric: memory for CPU, APFS for Memory, or live ratio for custom series)
                let innerR = max(8, radius - 8.0)
                let isMem = w.bind.contains(.memoryHistory)
                let secVal: Double = isCPU
                    ? min(1.0, frame.snapshot.memory.usedFraction)
                    : (isMem ? min(1.0, frame.snapshot.storage?.usedFraction ?? liveVal) : liveVal)
                ctx.setStrokeColor(renderCGColor(pal.violet, alphaScale: 0.22))
                ctx.setLineWidth(2.2)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.beginPath(); ctx.addArc(center: center, radius: innerR, startAngle: startA, endAngle: endA, clockwise: true); ctx.strokePath()
                ctx.setStrokeColor(renderCGColor(pal.violet, alphaScale: 0.92))
                ctx.beginPath(); ctx.addArc(center: center, radius: innerR, startAngle: startA, endAngle: startA + sweepA * CGFloat(secVal), clockwise: true); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])

                // Live digital readout centered right inside the Arc Reactor bore in the bound series' native unit!
                let boreText: String
                if let latestRaw = rxSeries.last {
                    boreText = formatSeriesReadout(raw: latestRaw, normalized: liveVal, unit: w.bind.first?.seriesUnit, compact: false)
                } else {
                    boreText = "--"
                }
                let boreFontSize = max(9.5, min(17, radius * (boreText.count > 4 ? 0.42 : 0.56)))
                drawCenteredCGLabel(ctx: ctx, text: boreText, center: center, fontName: "DINAlternate-Bold", size: boreFontSize, color: pal.ink)

                // Tangent leader line linking dial to waveform trace
                let traceX0 = dialBoxW + 8
                ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.35))
                ctx.setLineWidth(0.9)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: center.x + outerR + 3, y: center.y))
                ctx.addLine(to: CGPoint(x: traceX0, y: center.y))
                ctx.strokePath()

                // Right-side holographic waveform trace
                ctx.saveGState()
                ctx.translateBy(x: traceX0, y: 0)
                let traceW = max(12, wF - traceX0)
                drawStandardGrid(ctx: ctx, wF: traceW, hF: hF, color: pal.sky, alpha: 0.12)
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: traceW, baseY: 3, spanY: hF - 6, upward: true, color: primary, brailleDots: false, glow: true)
                ctx.restoreGState()
            } else {
                drawStandardGrid(ctx: ctx, wF: wF, hF: hF, color: pal.sky, alpha: 0.12)
                if isMirror {
                    let midY = (hF * 0.5).rounded() + 0.5
                    ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.30))
                    ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: midY)); ctx.addLine(to: CGPoint(x: wF, y: midY)); ctx.strokePath()
                    let halfH = hF * 0.5 - 4
                    drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF - 4, baseY: midY, spanY: halfH, upward: true, color: primary, brailleDots: false, glow: true)
                    drawThemeCurve(ctx: ctx, samples: txSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF - 4, baseY: midY, spanY: halfH, upward: false, color: pal.violet, brailleDots: false, glow: true)
                } else {
                    drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: wF - 4, baseY: 2, spanY: hF - 5, upward: true, color: primary, brailleDots: false, glow: true)
                }
            }

        case .crtPhosphor:
            // 1980s Noir CRT: discrete block-column phosphor waveform + soft amber afterglow + solid beam cursor + baked scanlines!
            drawStandardGrid(ctx: ctx, wF: wF, hF: hF, color: pal.muted, alpha: 0.18)
            let pitch: CGFloat = 5
            let slots = max(1, Int((wF - 4) / pitch))
            if isMirror {
                let midY = (hF * 0.5).rounded()
                let halfH = max(4, hF * 0.5 - 3)
                ctx.setStrokeColor(renderCGColor(pal.ok, alphaScale: 0.45))
                ctx.setLineWidth(1)
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: midY)); ctx.addLine(to: CGPoint(x: wF, y: midY)); ctx.strokePath()
                let rxTail = Array(rxSeries.suffix(slots))
                let txTail = Array(txSeries.suffix(slots))
                let startX = wF - 4 - CGFloat(rxTail.count) * pitch
                for (i, val) in rxTail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * halfH
                    guard bh >= 1 else { continue }
                    let isLatest = (i == rxTail.count - 1)
                    ctx.setFillColor(renderCGColor(isLatest ? pal.ink : pal.ok, alphaScale: isLatest ? 1.0 : 0.78))
                    ctx.fill(CGRect(x: startX + CGFloat(i) * pitch, y: midY + 1, width: pitch - 2, height: bh))
                }
                let txStart = wF - 4 - CGFloat(txTail.count) * pitch
                for (i, val) in txTail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * halfH
                    guard bh >= 1 else { continue }
                    ctx.setFillColor(renderCGColor(pal.muted, alphaScale: 0.82))
                    ctx.fill(CGRect(x: txStart + CGFloat(i) * pitch, y: midY - 1 - bh, width: pitch - 2, height: bh))
                }
            } else {
                // Align discrete phosphor block columns to the exact sample grid of the glowing CRT trace
                let traceW = wF - 8
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: traceW, baseY: 2, spanY: hF - 5, upward: true, color: pal.ok, brailleDots: false, glow: true)
                let count = rxSeries.count
                if count > 0 {
                    let stepX = traceW / CGFloat(max(1, maxSamples - 1))
                    let startX = traceW - CGFloat(max(0, count - 1)) * stepX
                    let barW = max(1.6, min(4.0, stepX * 0.72))
                    for (i, val) in rxSeries.enumerated() {
                        let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                        let bh = CGFloat(norm) * (hF - 5)
                        guard bh >= 2 else { continue }
                        let x = startX + CGFloat(i) * stepX - barW * 0.5
                        let isLatest = (i == count - 1)
                        ctx.setFillColor(renderCGColor(isLatest ? pal.ink : pal.ok, alphaScale: isLatest ? 0.96 : 0.24))
                        ctx.fill(CGRect(x: x, y: 2, width: barW, height: bh))
                        if isLatest {
                            ctx.setFillColor(renderCGColor(pal.ink))
                            ctx.fill(CGRect(x: x + barW + 1, y: max(2, 2 + bh - 5), width: 4, height: 6))
                        }
                    }
                }
            }
            applyBakedScanlinesCG(ctx: ctx, width: wF, height: hF, alpha: 0.22, pitch: 3)

        case .lcarsBars:
            // Star Trek LCARS: crisp bold flat solid silhouettes separated by pure black channel gutters!
            let pitch: CGFloat = 6
            let slots = max(1, Int(wF / pitch))
            if isMirror {
                let midY = (hF * 0.5).rounded()
                let halfH = max(4, hF * 0.5 - 4)
                // Clean pure black gutter with subtle LCARS tick caps on left & right
                ctx.setFillColor(renderCGColor(pal.slate, alphaScale: 0.7))
                ctx.fill(CGRect(x: 0, y: midY - 1.5, width: 6, height: 3))
                ctx.fill(CGRect(x: wF - 6, y: midY - 1.5, width: 6, height: 3))
                let rxTail = Array(rxSeries.suffix(slots))
                let txTail = Array(txSeries.suffix(slots))
                let startX = wF - CGFloat(rxTail.count) * pitch
                for (i, val) in rxTail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * halfH
                    guard bh >= 1 else { continue }
                    ctx.setFillColor(renderCGColor(primary, alphaScale: 0.92))
                    ctx.fill(CGRect(x: startX + CGFloat(i) * pitch, y: midY + 2, width: pitch - 1.5, height: bh))
                }
                let txStart = wF - CGFloat(txTail.count) * pitch
                for (i, val) in txTail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * halfH
                    guard bh >= 1 else { continue }
                    ctx.setFillColor(renderCGColor(pal.violet, alphaScale: 0.88))
                    ctx.fill(CGRect(x: txStart + CGFloat(i) * pitch, y: midY - 2 - bh, width: pitch - 1.5, height: bh))
                }
            } else {
                // Horizontal black LCARS channel bands across flat stepped block bars
                let tail = Array(rxSeries.suffix(slots))
                let startX = wF - CGFloat(tail.count) * pitch
                for (i, val) in tail.enumerated() {
                    let norm = val < deadband ? 0 : min(1, max(0, val / maxV))
                    let bh = CGFloat(norm) * (hF - 4)
                    guard bh >= 1 else { continue }
                    let isLatest = (i == tail.count - 1)
                    let barCol = isLatest ? pal.slate : (i % 8 == 0 ? pal.violet : primary)
                    let rect = CGRect(x: startX + CGFloat(i) * pitch, y: 2, width: pitch - 1.5, height: bh)
                    let path = CGPath(roundedRect: rect, cornerWidth: min(2.0, (pitch - 1.5) * 0.5), cornerHeight: min(2.0, bh * 0.5), transform: nil)
                    ctx.setFillColor(renderCGColor(barCol, alphaScale: 0.92))
                    ctx.addPath(path); ctx.fillPath()
                }
                // Crisp black LCARS horizontal segment cuts
                ctx.setFillColor(CGColor(red: 0.03, green: 0.02, blue: 0.05, alpha: 0.72))
                for frac in [0.25, 0.5, 0.75] as [CGFloat] {
                    ctx.fill(CGRect(x: 0, y: (hF * frac).rounded(), width: wF, height: 1.5))
                }
            }

        case .avionicsTape:
            // Boeing/Airbus EFIS: crisp trend line + vertical graduated instrument tape + magenta avg bug + amber/red barber pole!
            let showTape = !isMirror && wF >= 150 && hF >= 48
            let tapeW: CGFloat = showTape ? 34 : 0
            let traceW = max(16, wF - tapeW - (showTape ? 4 : 0))

            drawStandardGrid(ctx: ctx, wF: traceW, hF: hF, color: pal.ink, alpha: 0.09)
            if isMirror {
                let midY = (hF * 0.5).rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(pal.ink, alphaScale: 0.45))
                ctx.setLineWidth(1)
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: midY)); ctx.addLine(to: CGPoint(x: traceW, y: midY)); ctx.strokePath()
                let halfH = hF * 0.5 - 3
                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: traceW, baseY: midY, spanY: halfH, upward: true, color: pal.ok, brailleDots: false, glow: false)
                drawThemeCurve(ctx: ctx, samples: txSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: traceW, baseY: midY, spanY: halfH, upward: false, color: pal.violet, brailleDots: false, glow: false)
            } else {
                // High-load caution zone subtle line at 80%
                let warnY = (2 + (hF - 4) * 0.80).rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(pal.warn, alphaScale: 0.35))
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: warnY)); ctx.addLine(to: CGPoint(x: traceW, y: warnY)); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])

                drawThemeCurve(ctx: ctx, samples: rxSeries, maxSamples: maxSamples, maxV: maxV, deadband: deadband, w: traceW, baseY: 2, spanY: hF - 4, upward: true, color: primary, brailleDots: false, glow: false)

                if showTape {
                    let tx0 = traceW + 4
                    // Dark matte EFIS vertical tape housing
                    ctx.setFillColor(CGColor(red: 0.02, green: 0.03, blue: 0.05, alpha: 0.85))
                    ctx.fill(CGRect(x: tx0, y: 1, width: tapeW - 1, height: hF - 2))
                    ctx.setStrokeColor(renderCGColor(pal.ink, alphaScale: 0.45))
                    ctx.setLineWidth(1)
                    ctx.stroke(CGRect(x: tx0 + 0.5, y: 1.5, width: tapeW - 2, height: hF - 3))

                    // Amber/red barber pole on top 20% of tape
                    let bpY = 2 + (hF - 4) * 0.80
                    let bpH = (hF - 4) * 0.20
                    ctx.setFillColor(renderCGColor(pal.crit, alphaScale: 0.82))
                    ctx.fill(CGRect(x: tx0 + 1, y: bpY, width: 3.5, height: bpH))

                    // White graduation ticks every 10%
                    ctx.setStrokeColor(renderCGColor(pal.ink, alphaScale: 0.78))
                    for step in 0...10 {
                        let ty = (2 + CGFloat(step) / 10.0 * (hF - 4)).rounded() + 0.5
                        let tLen: CGFloat = (step % 5 == 0) ? 10 : 5
                        ctx.beginPath(); ctx.move(to: CGPoint(x: tx0 + 1, y: ty)); ctx.addLine(to: CGPoint(x: tx0 + 1 + tLen, y: ty)); ctx.strokePath()
                    }

                    // Magenta running-average target bug
                    if !rxSeries.isEmpty {
                        let avg = rxSeries.reduce(0, +) / Double(rxSeries.count)
                        let avgNorm = min(1.0, max(0.0, avg / maxV))
                        let bugY = 2 + CGFloat(avgNorm) * (hF - 4)
                        ctx.setFillColor(renderCGColor(pal.violet))
                        ctx.beginPath()
                        ctx.move(to: CGPoint(x: tx0 + 1, y: bugY))
                        ctx.addLine(to: CGPoint(x: tx0 + 8, y: bugY + 4))
                        ctx.addLine(to: CGPoint(x: tx0 + 8, y: bugY - 4))
                        ctx.closePath()
                        ctx.fillPath()
                    }

                    // Fixed white-bordered pointer chevron at current value
                    if let latest = rxSeries.last {
                        let norm = min(1.0, max(0.0, latest / maxV))
                        let py = max(7, min(hF - 7, 2 + CGFloat(norm) * (hF - 4)))
                        let box = CGMutablePath()
                        box.move(to: CGPoint(x: tx0 + 2, y: py))
                        box.addLine(to: CGPoint(x: tx0 + 8, y: py + 6))
                        box.addLine(to: CGPoint(x: tx0 + tapeW - 1, y: py + 6))
                        box.addLine(to: CGPoint(x: tx0 + tapeW - 1, y: py - 6))
                        box.addLine(to: CGPoint(x: tx0 + 8, y: py - 6))
                        box.closeSubpath()
                        ctx.setFillColor(CGColor(red: 0.01, green: 0.02, blue: 0.04, alpha: 0.96))
                        ctx.addPath(box); ctx.fillPath()
                        ctx.setStrokeColor(renderCGColor(pal.ink))
                        ctx.setLineWidth(1.2)
                        ctx.addPath(box); ctx.strokePath()
                        // Crisp live digital readout inside the EFIS pointer window in the bound series' native unit
                        let ptrText = formatSeriesReadout(raw: latest, normalized: norm, unit: w.bind.first?.seriesUnit, compact: true)
                        drawCenteredCGLabel(
                            ctx: ctx, text: ptrText,
                            center: CGPoint(x: tx0 + 8 + (tapeW - 9) * 0.5, y: py),
                            fontName: "DINCondensed-Bold", size: ptrText.count > 3 ? 9.0 : 10.5, color: pal.ink
                        )
                    }
                }
            }
        }
    }

    private func formatSeriesReadout(raw: Double, normalized: Double, unit: MetricID.SeriesUnit?, compact: Bool) -> String {
        switch unit {
        case .fraction, nil:
            let pct = Int((normalized * 100).rounded())
            return compact ? "\(pct)" : "\(pct)%"
        case .watts, .signedWatts:
            return SteppedRateScale.shortWattLabel(raw)
        case .milliseconds:
            return compact ? "\(Int(raw.rounded()))" : SteppedRateScale.shortMsLabel(raw)
        case .bytesPerSec:
            return SteppedRateScale.shortLabel(raw)
        }
    }

    private func drawStandardGrid(ctx: CGContext, wF: CGFloat, hF: CGFloat, color: RGBA8, alpha: Double) {
        ctx.setStrokeColor(renderCGColor(color, alphaScale: alpha))
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [2, 3])
        for frac in [0.25, 0.5, 0.75] as [CGFloat] {
            let gy = (hF * frac).rounded() + 0.5
            ctx.beginPath(); ctx.move(to: CGPoint(x: 0, y: gy)); ctx.addLine(to: CGPoint(x: wF, y: gy)); ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private func drawCropReticle(ctx: CGContext, center: CGPoint, halfW: CGFloat, halfH: CGFloat, color: RGBA8) {
        let len: CGFloat = 5
        ctx.setStrokeColor(renderCGColor(color, alphaScale: 0.92))
        ctx.setLineWidth(1.2)
        let x0 = center.x - halfW, x1 = center.x + halfW
        let y0 = center.y - halfH, y1 = center.y + halfH
        ctx.beginPath()
        ctx.move(to: CGPoint(x: x0, y: y0 + len)); ctx.addLine(to: CGPoint(x: x0, y: y0)); ctx.addLine(to: CGPoint(x: x0 + len, y: y0))
        ctx.move(to: CGPoint(x: x1 - len, y: y0)); ctx.addLine(to: CGPoint(x: x1, y: y0)); ctx.addLine(to: CGPoint(x: x1, y: y0 + len))
        ctx.move(to: CGPoint(x: x0, y: y1 - len)); ctx.addLine(to: CGPoint(x: x0, y: y1)); ctx.addLine(to: CGPoint(x: x0 + len, y: y1))
        ctx.move(to: CGPoint(x: x1 - len, y: y1)); ctx.addLine(to: CGPoint(x: x1, y: y1)); ctx.addLine(to: CGPoint(x: x1, y: y1 - len))
        ctx.strokePath()
    }

    private func drawThemeCurve(
        ctx: CGContext, samples: [Double], maxSamples: Int, maxV: Double, deadband: Double,
        w: CGFloat, baseY: CGFloat, spanY: CGFloat, upward: Bool, color: RGBA8, brailleDots: Bool, glow: Bool
    ) {
        guard !samples.isEmpty else { return }
        let count = samples.count
        let stepX = w / CGFloat(max(1, maxSamples - 1))
        let startX = w - CGFloat(max(0, count - 1)) * stepX
        let dir: CGFloat = upward ? 1 : -1

        var points: [CGPoint] = []
        points.reserveCapacity(count)
        for (i, raw) in samples.enumerated() {
            let v = raw < deadband ? 0 : min(1, max(0, raw / maxV))
            let x = count == 1 ? w - 2 : startX + CGFloat(i) * stepX
            let y = baseY + dir * CGFloat(v) * spanY
            points.append(CGPoint(x: x, y: y))
        }

        if points.count == 1 {
            ctx.setFillColor(renderCGColor(color))
            ctx.fillEllipse(in: CGRect(x: points[0].x - 2, y: points[0].y - 2, width: 4, height: 4))
            return
        }

        let area = CGMutablePath()
        area.move(to: CGPoint(x: points[0].x, y: baseY))
        for pt in points { area.addLine(to: pt) }
        area.addLine(to: CGPoint(x: points.last!.x, y: baseY))
        area.closeSubpath()

        ctx.saveGState()
        ctx.addPath(area)
        ctx.clip()
        if brailleDots {
            let topGrad = renderCGColor(color, alphaScale: 0.10)
            let botGrad = renderCGColor(color, alphaScale: 0.01)
            if let grad = CGGradient(colorsSpace: SurfaceSlot.rgbCS, colors: [topGrad, botGrad] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: baseY + dir * spanY), end: CGPoint(x: 0, y: baseY), options: [])
            }
            ctx.setFillColor(renderCGColor(color, alphaScale: 0.42))
            let minX = max(0, Int(points[0].x / 4) * 4)
            let minY = max(0, Int(min(baseY, baseY + dir * spanY)))
            let maxY = Int(max(baseY, baseY + dir * spanY))
            var x = minX
            while x < Int(w) {
                var y = minY
                while y < maxY {
                    ctx.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.8, height: 1.8))
                    y += 4
                }
                x += 4
            }
        } else {
            let topGrad = renderCGColor(color, alphaScale: glow ? 0.28 : 0.20)
            let botGrad = renderCGColor(color, alphaScale: 0.0)
            if let grad = CGGradient(colorsSpace: SurfaceSlot.rgbCS, colors: [topGrad, botGrad] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: baseY + dir * spanY), end: CGPoint(x: 0, y: baseY), options: [])
            }
        }
        ctx.restoreGState()

        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        if glow {
            // Double-pass phosphor/holographic bloom with zero CIFilter overhead
            ctx.setStrokeColor(renderCGColor(color, alphaScale: 0.26))
            ctx.setLineWidth(4.5)
            ctx.beginPath()
            ctx.move(to: points[0])
            for pt in points.dropFirst() { ctx.addLine(to: pt) }
            ctx.strokePath()
        }
        ctx.setStrokeColor(renderCGColor(color))
        ctx.setLineWidth(glow ? 1.6 : 1.5)
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() { ctx.addLine(to: pt) }
        ctx.strokePath()
    }

    // MARK: - 8 Bespoke Core Matrix Marks

    func renderThemedCoreMatrix(widget w: CompiledWidget, slot: SurfaceSlot, cores: [Double], accentOverride: RGBA8?) {
        let count = max(1, cores.isEmpty ? ProcessInfo.processInfo.processorCount : cores.count)
        let s = slot.scale
        let pal = themeStyle.palette
        let base = accentOverride ?? w.color
        let warn = pal.warn
        let hot = w.secondaryColor ?? pal.crit

        switch themeStyle.matrixMark {
        case .slantedBanks:
            // Halo Spartan Visor: true 18-degree slanted parallelogram tactical core cells in CoreGraphics!
            slot.drawCGAndPresent { ctx, pw, ph in
                let wF = CGFloat(pw), hF = CGFloat(ph)
                let rows = count > 8 ? 2 : 1
                let cols = (count + rows - 1) / rows
                let gapX: CGFloat = 4 * s, gapY: CGFloat = 4 * s
                let skew: CGFloat = min(6 * s, hF / CGFloat(rows) * 0.25)
                let cellW = max(6, (wF - skew - gapX * CGFloat(cols - 1)) / CGFloat(cols))
                let cellH = max(6, (hF - gapY * CGFloat(rows - 1)) / CGFloat(rows))

                for idx in 0..<count {
                    let r = idx / cols, c = idx % cols
                    let x = CGFloat(c) * (cellW + gapX)
                    let y = hF - CGFloat(r + 1) * cellH - CGFloat(r) * gapY
                    let v = idx < cores.count ? min(1, max(0, cores[idx])) : 0
                    let tone = v >= 0.85 ? hot : (v >= 0.55 ? warn : base)

                    let bg = CGMutablePath()
                    bg.move(to: CGPoint(x: x, y: y))
                    bg.addLine(to: CGPoint(x: x + cellW, y: y))
                    bg.addLine(to: CGPoint(x: x + cellW + skew, y: y + cellH))
                    bg.addLine(to: CGPoint(x: x + skew, y: y + cellH))
                    bg.closeSubpath()
                    ctx.setFillColor(renderCGColor(pal.sky, alphaScale: 0.14))
                    ctx.addPath(bg); ctx.fillPath()

                    if v > 0.02 {
                        let fw = cellW * CGFloat(v)
                        let fg = CGMutablePath()
                        fg.move(to: CGPoint(x: x, y: y))
                        fg.addLine(to: CGPoint(x: x + fw, y: y))
                        fg.addLine(to: CGPoint(x: x + fw + skew, y: y + cellH))
                        fg.addLine(to: CGPoint(x: x + skew, y: y + cellH))
                        fg.closeSubpath()
                        ctx.setFillColor(renderCGColor(tone, alphaScale: 0.86))
                        ctx.addPath(fg); ctx.fillPath()
                    }
                    ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.42))
                    ctx.setLineWidth(max(1, 0.8 * s))
                    ctx.addPath(bg); ctx.strokePath()
                }
            }
            return

        case .engineColumns, .armorWells, .contactSheet:
            // Vertical columns (Flight Deck EICAS engine gauges, Quake recessed iron armor wells, Blade Runner contact-sheet cells)
            let isFlight = themeStyle.matrixMark == .engineColumns
            let isQuake = themeStyle.matrixMark == .armorWells
            slot.drawCGAndPresent { ctx, pw, ph in
                let wF = CGFloat(pw), hF = CGFloat(ph)
                let gap = max(2, 3 * s)
                let colW = max(4, (wF - gap * CGFloat(count - 1)) / CGFloat(count))
                let datumY: CGFloat = isFlight ? 3 * s : 1 * s
                let maxBarH = max(4, hF - datumY - 2 * s)

                if isFlight {
                    // Shared white EICAS bottom datum line
                    ctx.setFillColor(renderCGColor(pal.ink, alphaScale: 0.72))
                    ctx.fill(CGRect(x: 0, y: datumY - s, width: wF, height: s))
                }

                for idx in 0..<count {
                    let x = CGFloat(idx) * (colW + gap)
                    let v = idx < cores.count ? min(1, max(0, cores[idx])) : 0
                    let tone = v >= 0.85 ? hot : (v >= 0.55 ? warn : base)
                    let wellRect = CGRect(x: x, y: datumY, width: colW, height: maxBarH)

                    ctx.setFillColor(renderCGColor(isQuake ? RGBA8(r: 0, g: 0, b: 0, a: 140) : pal.ink, alphaScale: isQuake ? 0.55 : 0.08))
                    ctx.fill(wellRect)

                    let fillH = max(0, maxBarH * CGFloat(v))
                    if fillH >= 1 {
                        ctx.setFillColor(renderCGColor(tone, alphaScale: isFlight ? 0.88 : 0.82))
                        ctx.fill(CGRect(x: x, y: datumY, width: colW, height: fillH))
                        // Crisp bright top cap
                        ctx.setFillColor(renderCGColor(pal.ink, alphaScale: 0.85))
                        ctx.fill(CGRect(x: x, y: datumY + fillH - max(1, 1.5 * s), width: colW, height: max(1, 1.5 * s)))
                    }

                    if isFlight {
                        // Amber caution limit tick at 80%
                        let limY = datumY + maxBarH * 0.80
                        ctx.setFillColor(renderCGColor(pal.warn, alphaScale: 0.85))
                        ctx.fill(CGRect(x: x, y: limY, width: colW, height: max(1, s)))
                    } else {
                        ctx.setStrokeColor(renderCGColor(isQuake ? pal.hairline : pal.slate, alphaScale: 0.45))
                        ctx.setLineWidth(max(1, 0.75 * s))
                        ctx.stroke(wellRect)
                    }
                }
            }
            return

        case .lcarsLozenge:
            // Star Trek LCARS: horizontal rounded pill-capped lozenge bars sharing crisp left edge
            slot.drawCGAndPresent { ctx, pw, ph in
                let wF = CGFloat(pw), hF = CGFloat(ph)
                let rows = count > 8 ? 2 : 1
                let cols = (count + rows - 1) / rows
                let gapX = max(3, 5 * s), gapY = max(3, 4 * s)
                let cellW = max(8, (wF - gapX * CGFloat(cols - 1)) / CGFloat(cols))
                let cellH = max(6, (hF - gapY * CGFloat(rows - 1)) / CGFloat(rows))
                let r = min(cellH * 0.5, 6 * s)

                for idx in 0..<count {
                    let row = idx / cols, col = idx % cols
                    let x = CGFloat(col) * (cellW + gapX)
                    let y = hF - CGFloat(row + 1) * cellH - CGFloat(row) * gapY
                    let v = idx < cores.count ? min(1, max(0, cores[idx])) : 0
                    let tone: RGBA8 = v >= 0.85 ? hot : (v >= 0.55 ? warn : (idx % 3 == 0 ? pal.violet : base))

                    let tr = min(r, cellW * 0.5, cellH * 0.5)
                    let track = CGPath(roundedRect: CGRect(x: x, y: y, width: cellW, height: cellH), cornerWidth: tr, cornerHeight: tr, transform: nil)
                    ctx.setFillColor(renderCGColor(pal.slate, alphaScale: 0.16))
                    ctx.addPath(track); ctx.fillPath()

                    let fw = min(cellW, max(tr * 2.0, cellW * CGFloat(v)))
                    if v > 0.02 {
                        let fr = min(r, fw * 0.5, cellH * 0.5)
                        let fill = CGPath(roundedRect: CGRect(x: x, y: y, width: fw, height: cellH), cornerWidth: fr, cornerHeight: fr, transform: nil)
                        ctx.setFillColor(renderCGColor(tone, alphaScale: 0.92))
                        ctx.addPath(fill); ctx.fillPath()
                    }
                }
            }
            return

        case .standard, .holoBars, .asciiCells:
            let ptW = CGFloat(slot.width) / s, ptH = CGFloat(slot.height) / s
            let rows: Int, cols: Int
            if themeStyle.matrixMark == .asciiCells && ptH < 64 {
                rows = count > 8 ? 2 : 1
                cols = (count + rows - 1) / rows
            } else if ptW > 560 && ptH < 110 {
                rows = count > 10 ? 2 : 1
                cols = (count + rows - 1) / rows
            } else {
                cols = max(2, min(4, Int(ceil(sqrt(Double(count))))))
                rows = (count + cols - 1) / cols
            }
            let gapPx = Int((5 * s).rounded())
            let cellW = max(8, (slot.width - gapPx * (cols - 1)) / cols)
            let cellH = max(8, (slot.height - gapPx * (rows - 1)) / rows)
            let trackBg = RGBA8(r: pal.ink.r, g: pal.ink.g, b: pal.ink.b, a: 16)
            let borderCol = RGBA8(r: pal.hairline.r, g: pal.hairline.g, b: pal.hairline.b, a: max(36, pal.hairline.a))
            let labelCol = pal.muted
            let pctCol = pal.ink
            let atlas = GlyphAtlasCache.shared.atlas(size: cellH >= Int(28 * s) ? 10.0 : 9.0, scale: s, fontStyle: themeStyle.bodyFont)

            slot.drawAndPresent { ptr, bpr in
                for idx in 0..<count {
                    let r = idx / cols, c = idx % cols
                    let x = c * (cellW + gapPx)
                    let y = r * (cellH + gapPx)
                    let v = idx < cores.count ? min(1, max(0, cores[idx])) : 0
                    let tone = v >= 0.85 ? hot : (v >= 0.55 ? warn : base)
                    let padX = max(3, Int(5 * s))
                    let textY = y + max(0, (cellH - atlas.cellH) / 2)
                    let lbl = idx < 10 ? "C0\(idx)" : "C\(idx)"

                    if themeStyle.matrixMark == .asciiCells {
                        // Noir CRT character-cell block meter: C00 ▓▓░░
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x, y: y, w: cellW, h: cellH, color: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 16))
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x, y: y, w: cellW, h: 1, color: RGBA8(r: pal.ok.r, g: pal.ok.g, b: pal.ok.b, a: 64))
                        let blocks = 5
                        let lit = Int((v * Double(blocks)).rounded())
                        let barStr = String(repeating: "▓", count: lit) + String(repeating: "░", count: max(0, blocks - lit))
                        let txt = cellW >= Int(64 * s) ? "\(lbl) \(barStr)" : barStr
                        atlas.drawText(atlas.truncate(txt, maxPixelWidth: cellW - padX * 2), x: x + padX, y: textY, color: v >= 0.75 ? pal.ink : pal.ok, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                    } else {
                        let fillTint = RGBA8(r: tone.r, g: tone.g, b: tone.b, a: themeStyle.matrixMark == .holoBars ? 92 : 76)
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x, y: y, w: cellW, h: cellH, color: trackBg)
                        let fillW = Int((Double(cellW) * v).rounded())
                        if fillW > 0 {
                            fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x, y: y, w: fillW, h: cellH, color: fillTint)
                            let edgeW = min(fillW, max(2, Int(2 * s)))
                            fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x + fillW - edgeW, y: y, w: edgeW, h: cellH, color: tone)
                        }
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x, y: y, w: cellW, h: 1, color: borderCol)
                        fillBGRA(ptr, bpr: bpr, bufW: slot.width, bufH: slot.height, x: x, y: y + cellH - 1, w: cellW, h: 1, color: borderCol)
                        if cellH >= atlas.cellH && cellW >= Int(36 * s) {
                            atlas.drawText(lbl, x: x + padX, y: textY, color: labelCol, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        }
                        if cellH >= atlas.cellH && cellW >= Int(62 * s) {
                            let pct = "\(Int((v * 100).rounded()))%"
                            let pw = atlas.measureWidth(pct)
                            atlas.drawText(pct, x: x + cellW - pw - padX, y: textY, color: pctCol, into: ptr, bufW: slot.width, bufH: slot.height, bytesPerRow: bpr)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 8 Bespoke Egress Atlas Marks

    func renderThemedAtlas(
        widget w: CompiledWidget, slot: SurfaceSlot, frame: RenderFrame,
        accentOverride: RGBA8?, worldLandPoints: [(lat: Double, lon: Double)]
    ) {
        let pal = themeStyle.palette
        let primary = accentOverride ?? w.color
        let alertColor = w.secondaryColor ?? pal.crit
        let homeColor = pal.ok
        let atlasSnap = frame.snapshot.egressAtlas
        let isStale = atlasSnap?.status.freshness == .stale

        // Zero-TCC approximate home anchor from local timezone meridian & hemisphere
        let tzHours = Double(TimeZone.current.secondsFromGMT()) / 3600.0
        let homeLon = max(-165.0, min(165.0, tzHours * 15.0))
        let tzID = TimeZone.current.identifier
        let southernPrefixes = [
            "Australia/", "Pacific/Auckland", "Pacific/Chatham",
            "America/Sao_Paulo", "America/Argentina/", "America/Santiago",
            "America/Montevideo", "America/Lima", "America/La_Paz", "America/Asuncion",
            "Africa/Johannesburg", "Africa/Windhoek", "Africa/Gaborone", "Africa/Harare", "Africa/Maputo",
            "Antarctica/",
        ]
        let homeLat: Double = southernPrefixes.contains(where: { tzID.hasPrefix($0) }) ? -30.0 : 38.0

        slot.drawCGAndPresent { ctx, width, height in
            let wF = CGFloat(width), hF = CGFloat(height)
            let padX: CGFloat = 8, padY: CGFloat = 6
            let mapW = max(1, wF - padX * 2), mapH = max(1, hF - padY * 2)

            func project(lat: Double, lon: Double) -> CGPoint {
                let clampedLat = min(78.0, max(-60.0, lat))
                let clampedLon = min(180.0, max(-180.0, lon))
                let x = padX + CGFloat((clampedLon + 180.0) / 360.0) * mapW
                let y = padY + CGFloat((clampedLat + 60.0) / 138.0) * mapH
                return CGPoint(x: x, y: y)
            }

            let summaries: [EgressRegionSummary]
            if let snap = atlasSnap, snap.status.freshness == .live || snap.status.freshness == .stale {
                if !snap.regions.isEmpty {
                    summaries = snap.regions
                } else {
                    var fallback: [EgressRegion: EgressRegionSummary] = [:]
                    for row in snap.flows {
                        if var existing = fallback[row.region] {
                            existing.flowCount += row.flowCount
                            if row.isAnomalous { existing.anomalyCount += 1 }
                            fallback[row.region] = existing
                        } else {
                            fallback[row.region] = EgressRegionSummary(
                                region: row.region, latitude: row.latitude, longitude: row.longitude,
                                flowCount: row.flowCount, anomalyCount: row.isAnomalous ? 1 : 0
                            )
                        }
                    }
                    summaries = Array(fallback.values)
                }
            } else {
                summaries = []
            }

            // Special geometry: Halo Spartan Circular Motion-Tracker Radar Aperture!
            if themeStyle.atlasMark == .motionTracker {
                let cx = wF * 0.5, cy = hF * 0.5
                let r = max(24, min(mapW, mapH) * 0.47)
                let discRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.setFillColor(CGColor(red: 0.01, green: 0.08, blue: 0.14, alpha: 0.72))
                ctx.fillEllipse(in: discRect)

                // Ghosted landmass clipped inside circular tracker aperture
                ctx.saveGState()
                ctx.addEllipse(in: discRect); ctx.clip()
                let dotSize: CGFloat = max(1.5, min(2.2, mapW / 180.0))
                ctx.setFillColor(renderCGColor(pal.sky, alphaScale: isStale ? 0.08 : 0.16))
                for pt in worldLandPoints {
                    let p = project(lat: pt.lat, lon: pt.lon)
                    ctx.fill(CGRect(x: p.x - dotSize * 0.5, y: p.y - dotSize * 0.5, width: dotSize, height: dotSize))
                }
                ctx.restoreGState()

                // 3 concentric radar rings + cardinal axes + N/E/S/W notches
                for frac in [0.33, 0.66, 1.0] as [CGFloat] {
                    let rr = r * frac
                    ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: frac == 1.0 ? 0.78 : 0.28))
                    ctx.setLineWidth(frac == 1.0 ? 1.5 : 0.85)
                    ctx.strokeEllipse(in: CGRect(x: cx - rr, y: cy - rr, width: rr * 2, height: rr * 2))
                }
                ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.24))
                ctx.setLineWidth(0.75)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cx - r, y: cy)); ctx.addLine(to: CGPoint(x: cx + r, y: cy))
                ctx.move(to: CGPoint(x: cx, y: cy - r)); ctx.addLine(to: CGPoint(x: cx, y: cy + r))
                ctx.strokePath()

                // 12 outer compass ticks around tracker rim
                ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.65))
                ctx.setLineWidth(1.2)
                for k in 0..<12 {
                    let a = CGFloat(k) * .pi / 6.0
                    let tIn = (k % 3 == 0) ? r - 6 : r - 3
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: cx + cos(a) * tIn, y: cy + sin(a) * tIn))
                    ctx.addLine(to: CGPoint(x: cx + cos(a) * (r + 2), y: cy + sin(a) * (r + 2)))
                    ctx.strokePath()
                }

                // Plot endpoints by true wrapped geographic bearing from home inside the motion tracker!
                let trackerDim: Double = isStale ? 0.40 : 1.0
                for beacon in summaries {
                    var dLonDeg = beacon.longitude - homeLon
                    if dLonDeg > 180.0 { dLonDeg -= 360.0 }
                    else if dLonDeg < -180.0 { dLonDeg += 360.0 }
                    let dLon = dLonDeg * .pi / 180.0
                    let dLat = (beacon.latitude - homeLat) * .pi / 180.0
                    let angle = atan2(dLat, dLon)
                    let distNorm = min(0.88, max(0.24, hypot(dLon, dLat) / 2.6))
                    let bx = cx + CGFloat(cos(angle)) * r * CGFloat(distNorm)
                    let by = cy + CGFloat(sin(angle)) * r * CGFloat(distNorm)
                    let col = beacon.anomalyCount > 0 ? alertColor : pal.sky
                    ctx.setStrokeColor(renderCGColor(col, alphaScale: 0.36 * trackerDim))
                    ctx.setLineWidth(1.0)
                    ctx.beginPath(); ctx.move(to: CGPoint(x: cx, y: cy)); ctx.addLine(to: CGPoint(x: bx, y: by)); ctx.strokePath()
                    ctx.setFillColor(renderCGColor(col, alphaScale: 0.28 * trackerDim))
                    ctx.fillEllipse(in: CGRect(x: bx - 6, y: by - 6, width: 12, height: 12))
                    ctx.setFillColor(renderCGColor(col, alphaScale: trackerDim))
                    ctx.fillEllipse(in: CGRect(x: bx - 2.6, y: by - 2.6, width: 5.2, height: 5.2))
                }
                // Center Spartan ownship chevron
                ctx.setFillColor(renderCGColor(pal.ink, alphaScale: isStale ? 0.55 : 1.0))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cx, y: cy + 5))
                ctx.addLine(to: CGPoint(x: cx + 4, y: cy - 4))
                ctx.addLine(to: CGPoint(x: cx, y: cy - 1.5))
                ctx.addLine(to: CGPoint(x: cx - 4, y: cy - 4))
                ctx.closePath(); ctx.fillPath()
                if atlasSnap?.truncated == true {
                    ctx.setFillColor(renderCGColor(pal.warn, alphaScale: 0.85))
                    ctx.fillEllipse(in: CGRect(x: wF - 10, y: hF - 10, width: 5, height: 5))
                }
                return
            }

            // Standard & themed map backdrops
            let bounds = CGRect(x: 0.5, y: 0.5, width: max(1, wF - 1), height: max(1, hF - 1))
            let cornerR: CGFloat = (themeStyle.atlasMark == .lcarsSector) ? 8 : (themeStyle.atlasMark == .standard ? 4 : 0)
            let bgPath = CGPath(roundedRect: bounds, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.34))
            ctx.addPath(bgPath); ctx.fillPath()
            ctx.setStrokeColor(renderCGColor(pal.hairline, alphaScale: 0.45))
            ctx.setLineWidth(1)
            ctx.addPath(bgPath); ctx.strokePath()

            // Graticules & theme-specific overlays
            let gridCol = themeStyle.monochromeAmber ? pal.ok : (themeStyle.atlasMark == .levelMap ? pal.hairline : pal.ink)
            ctx.setLineWidth(0.75)
            for lat in [-30.0, 0.0, 30.0, 60.0] {
                let y = project(lat: lat, lon: 0).y.rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(gridCol, alphaScale: lat == 0 ? 0.16 : 0.07))
                ctx.beginPath(); ctx.move(to: CGPoint(x: padX, y: y)); ctx.addLine(to: CGPoint(x: wF - padX, y: y)); ctx.strokePath()
            }
            for lon in [-120.0, -60.0, 0.0, 60.0, 120.0] {
                let x = project(lat: 0, lon: lon).x.rounded() + 0.5
                ctx.setStrokeColor(renderCGColor(gridCol, alphaScale: lon == 0 ? 0.14 : 0.06))
                ctx.beginPath(); ctx.move(to: CGPoint(x: x, y: padY)); ctx.addLine(to: CGPoint(x: x, y: hF - padY)); ctx.strokePath()
            }

            // Flight Deck Navigation Display: north-up compass arc ticks along top + unlabeled decorative range rings around ownship
            let homePt = project(lat: homeLat, lon: homeLon)
            if themeStyle.atlasMark == .navDisplay {
                ctx.setStrokeColor(renderCGColor(pal.ink, alphaScale: 0.45))
                ctx.setLineWidth(1)
                let compassY = hF - padY - 2
                ctx.beginPath(); ctx.move(to: CGPoint(x: padX + 8, y: compassY)); ctx.addLine(to: CGPoint(x: wF - padX - 8, y: compassY)); ctx.strokePath()
                for step in 0...12 {
                    let tx = padX + 8 + CGFloat(step) / 12.0 * max(1, mapW - 16)
                    let tH: CGFloat = (step % 3 == 0) ? 5 : 2.5
                    ctx.beginPath(); ctx.move(to: CGPoint(x: tx, y: compassY)); ctx.addLine(to: CGPoint(x: tx, y: compassY - tH)); ctx.strokePath()
                }
                // Subtle dashed range arcs centered at ownship (no false distance numbers)
                ctx.setStrokeColor(renderCGColor(pal.sky, alphaScale: 0.22))
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                for rr in [34.0, 72.0, 114.0] as [CGFloat] {
                    ctx.strokeEllipse(in: CGRect(x: homePt.x - rr, y: homePt.y - rr, width: rr * 2, height: rr * 2))
                }
                ctx.setLineDash(phase: 0, lengths: [])
            }

            // Landmass rendering
            let landColor: RGBA8
            switch themeStyle.atlasMark {
            case .crtTerminalMap: landColor = pal.muted
            case .levelMap: landColor = pal.muted
            case .lcarsSector: landColor = pal.violet
            case .holoGlobe: landColor = pal.sky
            case .esperEvidence: landColor = pal.slate
            default: landColor = RGBA8(r: 148, g: 163, b: 186, a: 255)
            }
            let dotSize: CGFloat = (themeStyle.atlasMark == .levelMap || themeStyle.atlasMark == .crtTerminalMap)
                ? max(2.2, min(3.2, mapW / 145.0))
                : max(1.5, min(2.5, mapW / 180.0))
            ctx.setFillColor(renderCGColor(landColor, alphaScale: isStale ? 0.15 : 0.30))
            for pt in worldLandPoints {
                let p = project(lat: pt.lat, lon: pt.lon)
                ctx.fill(CGRect(x: p.x - dotSize * 0.5, y: p.y - dotSize * 0.5, width: dotSize, height: dotSize))
            }

            // Draw trajectories and endpoint beacons
            let ordered = summaries.sorted { ($0.anomalyCount == 0) && ($1.anomalyCount > 0) }
            // Prefer a clearly separated remote destination for lock-on reticles so they don't cover home
            let remoteCandidates = ordered.filter { b in
                let p = project(lat: b.latitude, lon: b.longitude)
                return hypot(p.x - homePt.x, p.y - homePt.y) > 22
            }
            let primaryBeacon = (remoteCandidates.isEmpty ? ordered : remoteCandidates).max(by: { $0.flowCount < $1.flowCount })

            for beacon in ordered {
                let isAnomalous = beacon.anomalyCount > 0
                let endPt = project(lat: beacon.latitude, lon: beacon.longitude)
                let strokeCol: RGBA8
                if isAnomalous {
                    strokeCol = alertColor
                } else if themeStyle.atlasMark == .navDisplay {
                    strokeCol = pal.violet // Aviation magenta active route legs!
                } else if themeStyle.atlasMark == .lcarsSector {
                    strokeCol = pal.ok // LCARS tangerine
                } else {
                    strokeCol = primary
                }
                let alphaScale = isStale ? 0.35 : (isAnomalous ? 0.92 : 0.65)

                let dx = endPt.x - homePt.x, dy = endPt.y - homePt.y
                let dist = hypot(dx, dy)
                if dist >= 4 {
                    let lift = min(38, max(10, dist * 0.24))
                    let ctrl = CGPoint(x: (homePt.x + endPt.x) * 0.5, y: min(hF - padY, max(homePt.y, endPt.y) + lift))
                    if themeStyle.atlasMark == .crtTerminalMap {
                        ctx.setLineDash(phase: 0, lengths: [3, 2])
                    }
                    ctx.setStrokeColor(renderCGColor(strokeCol, alphaScale: alphaScale))
                    ctx.setLineWidth(isAnomalous ? 1.8 : (themeStyle.atlasMark == .lcarsSector ? 1.8 : 1.2))
                    ctx.beginPath()
                    ctx.move(to: homePt)
                    ctx.addQuadCurve(to: endPt, control: ctrl)
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                }

                // Theme-specific beacon shapes
                switch themeStyle.atlasMark {
                case .levelMap:
                    // Quake square tactical target lock
                    let r: CGFloat = isAnomalous ? 4.5 : 3.2
                    ctx.setStrokeColor(renderCGColor(strokeCol, alphaScale: 0.95))
                    ctx.setLineWidth(1.2)
                    ctx.stroke(CGRect(x: endPt.x - r, y: endPt.y - r, width: r * 2, height: r * 2))
                    ctx.setFillColor(renderCGColor(pal.ink))
                    ctx.fill(CGRect(x: endPt.x - 1.5, y: endPt.y - 1.5, width: 3, height: 3))

                case .navDisplay:
                    // Aviation diamond waypoint symbol
                    let r: CGFloat = isAnomalous ? 4.8 : 3.6
                    ctx.setStrokeColor(renderCGColor(isAnomalous ? alertColor : pal.sky, alphaScale: 0.98))
                    ctx.setLineWidth(1.2)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: endPt.x, y: endPt.y + r))
                    ctx.addLine(to: CGPoint(x: endPt.x + r, y: endPt.y))
                    ctx.addLine(to: CGPoint(x: endPt.x, y: endPt.y - r))
                    ctx.addLine(to: CGPoint(x: endPt.x - r, y: endPt.y))
                    ctx.closePath(); ctx.strokePath()

                case .lcarsSector:
                    // LCARS pill beacon
                    let pill = CGPath(roundedRect: CGRect(x: endPt.x - 4.5, y: endPt.y - 2.5, width: 9, height: 5), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
                    ctx.setFillColor(renderCGColor(isAnomalous ? alertColor : pal.violet))
                    ctx.addPath(pill); ctx.fillPath()

                default:
                    let haloR: CGFloat = isAnomalous ? 6.5 : min(6.0, 3.8 + CGFloat(min(6, beacon.flowCount)) * 0.35)
                    ctx.setFillColor(renderCGColor(strokeCol, alphaScale: isStale ? 0.14 : 0.25))
                    ctx.fillEllipse(in: CGRect(x: endPt.x - haloR, y: endPt.y - haloR, width: haloR * 2, height: haloR * 2))
                    let coreR: CGFloat = isAnomalous ? 2.6 : 2.1
                    ctx.setFillColor(renderCGColor(strokeCol, alphaScale: isStale ? 0.45 : 0.98))
                    ctx.fillEllipse(in: CGRect(x: endPt.x - coreR, y: endPt.y - coreR, width: coreR * 2, height: coreR * 2))
                    if isAnomalous && !isStale {
                        ctx.setStrokeColor(renderCGColor(alertColor, alphaScale: 0.85))
                        ctx.setLineWidth(1.0)
                        ctx.strokeEllipse(in: CGRect(x: endPt.x - 5.2, y: endPt.y - 5.2, width: 10.4, height: 10.4))
                    }
                }
            }

            // Signature lock-on reticle on primary active destination (Esper crop corners / Arc Reactor orbital reticle)
            if let top = primaryBeacon {
                let topPt = project(lat: top.latitude, lon: top.longitude)
                if themeStyle.atlasMark == .esperEvidence {
                    drawCropReticle(ctx: ctx, center: topPt, halfW: 11, halfH: 9, color: pal.slate)
                } else if themeStyle.atlasMark == .holoGlobe {
                    ctx.setStrokeColor(renderCGColor(pal.violet, alphaScale: 0.85))
                    ctx.setLineWidth(1.0)
                    ctx.strokeEllipse(in: CGRect(x: topPt.x - 9, y: topPt.y - 9, width: 18, height: 18))
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: topPt.x + 7, y: topPt.y + 7))
                    ctx.addLine(to: CGPoint(x: topPt.x + 15, y: topPt.y + 15))
                    ctx.addLine(to: CGPoint(x: topPt.x + 28, y: topPt.y + 15))
                    ctx.strokePath()
                }
            }

            // Home ownship / origin marker
            if themeStyle.atlasMark == .navDisplay {
                // Crisp white cockpit ownship aircraft triangle
                ctx.setFillColor(renderCGColor(pal.ink))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: homePt.x, y: homePt.y + 6))
                ctx.addLine(to: CGPoint(x: homePt.x + 4.5, y: homePt.y - 4.5))
                ctx.addLine(to: CGPoint(x: homePt.x - 4.5, y: homePt.y - 4.5))
                ctx.closePath(); ctx.fillPath()
            } else {
                ctx.setFillColor(renderCGColor(homeColor, alphaScale: isStale ? 0.18 : 0.34))
                ctx.fillEllipse(in: CGRect(x: homePt.x - 5.5, y: homePt.y - 5.5, width: 11, height: 11))
                ctx.setFillColor(renderCGColor(homeColor, alphaScale: isStale ? 0.5 : 1.0))
                ctx.fillEllipse(in: CGRect(x: homePt.x - 2.3, y: homePt.y - 2.3, width: 4.6, height: 4.6))
            }

            if atlasSnap?.truncated == true {
                ctx.setFillColor(renderCGColor(pal.warn, alphaScale: 0.85))
                ctx.fillEllipse(in: CGRect(x: wF - 10, y: hF - 10, width: 5, height: 5))
            }

            if themeStyle.scanlines {
                applyBakedScanlinesCG(ctx: ctx, width: wF, height: hF, alpha: themeStyle.monochromeAmber ? 0.20 : 0.09, pitch: 3)
            }
        }
    }
}
