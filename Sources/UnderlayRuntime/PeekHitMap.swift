import Foundation
import TelemetryCore

// MARK: - Global Hotkey Specification (Pure, Zero Carbon Import)

/// Pure modifier mask for global Peek hotkeys. Translated to Carbon `optionKey`/`controlKey`/etc.
/// inside `UnderlayApp` so `UnderlayRuntime` stays completely UI/HIToolbox-free.
public struct PeekHotkeyModifiers: OptionSet, Equatable, Hashable, Codable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let command = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)
}

/// Pure, serializable global hotkey binding for HUD Peek (`peek_hotkey = ctrl+opt+u` or `off`).
public struct PeekHotkeySpec: Equatable, Hashable, Codable, Sendable {
    public var keyName: String
    /// ANSI virtual key code matching macOS `HIToolbox/Events.h` (`kVK_ANSI_*`, `kVK_Space`, etc.).
    public var keyCode: UInt32
    public var modifiers: PeekHotkeyModifiers

    public static let defaultHotkey = PeekHotkeySpec(
        keyName: "u",
        keyCode: 0x20, // kVK_ANSI_U
        modifiers: [.control, .option]
    )

    public init(keyName: String, keyCode: UInt32, modifiers: PeekHotkeyModifiers) {
        self.keyName = keyName.lowercased()
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Canonical config string such as `ctrl+opt+u` or `opt+shift+space`.
    public var serialized: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        parts.append(keyName)
        return parts.joined(separator: "+")
    }

    /// Compact macOS glyph label such as `⌃⌥U` or `⌥⇧Space`.
    public var displayString: String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option) { out += "⌥" }
        if modifiers.contains(.shift) { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        out += Self.displayKeyName(keyName)
        return out
    }

    public enum ParseResult: Equatable, Sendable {
        case disabled
        case hotkey(PeekHotkeySpec)
    }

    /// Parses a config value (`off`/`none`/`disabled` or `mod+...+key`).
    /// Requires at least one modifier so bare typing keys can never be hijacked.
    public static func parse(_ raw: String) -> ParseResult? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "off" || trimmed == "none" || trimmed == "disabled" {
            return .disabled
        }
        let tokens = trimmed.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard tokens.count >= 2 else { return nil }

        var mods: PeekHotkeyModifiers = []
        var parsedKey: (String, UInt32)?

        for token in tokens {
            guard !token.isEmpty else { return nil }
            switch token {
            case "cmd", "command", "super":
                mods.insert(.command)
            case "opt", "option", "alt":
                mods.insert(.option)
            case "ctrl", "control":
                mods.insert(.control)
            case "shift":
                mods.insert(.shift)
            default:
                guard parsedKey == nil, let mapped = keyCodeMap[token] else { return nil }
                parsedKey = (mapped.canonical, mapped.code)
            }
        }
        guard !mods.isEmpty, let (canonical, code) = parsedKey else { return nil }
        return .hotkey(PeekHotkeySpec(keyName: canonical, keyCode: code, modifiers: mods))
    }

    private static func displayKeyName(_ key: String) -> String {
        switch key {
        case "space": return "Space"
        case "tab": return "⇥"
        case "grave": return "`"
        case "minus": return "-"
        case "equal": return "="
        default: return key.uppercased()
        }
    }

    // ANSI virtual key codes from Carbon HIToolbox/Events.h.
    private static let keyCodeMap: [String: (canonical: String, code: UInt32)] = [
        "a": ("a", 0x00), "s": ("s", 0x01), "d": ("d", 0x02), "f": ("f", 0x03),
        "h": ("h", 0x04), "g": ("g", 0x05), "z": ("z", 0x06), "x": ("x", 0x07),
        "c": ("c", 0x08), "v": ("v", 0x09), "b": ("b", 0x0B), "q": ("q", 0x0C),
        "w": ("w", 0x0D), "e": ("e", 0x0E), "r": ("r", 0x0F), "y": ("y", 0x10),
        "t": ("t", 0x11), "1": ("1", 0x12), "2": ("2", 0x13), "3": ("3", 0x14),
        "4": ("4", 0x15), "6": ("6", 0x16), "5": ("5", 0x17), "equal": ("equal", 0x18),
        "9": ("9", 0x19), "7": ("7", 0x1A), "minus": ("minus", 0x1B), "8": ("8", 0x1C),
        "0": ("0", 0x1D), "o": ("o", 0x1F), "u": ("u", 0x20), "i": ("i", 0x22),
        "p": ("p", 0x23), "l": ("l", 0x25), "j": ("j", 0x26), "k": ("k", 0x28),
        "n": ("n", 0x2D), "m": ("m", 0x2E), "tab": ("tab", 0x30), "space": ("space", 0x31),
        "grave": ("grave", 0x32), "backtick": ("grave", 0x32), "`": ("grave", 0x32),
        "f1": ("f1", 0x7A), "f2": ("f2", 0x78), "f3": ("f3", 0x63), "f4": ("f4", 0x76),
        "f5": ("f5", 0x60), "f6": ("f6", 0x61), "f7": ("f7", 0x62), "f8": ("f8", 0x64),
        "f9": ("f9", 0x65), "f10": ("f10", 0x6D), "f11": ("f11", 0x67), "f12": ("f12", 0x6F),
    ]
}

