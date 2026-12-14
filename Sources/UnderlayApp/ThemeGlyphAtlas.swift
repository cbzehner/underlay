import AppKit
import CoreGraphics
import CoreText
import UnderlayRuntime

final class GlyphAtlas {
    let scale: CGFloat
    let fontSizePt: CGFloat
    let fontStyle: ThemeFontStyle
    let isBold: Bool
    let cellW: Int
    let cellH: Int
    let baselinePx: Int
    let capCenterShiftPx: Int
    let isMonospace: Bool

    private var masks: [UInt8]
    private var advances: [CGFloat]
    private static let firstChar: UInt8 = 32
    private static let extraScalars: [UInt32] = [
        0x00B7, // 95: middle dot ·
        0x25B8, // 96: right triangle ▸
        0x2588, // 97: full block █
        0x2593, // 98: dark shade ▓
        0x2592, // 99: medium shade ▒
        0x2591, // 100: light shade ░
        0x25CF, // 101: circle dot ●
    ]
    private static var charCount: Int { 95 + extraScalars.count }

    private static func resolveCTFont(style: ThemeFontStyle, pxSize: CGFloat, bold: Bool) -> CTFont {
        let fallbackWeight: NSFont.Weight = bold ? .semibold : .medium
        let fallback = NSFont.monospacedSystemFont(ofSize: pxSize, weight: fallbackWeight)
        switch style {
        case .sfMono:
            return fallback as CTFont
        case .dinCondensed:
            if let f = NSFont(name: "DINCondensed-Bold", size: pxSize * 1.18) { return f as CTFont }
            if let f = NSFont(name: "AvenirNextCondensed-DemiBold", size: pxSize * 1.10) { return f as CTFont }
            return fallback as CTFont
        case .dinAlternate:
            if let f = NSFont(name: "DINAlternate-Bold", size: pxSize * 1.05) { return f as CTFont }
            if let f = NSFont(name: "Futura-Medium", size: pxSize * 1.02) { return f as CTFont }
            return fallback as CTFont
        case .ptMono:
            let name = bold ? "PTMono-Bold" : "PTMono-Regular"
            if let f = NSFont(name: name, size: pxSize) { return f as CTFont }
            return fallback as CTFont
        case .monaco:
            if let f = NSFont(name: "Monaco", size: pxSize * 0.96) { return f as CTFont }
            return fallback as CTFont
        }
    }

