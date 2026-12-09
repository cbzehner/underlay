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

public struct PackTheme: Equatable, Sendable {
    public var id: PackThemeID
    public var name: String
    public var description: String
    public var chrome: ChromeStyle
    public var cornerRadius: Double
    public var tokens: [String: String]

    public static var `default`: PackTheme { theme(for: .terminal) }

    public static func theme(for id: PackThemeID) -> PackTheme {
        all.first { $0.id == id } ?? all[0]
    }

    public static let all: [PackTheme] = [
        PackTheme(
            id: .terminal,
            name: "Terminal",
            description: "Dark translucent slate with hairline boxes and emerald, sky, and violet accents",
            chrome: .box,
            cornerRadius: 6,
            tokens: [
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
                "hairline": "#ffffff20",
            ]
        ),
        PackTheme(
            id: .bladerunner,
            name: "Blade Runner",
            description: "Rain-soaked LA noir with chamfered frames, neon amber, and electric cyan",
            chrome: .chamfer,
            cornerRadius: 3,
            tokens: [
                "bg": "#110c0cd4",
                "stripBg": "#110c0ce2",
                "ink": "#f8ede3ff",
                "muted": "#c2a190ff",
                "ok": "#22d3eeff",
                "sky": "#38bdf8ff",
                "violet": "#f472b6ff",
                "slate": "#f59e0bff",
                "warn": "#fb923cff",
                "crit": "#fb7185ff",
                "hairline": "#f59e0b48",
            ]
        ),
        PackTheme(
            id: .quake,
            name: "Quake",
            description: "Bronze tactical console with corner brackets, molten amber, and rust trim",
            chrome: .brackets,
            cornerRadius: 2,
            tokens: [
                "bg": "#16100cd8",
                "stripBg": "#16100ce6",
                "ink": "#f5e6d3ff",
                "muted": "#b89678ff",
                "ok": "#e8a848ff",
                "sky": "#d97736ff",
                "violet": "#eab308ff",
                "slate": "#c28550ff",
                "warn": "#f97316ff",
                "crit": "#ef4444ff",
                "hairline": "#c97b3662",
            ]
        ),
        PackTheme(
            id: .spartan,
            name: "Spartan Visor",
            description: "Tactical HUD with chamfered bezels, ice cyan telemetry, and shield amber",
            chrome: .chamfer,
            cornerRadius: 4,
            tokens: [
                "bg": "#061624d2",
                "stripBg": "#061624e2",
                "ink": "#e6f7ffff",
                "muted": "#7eb6d4ff",
                "ok": "#34d399ff",
                "sky": "#38e8ffff",
                "violet": "#818cf8ff",
                "slate": "#60a5faff",
                "warn": "#fbbf24ff",
                "crit": "#f43f5eff",
                "hairline": "#38e8ff50",
            ]
        ),
        PackTheme(
            id: .reactor,
            name: "Arc Reactor",
            description: "Holographic glass with bracketed panels, arc cyan, and stark gold",
            chrome: .brackets,
            cornerRadius: 8,
            tokens: [
                "bg": "#07131dc8",
                "stripBg": "#07131ddc",
                "ink": "#e8f6ffff",
                "muted": "#8ab8d0ff",
                "ok": "#38bdf8ff",
                "sky": "#67e8f9ff",
                "violet": "#facc15ff",
                "slate": "#60a5faff",
                "warn": "#fbbf24ff",
                "crit": "#fb7185ff",
                "hairline": "#38bdf858",
            ]
        ),
        PackTheme(
            id: .noir,
            name: "Noir CRT",
            description: "Monochrome phosphor amber terminal with chamfered CRT frames",
            chrome: .chamfer,
            cornerRadius: 2,
            tokens: [
                "bg": "#0c0b09dc",
                "stripBg": "#0c0b09ea",
                "ink": "#ffe6b0ff",
                "muted": "#b39054ff",
                "ok": "#f5b942ff",
                "sky": "#e5a034ff",
                "violet": "#ffd166ff",
                "slate": "#d4943aff",
                "warn": "#f97316ff",
                "crit": "#e05a3aff",
                "hairline": "#f5b9424a",
            ]
        ),
        PackTheme(
            id: .deck,
            name: "LCARS Deck",
            description: "High-contrast pill blocks in tangerine, lavender, and starfleet sky",
            chrome: .block,
            cornerRadius: 14,
            tokens: [
                "bg": "#14111cd6",
                "stripBg": "#14111ce4",
                "ink": "#f7f1ffff",
                "muted": "#b2a4c8ff",
                "ok": "#ff9f43ff",
                "sky": "#60a5faff",
                "violet": "#c084fcff",
                "slate": "#a78bfaff",
                "warn": "#fbbf24ff",
                "crit": "#fb7185ff",
                "hairline": "#ff9f4382",
            ]
        ),
        PackTheme(
            id: .flight,
            name: "Flight Deck",
            description: "Avionics cockpit glass with crisp hairlines, instrument orange, and emerald",
            chrome: .box,
            cornerRadius: 2,
            tokens: [
                "bg": "#0b0c0fd6",
                "stripBg": "#0b0c0fe4",
                "ink": "#f4f6f8ff",
                "muted": "#8e99a8ff",
                "ok": "#22c55eff",
                "sky": "#ff7a18ff",
                "violet": "#38bdf8ff",
                "slate": "#94a3b8ff",
                "warn": "#f59e0bff",
                "crit": "#ef4444ff",
                "hairline": "#ffffff2c",
            ]
        ),
    ]
}