// MARK: - Hold-to-Glance vs. Tap-to-Latch Gesture State Machine

public enum PeekPresentationMode: Equatable, Sendable {
    case closed
    case glancing
    case latched
}

public enum PeekGestureEffect: Equatable, Sendable {
    case none
    case showGlancing
    case latchInteractive
    case dismiss
}

/// Pure, testable state machine for Carbon hotkey press/release handling:
/// - Hold >= `holdThresholdNs` (250ms): passive glance without stealing focus, dismisses on release.
/// - Quick tap < `holdThresholdNs`: transitions to latched interactive HUD on release.
/// - Pressing hotkey while latched: dismisses immediately and suppresses the paired release.
public struct PeekGestureStateMachine: Equatable, Sendable {
    public static let defaultHoldThresholdNs: UInt64 = 250_000_000

    public let holdThresholdNs: UInt64
    public private(set) var mode: PeekPresentationMode = .closed
    private var pressedAtNs: UInt64?
    private var suppressNextKeyUp = false

    public init(holdThresholdNs: UInt64 = PeekGestureStateMachine.defaultHoldThresholdNs) {
        self.holdThresholdNs = holdThresholdNs
    }

    @discardableResult
    public mutating func keyDown(nowNs: UInt64) -> PeekGestureEffect {
        switch mode {
        case .closed:
            mode = .glancing
            pressedAtNs = nowNs
            suppressNextKeyUp = false
            return .showGlancing
        case .glancing:
            // Key repeat while already holding: ignore.
            return .none
        case .latched:
            mode = .closed
            pressedAtNs = nil
            suppressNextKeyUp = true
            return .dismiss
        }
    }

    @discardableResult
    public mutating func keyUp(nowNs: UInt64) -> PeekGestureEffect {
        if suppressNextKeyUp {
            suppressNextKeyUp = false
            return .none
        }
        guard mode == .glancing else { return .none }
        let elapsed = pressedAtNs.map { nowNs >= $0 ? (nowNs - $0) : 0 } ?? holdThresholdNs
        pressedAtNs = nil
        if elapsed >= holdThresholdNs {
            mode = .closed
            return .dismiss
        } else {
            mode = .latched
            return .latchInteractive
        }
    }

    @discardableResult
    public mutating func toggleLatched() -> PeekGestureEffect {
        pressedAtNs = nil
        suppressNextKeyUp = false
        switch mode {
        case .closed, .glancing:
            mode = .latched
            return .latchInteractive
        case .latched:
            mode = .closed
            return .dismiss
        }
    }

    @discardableResult
    public mutating func dismiss() -> PeekGestureEffect {
        pressedAtNs = nil
        suppressNextKeyUp = false
        guard mode != .closed else { return .none }
        mode = .closed
        return .dismiss
    }
}

// MARK: - Closed Zero-TCC Action Verbs

/// Strictly closed action verb set for HUD Peek. Never runs arbitrary shell commands
/// and never requires TCC permissions.
public enum PeekAction: Equatable, Hashable, Codable, Sendable {
    case copy(label: String, text: String)
    case openLocalURL(label: String, urlString: String)
    case revealPath(label: String, path: String)
    case terminateProcess(key: ProcessKey, name: String)
    case ignoreRunaway(key: ProcessKey, name: String)

    public var label: String {
        switch self {
        case .copy(let label, _): return label
        case .openLocalURL(let label, _): return label
        case .revealPath(let label, _): return label
        case .terminateProcess(_, let name): return "Quit \(name)…"
        case .ignoreRunaway: return "Ignore Runaway"
        }
    }

    public var isDestructive: Bool {
        if case .terminateProcess = self { return true }
        return false
    }