    init(fontSizePt: CGFloat, scale: CGFloat, fontStyle: ThemeFontStyle = .sfMono, bold: Bool = false) {
        self.scale = scale
        self.fontSizePt = fontSizePt
        self.fontStyle = fontStyle
        self.isBold = bold
        self.isMonospace = (fontStyle == .sfMono || fontStyle == .ptMono || fontStyle == .monaco)

        let pxSize = fontSizePt * scale
        let effectiveBold = bold || fontSizePt >= 15
        let primaryFont = Self.resolveCTFont(style: fontStyle, pxSize: pxSize, bold: effectiveBold)
        let fallbackFont = NSFont.monospacedSystemFont(ofSize: pxSize, weight: effectiveBold ? .semibold : .medium) as CTFont

        let ascent = CTFontGetAscent(primaryFont)
        let descent = CTFontGetDescent(primaryFont)
        let leading = CTFontGetLeading(primaryFont)
        let capHeight = CTFontGetCapHeight(primaryFont)

        // Measure all glyphs first so cellW fits the widest glyph cleanly and digits use tabular advances.
        let totalGlyphs = Self.charCount
        var rawAdvances = Array<CGFloat>(repeating: pxSize * 0.6, count: totalGlyphs)
        var maxAdv: CGFloat = 1
        var maxDigitAdv: CGFloat = 0

        func scalarForSlot(_ idx: Int) -> UniChar {
            idx < 95 ? UniChar(Int(Self.firstChar) + idx) : UniChar(Self.extraScalars[idx - 95])
        }

        for idx in 0..<totalGlyphs {
            var uni = scalarForSlot(idx)
            var glyph: CGGlyph = 0
            var chosen = primaryFont
            if !CTFontGetGlyphsForCharacters(primaryFont, &uni, &glyph, 1) || glyph == 0 {
                chosen = fallbackFont
                _ = CTFontGetGlyphsForCharacters(fallbackFont, &uni, &glyph, 1)
            }
            var adv = CGSize.zero
            if glyph != 0 {
                CTFontGetAdvancesForGlyphs(chosen, .horizontal, &glyph, &adv, 1)
            }
            let w = max(1, adv.width)
            rawAdvances[idx] = w
            maxAdv = max(maxAdv, w)
            if uni >= 48 && uni <= 57 { // '0'...'9'
                maxDigitAdv = max(maxDigitAdv, w)
            }
        }

        // Enforce uniform tabular advances for digits in proportional display fonts so live numbers never jitter.
        if !self.isMonospace && maxDigitAdv > 0 {
            for idx in 0..<95 {
                let ascii = Int(Self.firstChar) + idx
                if ascii >= 48 && ascii <= 57 {
                    rawAdvances[idx] = maxDigitAdv
                }
            }
        }

        // For monospace fonts, snap advance to integer cell width matching '0'.
        let monoCellW = max(1, Int(ceil(rawAdvances[16]))) // '0' is ASCII 48 -> idx 16
        if self.isMonospace {
            for idx in 0..<totalGlyphs {
                rawAdvances[idx] = CGFloat(monoCellW)
            }
        }

        self.cellW = self.isMonospace ? monoCellW : max(1, Int(ceil(maxAdv + 2.0)))
        self.cellH = max(1, Int(ceil(ascent + descent + leading + 2.0)))
        self.baselinePx = Int(ceil(descent + 1.0))

        // Cap-height centering shift for condensed fonts whose raw ascent/descent differs from visual cap middle.
        if fontStyle == .dinCondensed {
            let capMidFromBottom = CGFloat(baselinePx) + capHeight * 0.5
            let boxMidFromBottom = CGFloat(cellH) * 0.5
            self.capCenterShiftPx = Int((capMidFromBottom - boxMidFromBottom).rounded())
        } else {
            self.capCenterShiftPx = 0
        }

        self.advances = rawAdvances
        self.masks = Array(repeating: 0, count: totalGlyphs * cellW * cellH)

        let grayCS = CGColorSpaceCreateDeviceGray()
        var scratch = Array<UInt8>(repeating: 0, count: cellW * cellH)

        for idx in 0..<totalGlyphs {
            for b in 0..<scratch.count { scratch[b] = 0 }
            var uni = scalarForSlot(idx)
            var glyph: CGGlyph = 0
            var chosen = primaryFont
            if !CTFontGetGlyphsForCharacters(primaryFont, &uni, &glyph, 1) || glyph == 0 {
                chosen = fallbackFont
                _ = CTFontGetGlyphsForCharacters(fallbackFont, &uni, &glyph, 1)
            }
            if glyph != 0 {
                var nativeAdv = CGSize.zero
                CTFontGetAdvancesForGlyphs(chosen, .horizontal, &glyph, &nativeAdv, 1)
                // Center tabular digits inside their uniform advance box.
                let slotAdv = rawAdvances[idx]
                let drawOffsetX: CGFloat = (!self.isMonospace && uni >= 48 && uni <= 57 && slotAdv > nativeAdv.width)
                    ? (slotAdv - nativeAdv.width) * 0.5
                    : 0.0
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
                        var pos = CGPoint(x: drawOffsetX, y: CGFloat(baselinePx))
                        CTFontDrawGlyphs(chosen, &glyph, &pos, 1, ctx)
                    }
                }
                let dstOffset = idx * cellW * cellH
                for p in 0..<(cellW * cellH) { masks[dstOffset + p] = scratch[p] }
            }
        }
    }

    @inline(__always)
    private func slotIndex(for scalar: UnicodeScalar) -> Int {
        let v = scalar.value
        if v >= 32 && v < 127 {
            return Int(v) - Int(Self.firstChar)
        }
        for (offset, extra) in Self.extraScalars.enumerated() where extra == v {
            return 95 + offset
        }
        return 63 - Int(Self.firstChar) // '?'
    }

    func measureWidth(_ text: String) -> Int {
        if isMonospace {
            return text.unicodeScalars.count * cellW
        }
        var pen: CGFloat = 0
        for scalar in text.unicodeScalars {
            pen += advances[slotIndex(for: scalar)]
        }
        return Int(ceil(pen))
    }

    /// Keep the title and state legible. Secondary readings fit as whole fields.
    func headerDetails(_ text: String, maxPixelWidth: Int) -> String {
        guard maxPixelWidth > 0 else { return "" }
        var visible = text
        while measureWidth(visible) > maxPixelWidth {
            guard let separator = visible.range(of: " · ", options: .backwards) else { return "" }
            visible.removeSubrange(separator.lowerBound...)
        }
        return visible
    }

    func truncate(_ text: String, maxPixelWidth: Int) -> String {
        guard maxPixelWidth > 0 else { return "" }
        if measureWidth(text) <= maxPixelWidth { return text }
        let tildeW = advances[slotIndex(for: "~")]
        let limit = CGFloat(maxPixelWidth) - tildeW
        guard limit > 0 else { return "" }
        var pen: CGFloat = 0
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            let adv = advances[slotIndex(for: scalar)]
            if pen + adv > limit { break }
            out.unicodeScalars.append(scalar)
            pen += adv
        }
        return out.isEmpty ? "" : (out + "~")
    }

    @inline(__always)
    func drawText(
        _ text: String, x: Int, y: Int, color: RGBA8,
        into buf: UnsafeMutablePointer<UInt8>, bufW: Int, bufH: Int, bytesPerRow: Int
    ) {
        var penX = CGFloat(x)
        let drawBaseY = y + capCenterShiftPx
        let baseAlpha = UInt32(color.a)
        for scalar in text.unicodeScalars {
            let glyphIdx = slotIndex(for: scalar)
            let cursorX = Int(penX.rounded())
            let srcBase = glyphIdx * cellW * cellH
            for gy in 0..<cellH {
                let dy = drawBaseY + gy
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
            penX += advances[glyphIdx]
        }
    }
}

final class GlyphAtlasCache {
    static let shared = GlyphAtlasCache()
    private var atlases: [String: GlyphAtlas] = [:]

    func atlas(
        size: CGFloat,
        scale: CGFloat,
        fontStyle: ThemeFontStyle = .sfMono,
        bold: Bool = false
    ) -> GlyphAtlas {
        let clamped = min(48, max(9, (size * 2).rounded() / 2))
        let key = "\(fontStyle.rawValue)-\(bold ? 1 : 0)-\(Int((clamped * 10).rounded()))-\(Int((scale * 100).rounded()))"
        if let existing = atlases[key] { return existing }
        if atlases.count >= 64 { atlases.removeAll() }
        let created = GlyphAtlas(fontSizePt: clamped, scale: scale, fontStyle: fontStyle, bold: bold)
        atlases[key] = created
        return created
    }
}
