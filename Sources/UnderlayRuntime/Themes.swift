import Foundation

public enum PackThemeID: String, CaseIterable, Equatable, Codable, Sendable {
    case terminal
    case bladerunner
    case quake
    case spartan
    case reactor
    case noir
    case deck
    case flight

    public static func parse(_ raw: String) -> PackThemeID? {
        PackThemeID(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

public enum ThemeFontStyle: String, CaseIterable, Equatable, Codable, Sendable {
    case sfMono
    case dinCondensed
    case dinAlternate
    case ptMono
    case monaco
}

public enum ThemeFrameStyle: String, CaseIterable, Equatable, Codable, Sendable {
    case terminalBox
    case esperFrame
    case quakeArmor
    case spartanVisor
    case arcReactor
    case crtPhosphor
    case lcarsElbow
    case avionicsBezel
}

public enum ThemeHeaderStyle: String, CaseIterable, Equatable, Codable, Sendable {
    case minimal
    case esperSerial
    case quakePlate
    case visorBrow
    case reactorCallout
    case crtBar
    case lcarsCutout
    case avionicsFma
}

public enum ThemePillStyle: String, CaseIterable, Equatable, Codable, Sendable {
    case chamferOutline
    case neonBarTag
    case armorStencil
    case visorBracket
    case holoChip
    case crtReverseVideo
    case lcarsPill
    case fmaAnnunciator
}

public enum ThemeMeterStyle: String, CaseIterable, Equatable, Codable, Sendable {
    case flat
    case inspectionRuler
    case cartridgePips
    case shieldBar
    case holoRail
    case asciiBracket
    case lcarsPillBar
    case efisTape
}

public enum ThemePlotMark: String, CaseIterable, Equatable, Codable, Sendable {
    case standard
    case esperExposure
    case lagometer
    case visorTrace
    case reactorDial
    case crtPhosphor
    case lcarsBars
    case avionicsTape
}

public enum ThemeMatrixMark: String, CaseIterable, Equatable, Codable, Sendable {
    case standard
    case contactSheet
    case armorWells
    case slantedBanks
    case holoBars
    case asciiCells
    case lcarsLozenge
    case engineColumns
}

public enum ThemeAtlasMark: String, CaseIterable, Equatable, Codable, Sendable {
    case standard
    case esperEvidence
    case levelMap
    case motionTracker
    case holoGlobe
    case crtTerminalMap
    case lcarsSector
    case navDisplay
}

public struct ThemePalette: Equatable, Hashable, Sendable {
    public var bg: RGBA8
    public var stripBg: RGBA8
    public var ink: RGBA8
    public var muted: RGBA8
    public var ok: RGBA8
    public var sky: RGBA8
    public var violet: RGBA8
    public var slate: RGBA8
    public var warn: RGBA8
    public var crit: RGBA8
    public var hairline: RGBA8

    public init(
        bg: RGBA8, stripBg: RGBA8, ink: RGBA8, muted: RGBA8,
        ok: RGBA8, sky: RGBA8, violet: RGBA8, slate: RGBA8,
        warn: RGBA8, crit: RGBA8, hairline: RGBA8
    ) {
        self.bg = bg
        self.stripBg = stripBg
        self.ink = ink
        self.muted = muted
        self.ok = ok
        self.sky = sky
        self.violet = violet
        self.slate = slate
        self.warn = warn
        self.crit = crit
        self.hairline = hairline
    }

    public static func fromTokens(_ tokens: [String: RGBA8], fallback: ThemePalette) -> ThemePalette {
        ThemePalette(
            bg: tokens["bg"] ?? fallback.bg,
            stripBg: tokens["stripBg"] ?? fallback.stripBg,
            ink: tokens["ink"] ?? fallback.ink,
            muted: tokens["muted"] ?? fallback.muted,
            ok: tokens["ok"] ?? tokens["green"] ?? fallback.ok,
            sky: tokens["sky"] ?? tokens["cyan"] ?? fallback.sky,
            violet: tokens["violet"] ?? fallback.violet,
            slate: tokens["slate"] ?? fallback.slate,
            warn: tokens["warn"] ?? tokens["amber"] ?? fallback.warn,
            crit: tokens["crit"] ?? tokens["coral"] ?? fallback.crit,
            hairline: tokens["hairline"] ?? fallback.hairline
        )
    }

    /// Computes a calm leaf-level palette for nominal panels in Quiet Mode without
    /// ever using container `CALayer.opacity`. Keeps `warn`/`crit` vivid and enforces
    /// WCAG >= 4.5:1 legibility for `ink` and `muted` over the panel scrim.
    public func quieted() -> ThemePalette {
        func blend(_ a: RGBA8, _ b: RGBA8, t: Double) -> RGBA8 {
            let k = min(1.0, max(0.0, t))
            return RGBA8(
                r: UInt8((Double(a.r) * (1.0 - k) + Double(b.r) * k).rounded()),
                g: UInt8((Double(a.g) * (1.0 - k) + Double(b.g) * k).rounded()),
                b: UInt8((Double(a.b) * (1.0 - k) + Double(b.b) * k).rounded()),
                a: a.a
            )
        }
        let darkBackdrop = bg.composited(over: RGBA8(r: 12, g: 14, b: 18))
        let midBackdrop = bg.composited(over: RGBA8(r: 96, g: 102, b: 112))
        func ensureContrast(_ candidate: RGBA8, minRatio: Double, fallback: RGBA8) -> RGBA8 {
            let cDark = candidate.composited(over: darkBackdrop).contrastRatio(against: darkBackdrop)
            let cMid = candidate.composited(over: midBackdrop).contrastRatio(against: midBackdrop)
            if cDark >= minRatio && cMid >= minRatio { return candidate }
            for step in stride(from: 0.25, through: 1.0, by: 0.25) {
                let lifted = blend(candidate, fallback, t: step)
                if lifted.composited(over: darkBackdrop).contrastRatio(against: darkBackdrop) >= minRatio
                    && lifted.composited(over: midBackdrop).contrastRatio(against: midBackdrop) >= minRatio {
                    return lifted
                }
            }
            return fallback
        }

        let calmInk = ensureContrast(blend(ink, darkBackdrop, t: 0.14), minRatio: 7.0, fallback: ink)
        let calmMuted = ensureContrast(blend(muted, darkBackdrop, t: 0.08), minRatio: 4.5, fallback: muted)
        let calmAnchor = blend(calmMuted, darkBackdrop, t: 0.28)
        let calmHairline = RGBA8(
            r: hairline.r,
            g: hairline.g,
            b: hairline.b,
            a: UInt8(max(18, Int((Double(hairline.a) * 0.62).rounded())))
        )
        return ThemePalette(
            bg: bg,
            stripBg: stripBg,
            ink: calmInk,
            muted: calmMuted,
            ok: blend(ok, calmAnchor, t: 0.30),
            sky: blend(sky, calmAnchor, t: 0.30),
            violet: blend(violet, calmAnchor, t: 0.30),
            slate: blend(slate, calmAnchor, t: 0.28),
            warn: warn,
            crit: crit,
            hairline: calmHairline
        )
    }
}

public struct ThemeStyle: Equatable, Sendable {
    public var themeID: PackThemeID
    public var themeKey: String
    public var defaultChrome: ChromeStyle
    public var frameStyle: ThemeFrameStyle
    public var headerStyle: ThemeHeaderStyle
    public var headerFont: ThemeFontStyle
    public var bodyFont: ThemeFontStyle
    public var pillStyle: ThemePillStyle
    public var meterStyle: ThemeMeterStyle
    public var plotMark: ThemePlotMark
    public var matrixMark: ThemeMatrixMark
    public var atlasMark: ThemeAtlasMark
    public var scanlines: Bool
    public var monochromeAmber: Bool
    public var palette: ThemePalette

    public init(
        themeID: PackThemeID,
        themeKey: String? = nil,
        defaultChrome: ChromeStyle? = nil,
        frameStyle: ThemeFrameStyle,
        headerStyle: ThemeHeaderStyle,
        headerFont: ThemeFontStyle,
        bodyFont: ThemeFontStyle,
        pillStyle: ThemePillStyle,
        meterStyle: ThemeMeterStyle,
        plotMark: ThemePlotMark,
        matrixMark: ThemeMatrixMark,
        atlasMark: ThemeAtlasMark,
        scanlines: Bool,
        monochromeAmber: Bool,
        palette: ThemePalette
    ) {
        self.themeID = themeID
        self.themeKey = themeKey ?? themeID.rawValue
        self.defaultChrome = defaultChrome ?? {
            switch themeID {
            case .terminal, .noir, .flight: return .box
            case .bladerunner, .spartan: return .chamfer
            case .quake, .reactor: return .brackets
            case .deck: return .elbow
            }
        }()
        self.frameStyle = frameStyle
        self.headerStyle = headerStyle
        self.headerFont = headerFont
        self.bodyFont = bodyFont
        self.pillStyle = pillStyle
        self.meterStyle = meterStyle
        self.plotMark = plotMark
        self.matrixMark = matrixMark
        self.atlasMark = atlasMark
        self.scanlines = scanlines
        self.monochromeAmber = monochromeAmber
        self.palette = palette
    }

    public static let terminalDefault = PackTheme.theme(for: .terminal).style

    public func withResolvedTokens(_ tokens: [String: RGBA8]) -> ThemeStyle {
        var copy = self
        copy.palette = ThemePalette.fromTokens(tokens, fallback: palette)
        return copy
    }

    public func quieted() -> ThemeStyle {
        var copy = self
        copy.palette = palette.quieted()
        return copy
    }

    /// Returns a leaf-dimmed copy of a nominal panel (never mutating scrim opacity or layout geometry).
    public func quietedPanel(_ panel: CompiledPanel, quietPalette: ThemePalette? = nil) -> CompiledPanel {
        let q = quietPalette ?? palette.quieted()
        var out = panel
        let softBorder = Self.blendLeaf(panel.border, q.muted, t: 0.22)
        out.border = RGBA8(
            r: softBorder.r, g: softBorder.g, b: softBorder.b,
            a: UInt8(max(20, Int((Double(panel.border.a) * 0.65).rounded())))
        )
        out.accent = Self.blendLeaf(panel.accent, q.muted, t: 0.30)
        return out
    }

    /// Softens an explicit widget color toward the quiet palette's muted tone while preserving its hue.
    public func quietedColor(_ color: RGBA8, quietPalette: ThemePalette? = nil) -> RGBA8 {
        let q = quietPalette ?? palette.quieted()
        return Self.blendLeaf(color, q.muted, t: 0.28)
    }

    private static func blendLeaf(_ a: RGBA8, _ b: RGBA8, t: Double) -> RGBA8 {
        RGBA8(
            r: UInt8((Double(a.r) * (1.0 - t) + Double(b.r) * t).rounded()),
            g: UInt8((Double(a.g) * (1.0 - t) + Double(b.g) * t).rounded()),
            b: UInt8((Double(a.b) * (1.0 - t) + Double(b.b) * t).rounded()),
            a: a.a
        )
    }
}

public struct PackTheme: Equatable, Sendable {
    public var id: PackThemeID
    public var themeKey: String
    public var name: String
    public var description: String
    public var chrome: ChromeStyle
    public var cornerRadius: Double
    public var tokens: [String: String]
    public var style: ThemeStyle
    public var isUserTheme: Bool
    public var fileURL: URL?

    public init(
        id: PackThemeID,
        themeKey: String? = nil,
        name: String,
        description: String,
        chrome: ChromeStyle,
        cornerRadius: Double,
        tokens: [String: String],
        style: ThemeStyle,
        isUserTheme: Bool = false,
        fileURL: URL? = nil
    ) {
        self.id = id
        self.themeKey = themeKey ?? id.rawValue
        self.name = name
        self.description = description
        self.chrome = chrome
        self.cornerRadius = cornerRadius
        self.tokens = tokens
        var normalizedStyle = style
        normalizedStyle.themeKey = themeKey ?? id.rawValue
        normalizedStyle.defaultChrome = chrome
        self.style = normalizedStyle
        self.isUserTheme = isUserTheme
        self.fileURL = fileURL
    }

    public static var `default`: PackTheme { theme(for: .terminal) }

    public static func theme(for id: PackThemeID) -> PackTheme {
        all.first { $0.id == id } ?? all[0]
    }

    static func makePalette(_ tokens: [String: String]) -> ThemePalette {
        func c(_ key: String, _ fallback: String) -> RGBA8 {
            RGBA8(hex: tokens[key] ?? fallback) ?? RGBA8(hex: fallback)!
        }
        return ThemePalette(
            bg: c("bg", "#0b0d12cc"),
            stripBg: c("stripBg", "#0b0d12dc"),
            ink: c("ink", "#f2f4f8ff"),
            muted: c("muted", "#9aa4b5ff"),
            ok: c("ok", "#4ade80ff"),
            sky: c("sky", "#38bdf8ff"),
            violet: c("violet", "#a78bfaff"),
            slate: c("slate", "#7aa2f7ff"),
            warn: c("warn", "#f59e0bff"),
            crit: c("crit", "#fb7185ff"),
            hairline: c("hairline", "#ffffff22")
        )
    }

    public static let all: [PackTheme] = {
        let terminalTokens: [String: String] = [
            "bg": "#0b0d12cc",
            "stripBg": "#0b0d12dc",
            "ink": "#f2f4f8ff",
            "muted": "#9aa4b5ff",
            "ok": "#4ade80ff",
            "sky": "#38bdf8ff",
            "violet": "#a78bfaff",
            "slate": "#7aa2f7ff",
            "warn": "#f59e0bff",
            "crit": "#fb7185ff",
            "hairline": "#ffffff22",
        ]
        let bladerunnerTokens: [String: String] = [
            "bg": "#0e090ce0",
            "stripBg": "#0e090ceb",
            "ink": "#f8ede3ff",
            "muted": "#c49e8dff",
            "ok": "#22d3eeff",
            "sky": "#38bdf8ff",
            "violet": "#f472b6ff",
            "slate": "#f59e0bff",
            "warn": "#fb923cff",
            "crit": "#fb7185ff",
            "hairline": "#f59e0b60",
        ]
        let quakeTokens: [String: String] = [
            "bg": "#150f0ce8",
            "stripBg": "#150f0cf0",
            "ink": "#f7e5caff",
            "muted": "#bfa080ff",
            "ok": "#e8a848ff",
            "sky": "#e08638ff",
            "violet": "#f5c451ff",
            "slate": "#cfa06aff",
            "warn": "#fb923cff",
            "crit": "#f87171ff",
            "hairline": "#c97b3688",
        ]
        let spartanTokens: [String: String] = [
            "bg": "#051422dc",
            "stripBg": "#051422ea",
            "ink": "#e6f7ffff",
            "muted": "#7ec0deff",
            "ok": "#34d399ff",
            "sky": "#38e8ffff",
            "violet": "#818cf8ff",
            "slate": "#60a5faff",
            "warn": "#fbbf24ff",
            "crit": "#fb7185ff",
            "hairline": "#38e8ff64",
        ]
        let reactorTokens: [String: String] = [
            "bg": "#05111cd4",
            "stripBg": "#05111ce4",
            "ink": "#e8f6ffff",
            "muted": "#88bdd6ff",
            "ok": "#38bdf8ff",
            "sky": "#67e8f9ff",
            "violet": "#facc15ff",
            "slate": "#60a5faff",
            "warn": "#fbbf24ff",
            "crit": "#fb7185ff",
            "hairline": "#38bdf868",
        ]
        let noirTokens: [String: String] = [
            "bg": "#090704ec",
            "stripBg": "#090704f2",
            "ink": "#ffe8a8ff",
            "muted": "#c2964aff",
            "ok": "#f5b942ff",
            "sky": "#e6a632ff",
            "violet": "#ffd56bff",
            "slate": "#d99c36ff",
            "warn": "#fb923cff",
            "crit": "#ff6b35ff",
            "hairline": "#f5b94266",
        ]
        let deckTokens: [String: String] = [
            "bg": "#09070fec",
            "stripBg": "#09070ff2",
            "ink": "#f7f0ffff",
            "muted": "#bdaad8ff",
            "ok": "#ff9933ff",
            "sky": "#77aaffff",
            "violet": "#cc99ffff",
            "slate": "#ffcc99ff",
            "warn": "#ffbe42ff",
            "crit": "#ff6b81ff",
            "hairline": "#ff9933a0",
        ]
        let flightTokens: [String: String] = [
            "bg": "#070a0ee8",
            "stripBg": "#070a0ef2",
            "ink": "#f4f7faff",
            "muted": "#8ea2b8ff",
            "ok": "#22c55eff",
            "sky": "#38bdf8ff",
            "violet": "#e879f9ff",
            "slate": "#cbd5e1ff",
            "warn": "#f59e0bff",
            "crit": "#f87171ff",
            "hairline": "#94a3b848",
        ]

        return [
            PackTheme(
                id: .terminal,
                name: "Terminal",
                description: "Dark translucent slate with hairline boxes and emerald, sky, and violet accents",
                chrome: .box,
                cornerRadius: 6,
                tokens: terminalTokens,
                style: ThemeStyle(
                    themeID: .terminal,
                    frameStyle: .terminalBox,
                    headerStyle: .minimal,
                    headerFont: .sfMono,
                    bodyFont: .sfMono,
                    pillStyle: .chamferOutline,
                    meterStyle: .flat,
                    plotMark: .standard,
                    matrixMark: .standard,
                    atlasMark: .standard,
                    scanlines: false,
                    monochromeAmber: false,
                    palette: makePalette(terminalTokens)
                )
            ),
            PackTheme(
                id: .bladerunner,
                name: "Blade Runner",
                description: "Esper inspection console with chamfered chromatic frames, crop reticles, and neon cyan-amber traces",
                chrome: .chamfer,
                cornerRadius: 0,
                tokens: bladerunnerTokens,
                style: ThemeStyle(
                    themeID: .bladerunner,
                    frameStyle: .esperFrame,
                    headerStyle: .esperSerial,
                    headerFont: .ptMono,
                    bodyFont: .ptMono,
                    pillStyle: .neonBarTag,
                    meterStyle: .inspectionRuler,
                    plotMark: .esperExposure,
                    matrixMark: .contactSheet,
                    atlasMark: .esperEvidence,
                    scanlines: true,
                    monochromeAmber: false,
                    palette: makePalette(bladerunnerTokens)
                )
            ),
            PackTheme(
                id: .quake,
                name: "Quake",
                description: "Riveted iron-and-bronze arena console with stamped header plates, lagometer teeth, and armor gauges",
                chrome: .brackets,
                cornerRadius: 0,
                tokens: quakeTokens,
                style: ThemeStyle(
                    themeID: .quake,
                    frameStyle: .quakeArmor,
                    headerStyle: .quakePlate,
                    headerFont: .dinCondensed,
                    bodyFont: .sfMono,
                    pillStyle: .armorStencil,
                    meterStyle: .cartridgePips,
                    plotMark: .lagometer,
                    matrixMark: .armorWells,
                    atlasMark: .levelMap,
                    scanlines: false,
                    monochromeAmber: false,
                    palette: makePalette(quakeTokens)
                )
            ),
            PackTheme(
                id: .spartan,
                name: "Spartan Visor",
                description: "Tactical visor HUD with angled shield brows, slanted core banks, and circular motion-tracker atlas",
                chrome: .chamfer,
                cornerRadius: 0,
                tokens: spartanTokens,
                style: ThemeStyle(
                    themeID: .spartan,
                    frameStyle: .spartanVisor,
                    headerStyle: .visorBrow,
                    headerFont: .dinAlternate,
                    bodyFont: .sfMono,
                    pillStyle: .visorBracket,
                    meterStyle: .shieldBar,
                    plotMark: .visorTrace,
                    matrixMark: .slantedBanks,
                    atlasMark: .motionTracker,
                    scanlines: false,
                    monochromeAmber: false,
                    palette: makePalette(spartanTokens)
                )
            ),
            PackTheme(
                id: .reactor,
                name: "Arc Reactor",
                description: "Holographic glass HUD with concentric live arc dials, drafting callouts, and orbital reticles",
                chrome: .brackets,
                cornerRadius: 2,
                tokens: reactorTokens,
                style: ThemeStyle(
                    themeID: .reactor,
                    frameStyle: .arcReactor,
                    headerStyle: .reactorCallout,
                    headerFont: .dinAlternate,
                    bodyFont: .sfMono,
                    pillStyle: .holoChip,
                    meterStyle: .holoRail,
                    plotMark: .reactorDial,
                    matrixMark: .holoBars,
                    atlasMark: .holoGlobe,
                    scanlines: false,
                    monochromeAmber: false,
                    palette: makePalette(reactorTokens)
                )
            ),
            PackTheme(
                id: .noir,
                name: "Noir CRT",
                description: "Monochrome P3 amber phosphor CRT with scanlines, block waveforms, ASCII bars, and reverse-video tags",
                chrome: .box,
                cornerRadius: 2,
                tokens: noirTokens,
                style: ThemeStyle(
                    themeID: .noir,
                    frameStyle: .crtPhosphor,
                    headerStyle: .crtBar,
                    headerFont: .monaco,
                    bodyFont: .monaco,
                    pillStyle: .crtReverseVideo,
                    meterStyle: .asciiBracket,
                    plotMark: .crtPhosphor,
                    matrixMark: .asciiCells,
                    atlasMark: .crtTerminalMap,
                    scanlines: true,
                    monochromeAmber: true,
                    palette: makePalette(noirTokens)
                )
            ),
            PackTheme(
                id: .deck,
                name: "LCARS Deck",
                description: "Sweeping curved elbows, multi-color station rails, condensed cutout headers, and pill lozenges",
                chrome: .elbow,
                cornerRadius: 12,
                tokens: deckTokens,
                style: ThemeStyle(
                    themeID: .deck,
                    frameStyle: .lcarsElbow,
                    headerStyle: .lcarsCutout,
                    headerFont: .dinCondensed,
                    bodyFont: .sfMono,
                    pillStyle: .lcarsPill,
                    meterStyle: .lcarsPillBar,
                    plotMark: .lcarsBars,
                    matrixMark: .lcarsLozenge,
                    atlasMark: .lcarsSector,
                    scanlines: false,
                    monochromeAmber: false,
                    palette: makePalette(deckTokens)
                )
            ),
            PackTheme(
                id: .flight,
                name: "Flight Deck",
                description: "EFIS glass cockpit with moving instrument tapes, magenta pace bugs, FMA boxes, and navigation radar",
                chrome: .box,
                cornerRadius: 2,
                tokens: flightTokens,
                style: ThemeStyle(
                    themeID: .flight,
                    frameStyle: .avionicsBezel,
                    headerStyle: .avionicsFma,
                    headerFont: .dinCondensed,
                    bodyFont: .sfMono,
                    pillStyle: .fmaAnnunciator,
                    meterStyle: .efisTape,
                    plotMark: .avionicsTape,
                    matrixMark: .engineColumns,
                    atlasMark: .navDisplay,
                    scanlines: false,
                    monochromeAmber: false,
                    palette: makePalette(flightTokens)
                )
            ),
        ]
    }()
}