    /// Validates that a URL string strictly targets a local loopback HTTP/HTTPS endpoint
    /// with no embedded credentials, preventing arbitrary external navigation or scheme abuse.
    public static func validatedLocalURL(from raw: String) -> URL? {
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              comps.user == nil, comps.password == nil,
              let host = comps.host?.lowercased(),
              host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]",
              let port = comps.port,
              (1...65535).contains(port) else { return nil }
        return comps.url
    }

    /// Validates that a reveal path is a normalized absolute local filesystem path with no NUL bytes.
    public static func validatedRevealPath(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"),
              !trimmed.contains("\0"),
              trimmed.count > 1 else { return nil }
        return trimmed
    }
}

// MARK: - Pure Geometry-Addressed HitMap

public enum PeekTargetKind: String, Equatable, Codable, Sendable {
    case panel
    case row
}

public struct PeekTarget: Equatable, Identifiable, Sendable {
    public var id: String
    public var panelID: String
    public var kind: PeekTargetKind
    /// Top-down canvas-local rectangle (`(0,0)` at top-left of `ResolvedDisplayPlan.windowBounds`).
    public var rect: PackRect
    public var title: String
    public var subtitle: String?
    public var whyHighlighted: String?
    public var attentionLevel: AttentionLevel
    public var actions: [PeekAction]

    public init(
        id: String,
        panelID: String,
        kind: PeekTargetKind,
        rect: PackRect,
        title: String,
        subtitle: String? = nil,
        whyHighlighted: String? = nil,
        attentionLevel: AttentionLevel = .nominal,
        actions: [PeekAction] = []
    ) {
        self.id = id
        self.panelID = panelID
        self.kind = kind
        self.rect = rect
        self.title = title
        self.subtitle = subtitle
        self.whyHighlighted = whyHighlighted
        self.attentionLevel = attentionLevel
        self.actions = actions
    }
}

public struct PeekPoint: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// Pure, geometry-addressed interaction map emitted from a `ResolvedDisplayPlan`,
/// `TelemetryFrame`, and `EvaluatedRules` without touching AppKit or CoreGraphics.
public struct PeekHitMap: Equatable, Sendable {
    public var canvasSize: PackSize
    public var targets: [PeekTarget]

    public init(canvasSize: PackSize = PackSize(width: 0, height: 0), targets: [PeekTarget] = []) {
        self.canvasSize = canvasSize
        self.targets = targets
    }

    public func hitTest(point: PeekPoint) -> PeekTarget? {
        // Prefer specific row targets before falling back to enclosing panel targets.
        if let row = targets.first(where: { $0.kind == .row && Self.contains($0.rect, point) }) {
            return row
        }
        return targets.first(where: { $0.kind == .panel && Self.contains($0.rect, point) })
    }

    public func indexOf(targetID: String?) -> Int? {
        guard let targetID else { return nil }
        return targets.firstIndex { $0.id == targetID }
    }

    private static func agentRowID(_ row: CodingAgentRow, panelID: String) -> String {
        let key = row.key.pid > 0 ? "\(row.key.pid):\(row.key.startAbstime)" : "session:\(row.sessionId ?? row.worktree)"
        return "row:\(panelID):procAgents:\(key)"
    }

    /// A process can host a new session, and a session can ask for a different
    /// approval while the menu is open. CPU and memory readings may still change.
    public func target(for agent: CodingAgentRow, in fleet: CodingAgentSnapshot?) -> PeekTarget? {
        guard let fleet, fleet.status.freshness == .live,
              agent.sessionId != nil || (agent.key.pid > 0 && agent.key.startAbstime > 0),
              fleet.agents.contains(where: {
                  $0.agent == agent.agent && $0.key == agent.key && $0.sessionId == agent.sessionId
                      && $0.state == agent.state && $0.hookToolName == agent.hookToolName
                      && $0.hookSummary == agent.hookSummary && $0.worktreePath == agent.worktreePath
              }) else { return nil }
        return targets.first { $0.kind == .row && $0.id == Self.agentRowID(agent, panelID: $0.panelID) }
    }

    /// Selects the highest-attention target first (preferring flagged rows), or the first target.
    public func defaultSelectionIndex() -> Int? {
        guard !targets.isEmpty else { return nil }
        if let best = targets.enumerated().max(by: { lhs, rhs in
            if lhs.element.attentionLevel != rhs.element.attentionLevel {
                return lhs.element.attentionLevel < rhs.element.attentionLevel
            }
            let lhsHasWhy = lhs.element.whyHighlighted != nil
            let rhsHasWhy = rhs.element.whyHighlighted != nil
            if lhsHasWhy != rhsHasWhy { return !lhsHasWhy && rhsHasWhy }
            if lhs.element.kind != rhs.element.kind {
                return lhs.element.kind == .panel && rhs.element.kind == .row
            }
            return lhs.offset > rhs.offset
        }) {
            return best.offset
        }
        return 0
    }

    public func indexAfter(_ current: Int?, delta: Int) -> Int? {
        guard !targets.isEmpty else { return nil }
        guard let current, current >= 0, current < targets.count else {
            return delta >= 0 ? 0 : targets.count - 1
        }
        let next = (current + delta) % targets.count
        return next < 0 ? next + targets.count : next
    }

    private static func contains(_ rect: PackRect, _ pt: PeekPoint) -> Bool {
        pt.x >= rect.x && pt.x <= rect.x + rect.width && pt.y >= rect.y && pt.y <= rect.y + rect.height
    }

    /// Builds a deterministic `PeekHitMap` from a resolved display plan and live frame.
    /// Pass `backingScale` and optional `tableGlyphHeightsPx` (mapping `(widget, slotScale)` to
    /// exact `GlyphAtlas` pixel cell heights) so row rects match `SurfaceRenderer.renderTable`
    /// to the pixel at both 1× and 2×.
    public static func build(
        plan: ResolvedDisplayPlan,
        frame: TelemetryFrame,
        evaluated: EvaluatedRules = EvaluatedRules(),
        backingScale: Double = 2.0,
        tableGlyphHeightsPx: ((CompiledWidget, Double) -> (hdrPx: Int, bodyPx: Int))? = nil
    ) -> PeekHitMap {
        let wb = plan.windowBounds
        let nowMono = frame.snapshot.monotonicNs
        let nowWall = frame.snapshot.wallUnixSeconds
        var targets: [PeekTarget] = []

        func canvasRect(_ r: PackRect) -> PackRect {
            PackRect(x: r.x - wb.x, y: r.y - wb.y, width: r.width, height: r.height)
        }

        for placed in plan.panels {
            let panel = placed.panel
            let pRect = canvasRect(placed.rect)
            let pAttention = evaluated.attention(for: panel.id)
            let provs = evaluated.provenance(for: panel.id)
            let whyText: String? = provs.isEmpty
                ? nil
                : provs.map { $0.explanation(nowMonotonicNs: nowMono, nowWallUnixSeconds: nowWall) }.joined(separator: " · ")

            var rowTargetsForPanel: [PeekTarget] = []
            for pw in placed.widgets where pw.widget.kind == .table {
                let w = pw.widget
                let wRect = canvasRect(pw.rect)
                let rows = extractTableRowTargets(
                    panelID: panel.id,
                    widget: w,
                    widgetRect: wRect,
                    panelWhy: whyText,
                    frame: frame,
                    backingScale: backingScale,
                    tableGlyphHeightsPx: tableGlyphHeightsPx
                )
                rowTargetsForPanel.append(contentsOf: rows)
            }

            // Always include the panel target if it has provenance/attention or no interactive rows,
            // and place it before/after rows cleanly so panel-level inspection is always reachable.
            let panelSummary = buildPanelSummary(panel: panel, frame: frame, whyText: whyText)
            if whyText != nil || rowTargetsForPanel.isEmpty || !panelSummary.actions.isEmpty {
                targets.append(PeekTarget(
                    id: "panel:\(panel.id)",
                    panelID: panel.id,
                    kind: .panel,
                    rect: pRect,
                    title: panelSummary.title,
                    subtitle: panelSummary.subtitle,
                    whyHighlighted: whyText,
                    attentionLevel: pAttention,
                    actions: panelSummary.actions
                ))
            }
            targets.append(contentsOf: rowTargetsForPanel)
        }

        return PeekHitMap(
            canvasSize: PackSize(width: wb.width, height: wb.height),
            targets: targets
        )
    }

    // MARK: - Table Geometry Matching `SurfaceRenderer.renderTable`

    /// Computes top-down canvas-local row rectangles using the exact `PackCompiler.tableSurfaceMetrics`
    /// clamped slot height and `TableProjector.computeRowLayout` vertical math used by `SurfaceRenderer.renderTable`.
    public static func tableRowRects(
        widget: CompiledWidget,
        widgetRect: PackRect,
        rowCount: Int,
        backingScale: Double = 2.0,
        tableGlyphHeightsPx: ((CompiledWidget, Double) -> (hdrPx: Int, bodyPx: Int))? = nil
    ) -> [PackRect] {
        guard rowCount > 0, widgetRect.width > 4, widgetRect.height > 8 else { return [] }
        let tm = PackCompiler.tableSurfaceMetrics(
            widthPt: widgetRect.width,
            heightPt: widgetRect.height,
            rows: widget.rows,
            fontSize: widget.fontSize,
            backingScale: backingScale
        )
        let s = max(0.25, tm.scale)
        let hdrPx: Int
        let bodyPx: Int
        if let custom = tableGlyphHeightsPx?(widget, s) {
            hdrPx = max(1, custom.hdrPx)
            bodyPx = max(1, custom.bodyPx)
        } else {
            let hdrFont = max(9.5, widget.fontSize - 1.5)
            hdrPx = max(1, Int((hdrFont * 1.32 * s).rounded(.up)))
            bodyPx = max(1, Int((widget.fontSize * 1.32 * s).rounded(.up)))
        }
        let layout = TableProjector.computeRowLayout(
            slotPixelHeight: tm.pixelHeight,
            scale: s,
            rows: widget.rows,
            hdrCellHeightPx: hdrPx,
            bodyCellHeightPx: bodyPx
        )

        var rects: [PackRect] = []
        let limit = min(rowCount, widget.rows)
        for idx in 0..<limit {
            let rowTopPx = layout.bodyTop + idx * layout.rowHeightPx
            if rowTopPx + layout.bodyCellHeightPx > tm.pixelHeight { break }
            let rowHPx = min(layout.rowHeightPx, tm.pixelHeight - rowTopPx)
            rects.append(PackRect(
                x: widgetRect.x,
                y: widgetRect.y + Double(rowTopPx) / s,
                width: tm.ptWidth,
                height: Double(rowHPx) / s
            ))
        }
        return rects
    }

    private static func extractTableRowTargets(
        panelID: String,
        widget: CompiledWidget,
        widgetRect: PackRect,
        panelWhy: String?,
        frame: TelemetryFrame,
        backingScale: Double,
        tableGlyphHeightsPx: ((CompiledWidget, Double) -> (hdrPx: Int, bodyPx: Int))?
    ) -> [PeekTarget] {
        guard let collection = widget.bind.first?.collectionID else { return [] }
        let coreCount = Double(max(1, frame.logicalCoreCount))

        switch collection {
        case .procTopCpu, .procTopMem, .procTopWakeups, .procTopDisk, .procRunaways, .procSentinel:
            let ordered = TableProjector.visibleProcessRows(widget: widget, collection: collection, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: ordered.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            return zip(ordered, rects).map { row, rect in
                let isFlagged = row.flag != .none && !frame.ignoredProcessKeys.contains(row.key)
                let macPct = row.cpuPercent / coreCount
                let memStr = formatBytes(Double(row.footprintBytes))
                let level: AttentionLevel = isFlagged ? (row.flag == .wakeups ? .notice : .needsYou) : .nominal
                var sub = String(format: "PID %d · %.1f%% Mac (%.2fc) · %@", row.key.pid, macPct, row.cpuPercent / 100.0, memStr)
                if isFlagged { sub += " · \(formatRunawayTag(row))" }
                var actions: [PeekAction] = [
                    .copy(label: "Copy PID", text: "\(row.key.pid)"),
                    .copy(label: "Copy Quit Command", text: "kill \(row.key.pid)"),
                ]
                if let path = row.executablePath, let validPath = PeekAction.validatedRevealPath(from: path) {
                    actions.append(.revealPath(label: "Reveal Binary", path: validPath))
                }
                if isFlagged {
                    actions.append(.ignoreRunaway(key: row.key, name: row.name))
                }
                actions.append(.terminateProcess(key: row.key, name: row.name))
                return PeekTarget(
                    id: "row:\(panelID):\(collection.rawValue):\(row.key.pid):\(row.key.startAbstime)",
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: "\(row.name) · PID \(row.key.pid)",
                    subtitle: sub,
                    whyHighlighted: isFlagged ? "\(formatRunawayTag(row)) — \(sub)" : panelWhy,
                    attentionLevel: level,
                    actions: actions
                )
            }

        case .netListeners:
            let rows = TableProjector.visibleDevPortRows(widget: widget, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: rows.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            return zip(rows, rects).map { row, rect in
                let urlStr = "http://localhost:\(row.port)"
                var actions: [PeekAction] = []
                if PeekAction.validatedLocalURL(from: urlStr) != nil {
                    actions.append(.openLocalURL(label: "Open :\(row.port)", urlString: urlStr))
                }
                actions.append(.copy(label: "Copy URL", text: urlStr))
                actions.append(.copy(label: "Copy Quit Command", text: "kill \(row.pid)"))
                return PeekTarget(
                    id: "row:\(panelID):netListeners:\(row.pid):\(row.port):\(row.bindLabel)",
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: ":\(row.port) · \(row.processName)",
                    subtitle: "\(row.bindLabel) · PID \(row.pid) · \(row.clientCount) client(s) · \(formatBytes(Double(row.footprintBytes)))",
                    whyHighlighted: row.isLanExposed ? "Bound to \(row.bindLabel) (LAN-exposed)" : panelWhy,
                    attentionLevel: row.isLanExposed ? .notice : .nominal,
                    actions: actions
                )
            }

        case .procAgents:
            let rows = TableProjector.visibleCodingAgentRows(widget: widget, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: rows.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            return zip(rows, rects).map { row, rect in
                let level: AttentionLevel
                switch row.state {
                case .approval, .error, .stalled: level = .needsYou
                case .input: level = .notice
                default: level = .nominal
                }
                let macPct = row.cpuPercent / coreCount
                var subParts: [String] = ["[\(row.source.badgeLabel)] \(row.displayPillLabel)"]
                if let tool = row.hookToolName, !tool.isEmpty {
                    subParts.append(tool)
                }
                if let summary = row.hookSummary, !summary.isEmpty {
                    subParts.append(summary)
                }
                if row.key.pid > 0 {
                    subParts.append("PID \(row.key.pid)")
                    subParts.append(String(format: "%.1f%% Mac", macPct))
                    subParts.append(formatBytes(Double(row.footprintBytes)))
                }
                let subtitle = subParts.joined(separator: " · ")

                let why: String?
                switch row.state {
                case .approval:
                    let detail = row.hookSummary ?? row.hookToolName.map { "Approve \($0)" } ?? "Tool approval pending"
                    why = "Waiting for approval (hook-verified) · \(detail)"
                case .error:
                    why = "Agent reported error (hook-verified)" + (row.hookSummary.map { " · \($0)" } ?? "")
                case .input:
                    why = "Waiting for user input (hook-verified)" + (row.hookSummary.map { " · \($0)" } ?? "")
                case .stalled:
                    why = "Agent sustained high CPU without progress"
                default:
                    why = panelWhy
                }

                var actions: [PeekAction] = [
                    .copy(label: "Copy Details", text: "\(row.displayAgent) (\(row.worktree)) · \(subtitle)"),
                ]
                if let wtPath = row.worktreePath, let validPath = PeekAction.validatedRevealPath(from: wtPath) {
                    actions.append(.revealPath(label: "Show Folder", path: validPath))
                }
                if row.key.pid > 0 {
                    actions.append(.copy(label: "Copy PID", text: "\(row.key.pid)"))
                    if row.state != .approval && row.state != .input && row.state != .error {
                        actions.append(.terminateProcess(key: row.key, name: row.agent.displayName))
                    }
                }
                return PeekTarget(
                    id: agentRowID(row, panelID: panelID),
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: "\(row.displayAgent) · \(row.worktree)",
                    subtitle: subtitle,
                    whyHighlighted: why,
                    attentionLevel: level,
                    actions: actions
                )
            }

        case .devBuilds:
            let rows = TableProjector.visibleDevBuildRows(widget: widget, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: rows.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            return zip(rows, rects).map { row, rect in
                let macPct = row.cpuPercent / coreCount
                let summary = String(format: "%@ in %@ · %@ · %.1f%% Mac · %@", row.displayToolchain, row.repo, row.state.pillLabel, macPct, formatBytes(Double(row.footprintBytes)))
                let distinctGroup = row.groupKey ?? row.repo
                return PeekTarget(
                    id: "row:\(panelID):devBuilds:\(row.toolchain):\(distinctGroup)",
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: "\(row.displayToolchain) · \(row.repo)",
                    subtitle: String(format: "%@ · %.1f%% Mac · %@", row.state.pillLabel, macPct, formatBytes(Double(row.footprintBytes))),
                    whyHighlighted: row.state == .hot ? "High compiler/build CPU activity" : panelWhy,
                    attentionLevel: row.state == .hot ? .notice : .nominal,
                    actions: [.copy(label: "Copy summary", text: summary)]
                )
            }

        case .aiQuotas:
            let rows = TableProjector.visibleAIQuotaRows(widget: widget, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: rows.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            let showRemaining = frame.aiQuotasDisplay == .remaining
            return zip(rows, rects).map { row, rect in
                let usedPct = Int((row.usedFraction * 100).rounded())
                let shownPct = showRemaining ? Int((max(0.0, 1.0 - row.usedFraction) * 100).rounded()) : usedPct
                let metricWord = showRemaining ? "left" : "used"
                let level: AttentionLevel
                switch row.status {
                case .exhausted, .relogin, .error: level = .needsYou
                case .degraded: level = .notice
                case .ok: level = usedPct >= 90 ? .needsYou : (usedPct >= 80 ? .notice : .nominal)
                }
                let statusText = "\(row.name) (\(row.window)) · \(shownPct)% \(metricWord) · \(row.status.rawValue)"
                return PeekTarget(
                    id: "row:\(panelID):aiQuotas:\(row.id):\(row.window)",
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: "\(row.name) (\(row.window))",
                    subtitle: "\(shownPct)% \(metricWord) · \(row.status.rawValue.uppercased())" + (row.resetLabel.map { " · resets \($0)" } ?? ""),
                    whyHighlighted: level != .nominal ? statusText : panelWhy,
                    attentionLevel: level,
                    actions: [.copy(label: "Copy status", text: statusText)]
                )
            }

        case .netEgressFlows:
            let rows = TableProjector.visibleEgressFlowRows(widget: widget, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: rows.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            return zip(rows, rects).map { row, rect in
                let endpoint = "\(row.remoteAddress):\(row.remotePort)"
                return PeekTarget(
                    id: "row:\(panelID):netEgress:\(row.pid):\(row.remoteAddress):\(row.remotePort):\(row.transport.rawValue)",
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: "\(row.processName) → \(endpoint)",
                    subtitle: "\(row.transport.rawValue) · \(row.region.rawValue) · \(row.flowCount) flow(s) · PID \(row.pid)",
                    whyHighlighted: row.isAnomalous ? "Non-standard outbound \(row.transport.rawValue) port \(row.remotePort)" : panelWhy,
                    attentionLevel: row.isAnomalous ? .needsYou : .nominal,
                    actions: [
                        .copy(label: "Copy endpoint", text: endpoint),
                        .copy(label: "Copy Quit Command", text: "kill \(row.pid)"),
                    ]
                )
            }

        case .powerSleepAssertions:
            let rows = TableProjector.visibleSleepAssertions(widget: widget, frame: frame)
            let rects = tableRowRects(widget: widget, widgetRect: widgetRect, rowCount: rows.count, backingScale: backingScale, tableGlyphHeightsPx: tableGlyphHeightsPx)
            return zip(rows, rects).map { row, rect in
                return PeekTarget(
                    id: "row:\(panelID):sleepLock:\(row.pid):\(row.scope.rawValue):\(row.assertionName)",
                    panelID: panelID,
                    kind: .row,
                    rect: rect,
                    title: "\(row.processName) · \(row.scope.pillLabel)",
                    subtitle: "PID \(row.pid) · \(row.assertionName)",
                    whyHighlighted: panelWhy,
                    attentionLevel: .nominal,
                    actions: [
                        .copy(label: "Copy PID", text: "\(row.pid)"),
                        .copy(label: "Copy Quit Command", text: "kill \(row.pid)"),
                    ]
                )
            }
        }
    }

    private static func buildPanelSummary(
        panel: CompiledPanel,
        frame: TelemetryFrame,
        whyText: String?
    ) -> (title: String, subtitle: String?, actions: [PeekAction]) {
        let q = frame.snapshot.quantized
        let id = panel.id.lowercased()
        var actions: [PeekAction] = []
        if let whyText {
            actions.append(.copy(label: "Copy why", text: "\(panel.id.uppercased()): \(whyText)"))
        }

        if id.contains("cpu") {
            let sub = String(format: "CPU %d%% · Load %.2f · %d cores", q.cpuPercent, frame.snapshot.host.load1m, frame.logicalCoreCount)
            actions.append(.copy(label: "Copy CPU", text: sub))
            return ("CPU", sub, actions)
        }
        if id.contains("mem") {
            let m = frame.snapshot.memory
            let sub = "RAM \(q.memoryPercent)% (\(q.memoryPressure.label)) · Swap \(formatBytes(Double(m.swapUsedBytes)))"
            actions.append(.copy(label: "Copy RAM", text: sub))
            return ("Memory", sub, actions)
        }
        if id.contains("route") || id.contains("net") {
            if let r = frame.snapshot.networkRoute, r.status.freshness != .unavailable {
                var parts = ["\(r.interfaceName) (\(r.hardwareKind))", r.linkState.label]
                if let gw = r.gateway, !gw.isEmpty { parts.append("GW \(gw)") }
                if let dns = r.primaryDns, !dns.isEmpty { parts.append("DNS \(dns)") }
                let sub = parts.joined(separator: " · ")
                if let gw = r.gateway, !gw.isEmpty {
                    actions.append(.copy(label: "Copy GW", text: gw))
                }
                if let dns = r.primaryDns, !dns.isEmpty {
                    actions.append(.copy(label: "Copy DNS", text: dns))
                }
                actions.append(.copy(label: "Copy Route", text: sub))
                return ("Network", sub, actions)
            }
            let sub = "\(q.networkInterface) · ↓\(q.rxKBPerSec) KB/s ↑\(q.txKBPerSec) KB/s"
            actions.append(.copy(label: "Copy Net", text: sub))
            return ("Network", sub, actions)
        }
        if id.contains("disk") || id.contains("storage") {
            if let s = frame.snapshot.storage, s.spaceAvailable {
                let sub = "\(s.volumeName) · \(formatBytes(Double(s.freeBytes))) free / \(formatBytes(Double(s.totalBytes)))"
                actions.append(.copy(label: "Copy Disk", text: sub))
                return ("Storage", sub, actions)
            }
            return ("Storage", nil, actions)
        }
        if id.contains("power") {
            if let p = frame.snapshot.power {
                let batt = p.batteryFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? p.source.label
                let sub = "\(batt) · Thermal \(p.thermalLevel.label)" + (p.systemWatts.map { " · \(formatWatts($0))" } ?? "")
                actions.append(.copy(label: "Copy Power", text: sub))
                return ("Power", sub, actions)
            }
            return ("Power", nil, actions)
        }
        if id.contains("sentinel") {
            let sub = "Sentinel \(frame.sentinelStateLabel) · \(frame.activeRunaways.count) flagged"
            actions.append(.copy(label: "Copy status", text: sub))
            return ("Sentinel", sub, actions)
        }
        if id.contains("devpulse") || id.contains("build") {
            let jobs = frame.snapshot.devPulse?.totalBuildJobs ?? 0
            let sub = "Build pulse \(frame.devBuildStateLabel) · \(jobs) active job(s)"
            actions.append(.copy(label: "Copy status", text: sub))
            return ("Dev Pulse", sub, actions)
        }
        let title = panel.id.replacingOccurrences(of: "-", with: " ").uppercased()
        if actions.isEmpty {
            actions.append(.copy(label: "Copy panel", text: title))
        }
        return (title, nil, actions)
    }
}

// MARK: - Peek Rewind Cursor over EventJournal (Stable by JournalEvent.id)

public enum PeekRewindCursor: Equatable, Sendable {
    case live
    /// Stable identifier (`JournalEvent.id`) so coalescing or ring eviction never silently
    /// switches the inspected bookmark under the user.
    case event(id: UInt64)
    /// The menu captured this detail before the target disappeared or the journal wrapped.
    case snapshot(JournalEvent)

    public var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    /// Reconciles the cursor against the latest `EventJournal.events`.
    /// Returns the same `.event(id:)` when still present; if evicted (e.g. ring wrap or clear),
    /// falls back cleanly to `.live` so the user is never silently shown a different event.
    public func reconciled(with events: [JournalEvent]) -> PeekRewindCursor {
        switch self {
        case .live, .snapshot:
            return self
        case .event(let id):
            return events.contains(where: { $0.id == id }) ? self : .live
        }
    }

    /// `[` key: steps backward in time (from `.live` into the most recent event, then older).
    public func stepBackward(in events: [JournalEvent]) -> PeekRewindCursor {
        guard !events.isEmpty else { return .live }
        switch self {
        case .live, .snapshot:
            return .event(id: events[events.count - 1].id)
        case .event(let id):
            guard let idx = events.firstIndex(where: { $0.id == id }) else {
                return .event(id: events[events.count - 1].id)
            }
            let prev = max(0, idx - 1)
            return .event(id: events[prev].id)
        }
    }

    /// `]` key: steps forward in time (toward newer events, returning to `.live` past the newest).
    public func stepForward(in events: [JournalEvent]) -> PeekRewindCursor {
        guard !events.isEmpty else { return .live }
        switch self {
        case .live, .snapshot:
            return .live
        case .event(let id):
            guard let idx = events.firstIndex(where: { $0.id == id }) else {
                return .live
            }
            let next = idx + 1
            return next >= events.count ? .live : .event(id: events[next].id)
        }
    }

    public func selectedEvent(in events: [JournalEvent]) -> JournalEvent? {
        if case .snapshot(let event) = self { return event }
        guard case .event(let id) = self else { return nil }
        return events.first(where: { $0.id == id })
    }

    /// Returns `(1-based display index, total count)` for the selected event, if present.
    public func selectedPosition(in events: [JournalEvent]) -> (position: Int, total: Int)? {
        guard case .event(let id) = self,
              let idx = events.firstIndex(where: { $0.id == id }) else { return nil }
        return (idx + 1, events.count)
    }
}
