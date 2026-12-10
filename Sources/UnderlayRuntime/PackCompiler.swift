import CoreFoundation
import Foundation

public enum PackCompiler {
    public static let maxFileBytes = 256 * 1024
    public static let maxNestingDepth = 12
    public static let maxAggregateExpandedLayers = 3_000
    public static let maxAggregatePlotTexels = 2_400_000
    public static let maxAggregateShapeAreaPx = 8_000_000
    public static let maxAggregateRasterBytes = 48 * 1024 * 1024

    public static let maxTextPixels = 64_000.0
    public static let maxHeroTextPixels = 128_000.0
    public static let maxTablePixels = 220_000.0

    private static func quantizedScale(rawPx: Double, maxPixels: Double, backingScale: Double) -> Double {
        guard rawPx > maxPixels else { return backingScale }
        let ideal = backingScale * sqrt(maxPixels / rawPx)
        // Quantize to 0.125x steps so GlyphAtlasCache reuses atlases across columns instead of churning on 4K displays.
        return min(backingScale, max(0.5, floor(ideal * 8.0) / 8.0))
    }

    public static func textSurfaceMetrics(
        widthPt: Double, heightPt: Double, fontSize: Double, backingScale: Double
    ) -> (ptWidth: Double, ptHeight: Double, pixelWidth: Int, pixelHeight: Int, scale: Double) {
        let ptW = max(1.0, fontSize >= 22 ? min(widthPt, 640.0) : widthPt)
        let ptH = min(max(fontSize * 1.4, 18.0), max(1.0, heightPt))
        let cap = fontSize >= 22 ? maxHeroTextPixels : maxTextPixels
        let rawPx = max(1.0, ptW * ptH * backingScale * backingScale)
        let tScale = quantizedScale(rawPx: rawPx, maxPixels: cap, backingScale: backingScale)
        let pw = max(1, Int(ceil(ptW * tScale)))
        let ph = max(1, Int(ceil(ptH * tScale)))
        return (ptW, ptH, pw, ph, tScale)
    }

    public static func tableSurfaceMetrics(
        widthPt: Double, heightPt: Double, rows: Int, fontSize: Double, backingScale: Double
    ) -> (ptWidth: Double, ptHeight: Double, pixelWidth: Int, pixelHeight: Int, scale: Double) {
        let ptW = max(1.0, widthPt)
        let ptH = min(max(1.0, heightPt), Double(rows + 1) * max(fontSize * 1.55, 16.0) + 22.0)
        // Span full panel width flush to the right edge while bounding raster memory on wide/4K displays.
        let rawPx = max(1.0, ptW * ptH * backingScale * backingScale)
        let tScale = quantizedScale(rawPx: rawPx, maxPixels: maxTablePixels, backingScale: backingScale)
        let pw = max(1, Int(ceil(ptW * tScale)))
        let ph = max(1, Int(ceil(ptH * tScale)))
        return (ptW, ptH, pw, ph, tScale)
    }

    public static func aggregateResources(_ plans: [ResolvedDisplayPlan]) -> ResourceEstimate {
        plans.reduce(ResourceEstimate()) { $0.adding($1.resources) }
    }

    public static func exceedsAggregateBudget(_ total: ResourceEstimate) -> Bool {
        total.expandedLayers > maxAggregateExpandedLayers
            || total.plotTexels > maxAggregatePlotTexels
            || total.shapeAreaPx > maxAggregateShapeAreaPx
            || total.ownedRasterBytes > maxAggregateRasterBytes
    }
    public static let standardDisplayFixtures = [
        DisplayFixture(name: "laptop", size: PackSize(width: 1728, height: 1025), backingScale: 2),
        DisplayFixture(name: "4k", size: PackSize(width: 3840, height: 2160), backingScale: 2),
        DisplayFixture(name: "ultrawide", size: PackSize(width: 3440, height: 1440), backingScale: 1),
        DisplayFixture(name: "portrait", size: PackSize(width: 1440, height: 2560), backingScale: 2),
    ]

    public static func loadPackFile(at url: URL, withinRoot root: URL? = nil) throws -> Data {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let root {
            let base = root.resolvingSymlinksInPath().standardizedFileURL.path
            guard path.hasPrefix(base == "/" ? "/" : base + "/") else {
                throw PackValidationError("Pack file escapes allowed root directory")
            }
        }
        let resolved = URL(fileURLWithPath: path)
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maxFileBytes else {
            throw PackValidationError("Pack must be a regular file of at most \(maxFileBytes) bytes")
        }
        let data = try Data(contentsOf: resolved)
        guard data.count <= maxFileBytes else { throw PackValidationError("Pack exceeds file size limit") }
        return data
    }

    public static func compile(
        data: Data,
        theme: PackTheme? = nil,
        overrideExistingTokens: Bool = true
    ) -> Result<CompiledPack, PackValidationError> {
        do { return .success(try parse(data, theme: theme, overrideExistingTokens: overrideExistingTokens)) }
        catch let e as PackValidationError { return .failure(e) }
        catch { return .failure(PackValidationError(error.localizedDescription)) }
    }

    public static func compileTarget(_ target: String, theme: PackTheme? = nil) throws -> CompiledPack {
        let effectiveTheme = theme ?? .default
        if target.hasPrefix("builtin:") {
            guard let source = BuiltInPacks.source(id: String(target.dropFirst(8))) else {
                throw PackValidationError("Unknown built-in pack")
            }
            return try compile(data: Data(source.json5.utf8), theme: effectiveTheme, overrideExistingTokens: true).get()
        }
        let url = URL(fileURLWithPath: target).standardizedFileURL
        let data = try loadPackFile(at: url)
        return try compile(data: data, theme: effectiveTheme, overrideExistingTokens: false).get()
    }

    private static func parse(_ data: Data, theme: PackTheme?, overrideExistingTokens: Bool) throws -> CompiledPack {
        guard data.count <= maxFileBytes else { throw PackValidationError("Pack exceeds file size limit") }
        let raw = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])

        func checkDepth(_ x: Any, _ n: Int) throws {
            guard n <= maxNestingDepth else { throw PackValidationError("Maximum nesting depth (\(maxNestingDepth)) exceeded") }
            if let d = x as? [String: Any] { for v in d.values { try checkDepth(v, n + 1) } }
            else if let a = x as? [Any] { for v in a { try checkDepth(v, n + 1) } }
        }
        try checkDepth(raw, 0)

        func object(_ x: Any?, _ path: String, _ keys: [String]) throws -> [String: Any] {
            guard let d = x as? [String: Any] else { throw PackValidationError("\(path.isEmpty ? "root" : path) must be an object") }
            for key in d.keys.sorted() where !keys.contains(key) {
                throw PackValidationError("Unknown key \(path.isEmpty ? key : path + "." + key)" + suggestion(key, keys))
            }
            return d
        }
        func number(_ x: Any?, _ path: String, default fallback: Double? = nil) throws -> Double {
            guard let x else {
                if let fallback { return fallback }
                throw PackValidationError("\(path) is required")
            }
            guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                throw PackValidationError("\(path) must be a finite number")
            }
            return n.doubleValue
        }
        func integer(_ x: Any?, _ path: String, default fallback: Int) throws -> Int {
            let n = try number(x, path, default: Double(fallback))
            guard n.rounded() == n, abs(n) <= 1_000_000 else { throw PackValidationError("\(path) must be an integer") }
            return Int(n)
        }
        func bool(_ x: Any?, _ path: String, default fallback: Bool) throws -> Bool {
            guard let x else { return fallback }
            guard let n = x as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                throw PackValidationError("\(path) must be a boolean")
            }
            return n.boolValue
        }
        func string(_ x: Any?, _ path: String) throws -> String {
            guard let s = x as? String else { throw PackValidationError("\(path) must be a string") }
            return s
        }
        func enumValue<T: RawRepresentable>(_ x: Any?, _ path: String, _ type: T.Type, default fallback: T? = nil) throws -> T where T.RawValue == String {
            if x == nil, let fallback { return fallback }
            let s = try string(x, path)
            guard let v = T(rawValue: s) else { throw PackValidationError("Invalid \(path): '\(s)'") }
            return v
        }
        func parseTrack(_ x: Any?, _ path: String, default fallback: TrackSpec? = nil) throws -> TrackSpec {
            if x == nil, let fallback { return fallback }
            if let s = x as? String {
                for suffix in ["fr", "pt"] where s.hasSuffix(suffix) {
                    if let n = Double(s.dropLast(suffix.count)), n.isFinite, n > 0, n <= 1_000_000 {
                        return suffix == "fr" ? .fr(n) : .pt(n)
                    }
                }
                throw PackValidationError("Invalid track '\(s)' at \(path)")
            }
            let n = try number(x, path)
            guard n > 0, n <= 1_000_000 else { throw PackValidationError("Track must be in (0, 1000000] at \(path)") }
            return .pt(n)
        }

        let root = try object(raw, "", ["schemaVersion", "id", "name", "description", "tokens", "panels", "layouts", "rules"])
        guard try integer(root["schemaVersion"], "schemaVersion", default: 0) == 1 else {
            throw PackValidationError("schemaVersion must be 1")
        }
        let id = try string(root["id"], "id"), name = try string(root["name"], "name")
        guard (1...48).contains(id.count),
              id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PackValidationError("Invalid pack id or name")
        }

        guard root["tokens"] == nil || root["tokens"] is [String: Any] else {
            throw PackValidationError("tokens must be an object")
        }
        var rawTokens = root["tokens"] as? [String: Any] ?? [:]
        guard rawTokens.count <= 64 else { throw PackValidationError("Too many tokens (max 64)") }
        if let theme {
            for (k, v) in theme.tokens where overrideExistingTokens || rawTokens[k] == nil {
                rawTokens[k] = v
            }
        }
        func color(_ x: Any?, _ path: String, default fallback: String) throws -> RGBA8 {
            var s = try string(x ?? fallback, path)
            if s.hasPrefix("$") {
                let tokenKey = String(s.dropFirst())
                guard let resolved = rawTokens[tokenKey] as? String else {
                    throw PackValidationError("Unknown token '\(s)' at \(path)" + suggestion(tokenKey, Array(rawTokens.keys)))
                }
                s = resolved
            }
            guard let c = RGBA8(hex: s) else { throw PackValidationError("Invalid hex color '\(s)' at \(path)") }
            return c
        }
        var resolvedTokens: [String: RGBA8] = [:]
        for (k, v) in rawTokens { resolvedTokens[k] = try color(v, "tokens.\(k)", default: "#ffffff") }

        guard let panelObjects = root["panels"] as? [String: Any], !panelObjects.isEmpty, panelObjects.count <= 24 else {
            throw PackValidationError("panels must contain 1..24 panels")
        }
        var panels: [String: CompiledPanel] = [:]
        var groups: MetricGroup = []
        var widgetCount = 0

        for key in panelObjects.keys.sorted() {
            let p = "panels.\(key)"
            let d = try object(panelObjects[key], p, [
                "title", "module", "rows", "compact", "ink", "muted", "secondaryAccent", "collapseWhenUnavailable",
                "chrome", "scrim", "border", "accent", "cornerRadius", "inset", "gap", "stack", "widgets",
            ])

            let panelModule = try d["module"].map { try enumValue($0, p + ".module", PanelModule.self) }
            if panelModule == nil {
                for moduleOnlyKey in ["rows", "compact", "ink", "muted", "secondaryAccent"] where d[moduleOnlyKey] != nil {
                    throw PackValidationError("\(p).\(moduleOnlyKey) is only valid when 'module' is specified")
                }
            } else if d["widgets"] != nil {
                throw PackValidationError("\(p) cannot specify both 'module' and 'widgets'")
            }

            var collapseMetric: MetricID? = nil
            if let rawCollapse = d["collapseWhenUnavailable"] {
                let mStr = try string(rawCollapse, p + ".collapseWhenUnavailable")
                guard let m = MetricID(rawValue: mStr), m.kind == .state, m.validStates?.contains("unavailable") == true else {
                    throw PackValidationError("Invalid \(p).collapseWhenUnavailable: '\(mStr)' must be a state metric supporting 'unavailable'")
                }
                collapseMetric = m
                groups.formUnion(m.group)
            }

            let defaultAccentHex: String
            if let panelModule {
                let c = PanelModuleLibrary.defaultAccentFallback(for: panelModule, paletteTokens: resolvedTokens)
                defaultAccentHex = String(format: "#%02x%02x%02x%02x", c.r, c.g, c.b, c.a)
            } else {
                defaultAccentHex = "#7fe173"
            }
            let panelAccent = try color(d["accent"], p + ".accent", default: defaultAccentHex)

            let modCompact = panelModule != nil ? (try bool(d["compact"], p + ".compact", default: false)) : false
            var widgets: [CompiledWidget] = []
            if let panelModule {
                let modRows: Int?
                if let rawRows = d["rows"] {
                    let r = try integer(rawRows, p + ".rows", default: 6)
                    guard r > 0, r <= 40 else { throw PackValidationError("\(p).rows must be in 1..40") }
                    modRows = r
                } else {
                    modRows = nil
                }
                func tokenOrHex(_ keys: [String], _ hex: String) -> RGBA8 {
                    for k in keys { if let c = resolvedTokens[k] { return c } }
                    return RGBA8(hex: hex)!
                }
                let modInk = d["ink"] != nil
                    ? try color(d["ink"], p + ".ink", default: "#f2f4f8ff")
                    : tokenOrHex(["ink"], "#f2f4f8ff")
                let modMuted = d["muted"] != nil
                    ? try color(d["muted"], p + ".muted", default: "#9aa4b5ff")
                    : tokenOrHex(["muted"], "#9aa4b5ff")
                let modSecondary = d["secondaryAccent"] != nil
                    ? try color(d["secondaryAccent"], p + ".secondaryAccent", default: "#f59e0bff")
                    : nil
                let palette = PanelModulePalette(
                    accent: panelAccent,
                    secondaryAccent: modSecondary,
                    ink: modInk,
                    muted: modMuted,
                    ok: tokenOrHex(["ok", "green"], "#4ade80ff"),
                    warn: tokenOrHex(["warn", "amber"], "#f59e0bff"),
                    crit: tokenOrHex(["crit", "coral"], "#fb7185ff"),
                    sky: tokenOrHex(["sky", "cyan"], "#38bdf8ff"),
                    violet: tokenOrHex(["violet"], "#a78bfaff")
                )
                widgets = try PanelModuleLibrary.expand(module: panelModule, rows: modRows, compact: modCompact, palette: palette)
                widgetCount += widgets.count
                for w in widgets {
                    for m in w.bind { groups.formUnion(m.group) }
                    if let tmpl = w.template {
                        for seg in tmpl.segments { if case .value(let m, _) = seg { groups.formUnion(m.group) } }
                    }
                }
            } else {
                guard let list = d["widgets"] as? [Any] else { throw PackValidationError("\(p).widgets must be an array") }
                widgetCount += list.count
                for (i, rawWidget) in list.enumerated() {
                let path = "\(p).widgets[\(i)]"
                let w = try object(rawWidget, path, ["kind", "role", "bind", "text", "color", "secondaryColor", "fontSize", "align", "style", "columns", "rows", "size", "aspect", "prefix", "sweep", "lineWidth", "dash", "radiusScale"])
                let kind = try enumValue(w["kind"], path + ".kind", WidgetKind.self)
                let role = try enumValue(w["role"], path + ".role", WidgetRole.self, default: .standard)
                if role == .header && kind != .text {
                    throw PackValidationError("Widget role 'header' is only valid on 'text' widgets at \(path).role")
                }
                let style = try w["style"].map { try enumValue($0, path + ".style", PlotStyle.self) }
                var bindings: [MetricID] = []
                let bindStrings: [String]
                if let s = w["bind"] as? String { bindStrings = [s] }
                else if let a = w["bind"] as? [String] { bindStrings = a }
                else if w["bind"] == nil { bindStrings = [] }
                else { throw PackValidationError("Invalid \(path).bind") }
                for s in bindStrings {
                    guard let m = MetricID(rawValue: s) else {
                        throw PackValidationError("Unknown metric '\(s)' at \(path).bind" + suggestion(s, MetricID.allCases.map(\.rawValue)))
                    }
                    bindings.append(m); groups.formUnion(m.group)
                }
                let allowed: [MetricKind]
                switch kind {
                case .dotPlot, .trace: allowed = [.series]
                case .segments: allowed = [.scalar, .vector]
                case .matrix: allowed = [.vector]
                case .arc: allowed = [.scalar]
                case .table, .atlas: allowed = [.table]
                case .hazard: allowed = [.state]
                case .text: allowed = []
                }
                let countOK = (kind == .text) ? bindings.isEmpty
                    : (kind == .hazard) ? bindings.count <= 1
                    : (bindings.count == 1 || ((kind == .dotPlot || kind == .trace) && style == .mirror && bindings.count == 2))
                guard countOK, bindings.allSatisfy({ allowed.contains($0.kind) }) else {
                    throw PackValidationError("Metric kind mismatch at \(path).bind")
                }
                if kind == .atlas && bindings != [.netEgressFlows] {
                    throw PackValidationError("Atlas widget at \(path).bind only supports 'net.egressFlows'")
                }
                if kind == .hazard, let b = bindings.first,
                   ![MetricID.memoryPressure, .procSentinelState, .powerThermalState, .diskHeadroomState, .aiQuotaState, .netLinkState, .procAgentState, .devBuildState, .netListenerState, .netEgressState].contains(b) {
                    throw PackValidationError("Hazard widget at \(path).bind only supports 'memory.pressure', 'proc.sentinelState', 'power.thermalState', 'disk.headroomState', 'ai.quotaState', 'net.linkState', 'proc.agentState', 'dev.buildState', 'net.listenerState', or 'net.egressState'")
                }
                if (kind == .dotPlot || kind == .trace) && bindings.count == 2 {
                    guard let u0 = bindings[0].seriesUnit, let u1 = bindings[1].seriesUnit,
                          u0 == u1, u0 != .signedWatts else {
                        throw PackValidationError("Two-series mirror plot at \(path).bind requires two unsigned series with matching units")
                    }
                }
                let template = kind == .text ? try TextTemplate(string(w["text"], path + ".text")) : nil
                if let template {
                    for seg in template.segments {
                        if case .value(let m, _) = seg { groups.formUnion(m.group) }
                    }
                }
                let defaultCols = (kind == .dotPlot || kind == .trace) ? 128 : (kind == .segments ? 20 : 12)
                let defaultRows = (kind == .dotPlot || kind == .trace) ? 32 : (kind == .table ? 8 : 1)
                let columns: Int
                var tableColumns: [TableColumnSpec]? = nil
                if kind == .table {
                    if let rawCols = w["columns"] {
                        if let arr = rawCols as? [Any] {
                            columns = defaultCols
                            guard !arr.isEmpty, arr.count <= 8 else {
                                throw PackValidationError("\(path).columns must be an array of 1..8 column objects for table widgets")
                            }
                            guard let collection = bindings.first?.collectionID else {
                                throw PackValidationError("Table widget at \(path) must bind to a table collection")
                            }
                            let supported = collection.supportedFields
                            var parsedCols: [TableColumnSpec] = []
                            for (ci, rawCol) in arr.enumerated() {
                                let cp = "\(path).columns[\(ci)]"
                                let c = try object(rawCol, cp, ["field", "label", "kind", "align", "width"])
                                let fieldName = try string(c["field"], cp + ".field")
                                guard let field = TableField(rawValue: fieldName) else {
                                    throw PackValidationError("Unknown table field '\(fieldName)' at \(cp).field" + suggestion(fieldName, TableField.allCases.map(\.rawValue)))
                                }
                                guard supported.contains(field) else {
                                    throw PackValidationError("Field '\(fieldName)' is not valid for '\(collection.rawValue)' at \(cp).field" + suggestion(fieldName, supported.map(\.rawValue)))
                                }
                                let label: String?
                                if let rawLabel = c["label"] {
                                    let s = try string(rawLabel, cp + ".label")
                                    guard !s.isEmpty, s.count <= 24 else {
                                        throw PackValidationError("Invalid table column label at \(cp).label (1..24 chars)")
                                    }
                                    label = s
                                } else {
                                    label = nil
                                }
                                let colKind = try c["kind"].map { try enumValue($0, cp + ".kind", TableColumnKind.self) }
                                if (colKind ?? field.defaultKind) == .meter && !field.supportsMeter {
                                    throw PackValidationError("Table column kind 'meter' is not supported for field '\(fieldName)' at \(cp).kind")
                                }
                                let colAlign = try c["align"].map { try enumValue($0, cp + ".align", TextAlign.self) }
                                let colWidth = try c["width"].map { try parseTrack($0, cp + ".width") }
                                parsedCols.append(TableColumnSpec(field: field, label: label, kind: colKind, align: colAlign, width: colWidth))
                            }
                            tableColumns = parsedCols
                        } else {
                            // Preserve schemaVersion 1 compatibility for legacy integer columns on table widgets.
                            columns = try integer(rawCols, path + ".columns", default: defaultCols)
                        }
                    } else {
                        columns = defaultCols
                    }
                } else {
                    columns = try integer(w["columns"], path + ".columns", default: defaultCols)
                }
                let rows = try integer(w["rows"], path + ".rows", default: defaultRows)
                guard columns > 0, rows > 0, columns <= 512, rows <= 128,
                      (kind != .table || rows <= 40),
                      (kind != .segments || columns * rows <= 256),
                      (kind != .matrix || columns * rows <= 256) else {
                    throw PackValidationError("Widget dimensions exceed limits at \(path)")
                }
                let aspect = try w["aspect"].map { try number($0, path + ".aspect") }
                if let a = aspect, a <= 0 { throw PackValidationError("Invalid aspect at \(path)") }
                var sweep: ArcSweep? = nil
                if let sw = w["sweep"] {
                    guard let arr = sw as? [Any], arr.count == 2 else { throw PackValidationError("\(path).sweep must be [startDeg, endDeg]") }
                    sweep = ArcSweep(startDeg: try number(arr[0], path + ".sweep[0]"), endDeg: try number(arr[1], path + ".sweep[1]"))
                }
                var dash: [Double]? = nil
                if let rawDash = w["dash"] {
                    guard let arr = rawDash as? [Any], !arr.isEmpty, arr.count <= 8 else { throw PackValidationError("Invalid \(path).dash") }
                    let vals = try arr.enumerated().map { try number($0.element, "\(path).dash[\($0.offset)]") }
                    guard vals.allSatisfy({ $0 > 0 }) else { throw PackValidationError("Dash lengths must be positive at \(path)") }
                    dash = vals
                }
                let wColor = w["color"] != nil ? try color(w["color"], path + ".color", default: "#ffffff") : (kind == .text ? RGBA8(r: 235, g: 238, b: 244) : panelAccent)
                let secondary = w["secondaryColor"] != nil ? try color(w["secondaryColor"], path + ".secondaryColor", default: "#ffffff") : nil
                let radiusScale = try number(w["radiusScale"], path + ".radiusScale", default: 0.9)
                guard radiusScale > 0.1, radiusScale <= 1.0 else { throw PackValidationError("radiusScale must be in (0.1, 1.0] at \(path)") }
                let lineWidth = try number(w["lineWidth"], path + ".lineWidth", default: 5)
                guard lineWidth > 0, lineWidth <= 32 else { throw PackValidationError("lineWidth must be in (0, 32] at \(path)") }
                let defaultSize: TrackSpec = kind == .text ? .pt(22) : .fr(1)
                widgets.append(CompiledWidget(
                    kind: kind, role: role, bind: bindings, template: template,
                    color: wColor, secondaryColor: secondary,
                    fontSize: try number(w["fontSize"], path + ".fontSize", default: 12),
                    align: try enumValue(w["align"], path + ".align", TextAlign.self, default: .leading),
                    style: style, columns: columns, tableColumns: tableColumns, rows: rows,
                    size: try parseTrack(w["size"], path + ".size", default: defaultSize),
                    aspect: aspect,
                    prefix: try w["prefix"].map { try string($0, path + ".prefix") },
                    sweep: sweep, lineWidth: lineWidth, dash: dash, radiusScale: radiusScale
                ))
            }
            }
            let inset = try number(d["inset"], p + ".inset", default: panelModule != nil ? 12 : 10)
            let gap = try number(d["gap"], p + ".gap", default: 6)
            let defaultRadius = theme?.cornerRadius ?? (panelModule != nil ? 6 : 5)
            let radius = try number(d["cornerRadius"], p + ".cornerRadius", default: defaultRadius)
            guard inset >= 0, gap >= 0, radius >= 0 else { throw PackValidationError("Negative geometry in \(p)") }
            let defaultScrim = (panelModule != nil && resolvedTokens["bg"] != nil) ? "$bg" : "#0e1014b8"
            let defaultBorder = (panelModule != nil && resolvedTokens["hairline"] != nil) ? "$hairline" : "#ffffff33"
            let defaultChrome = theme?.chrome ?? .box
            let defaultStack: StackAxis = panelModule.map { PanelModuleLibrary.defaultStack(for: $0, compact: modCompact) } ?? .v
            let resolvedTitle: String?
            if let rawTitle = d["title"] {
                resolvedTitle = try string(rawTitle, p + ".title")
            } else {
                resolvedTitle = panelModule.map { PanelModuleLibrary.defaultTitle(for: $0) }
            }
            panels[key] = CompiledPanel(
                id: key,
                title: resolvedTitle,
                chrome: try enumValue(d["chrome"], p + ".chrome", ChromeStyle.self, default: defaultChrome),
                hasExplicitChrome: d["chrome"] != nil,
                scrim: try color(d["scrim"], p + ".scrim", default: defaultScrim),
                border: try color(d["border"], p + ".border", default: defaultBorder),
                accent: panelAccent,
                cornerRadius: radius, inset: inset, gap: gap,
                stack: try enumValue(d["stack"], p + ".stack", StackAxis.self, default: defaultStack),
                widgets: widgets,
                collapseWhenUnavailable: collapseMetric
            )
        }
        guard widgetCount <= 64 else { throw PackValidationError("Too many widgets (max 64)") }

        func length(_ x: Any?, _ path: String) throws -> LengthSpec {
            if let s = x as? String {
                for (suffix, kind) in [("%", 0), ("vmin", 1), ("pt", 2)] where s.hasSuffix(suffix) {
                    if let n = Double(s.dropLast(suffix.count)), n.isFinite, n >= 0 {
                        return kind == 0 ? .percent(n) : kind == 1 ? .vmin(n) : .pt(n)
                    }
                }
                throw PackValidationError("Invalid length '\(s)' at \(path)")
            }
            let n = try number(x, path)
            guard n >= 0 else { throw PackValidationError("Negative length at \(path)") }
            return .pt(n)
        }

        guard let layoutObjects = root["layouts"] as? [String: Any] else { throw PackValidationError("layouts must be an object") }
        let validLayoutKeys = ["full", "compact", "full@portrait", "compact@portrait", "full@wide", "compact@wide"]
        var layouts: [String: CompiledLayout] = [:]
        for key in layoutObjects.keys.sorted() {
            guard validLayoutKeys.contains(key) else {
                throw PackValidationError("Unknown layout '\(key)'" + suggestion(key, validLayoutKeys))
            }
            let path = "layouts.\(key)"
            let l = try object(layoutObjects[key], path, ["regions", "maxAspect", "portrait"])
            guard let regionObjects = l["regions"] as? [Any], !regionObjects.isEmpty, regionObjects.count <= 8 else {
                throw PackValidationError("Invalid \(path).regions (must be 1..8)")
            }
            var regions: [CompiledRegion] = []
            for (i, rawRegion) in regionObjects.enumerated() {
                let p = "\(path).regions[\(i)]"
                let r = try object(rawRegion, p, ["anchor", "inset", "gap", "width", "height", "cols", "rows", "cells", "areas"])
                if r["areas"] != nil && r["cells"] != nil {
                    throw PackValidationError("Region at \(p) cannot specify both 'areas' and 'cells'")
                }
                if r["areas"] == nil && r["cells"] == nil {
                    throw PackValidationError("Region at \(p) must specify either 'cells' or 'areas'")
                }

                let cols: [TrackSpec]
                let rows: [TrackSpec]
                var cells: [CompiledCell] = []

                if let rawAreas = r["areas"] {
                    guard let areaLines = rawAreas as? [Any], !areaLines.isEmpty, areaLines.count <= 64 else {
                        throw PackValidationError("Invalid \(p).areas (must be 1..64 row strings)")
                    }
                    var grid: [[String]] = []
                    grid.reserveCapacity(areaLines.count)
                    var expectedColCount: Int? = nil
                    for (rowIdx, rawLine) in areaLines.enumerated() {
                        let line = try string(rawLine, "\(p).areas[\(rowIdx)]")
                        let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                        guard !tokens.isEmpty, tokens.count <= 64 else {
                            throw PackValidationError("Invalid \(p).areas[\(rowIdx)] (must contain 1..64 tokens)")
                        }
                        if let expected = expectedColCount {
                            guard tokens.count == expected else {
                                throw PackValidationError("Inconsistent column count at \(p).areas[\(rowIdx)] (expected \(expected), got \(tokens.count))")
                            }
                        } else {
                            expectedColCount = tokens.count
                        }
                        grid.append(tokens)
                    }
                    let areaRowCount = grid.count
                    let areaColCount = expectedColCount ?? 0

                    if let rawCols = r["cols"] {
                        guard let arr = rawCols as? [Any], arr.count == areaColCount else {
                            throw PackValidationError("\(p).cols length must match \(p).areas column count (\(areaColCount))")
                        }
                        cols = try arr.enumerated().map { try parseTrack($0.element, "\(p).cols[\($0.offset)]") }
                    } else {
                        cols = Array(repeating: .fr(1), count: areaColCount)
                    }
                    if let rawRows = r["rows"] {
                        guard let arr = rawRows as? [Any], arr.count == areaRowCount else {
                            throw PackValidationError("\(p).rows length must match \(p).areas row count (\(areaRowCount))")
                        }
                        rows = try arr.enumerated().map { try parseTrack($0.element, "\(p).rows[\($0.offset)]") }
                    } else {
                        rows = Array(repeating: .fr(1), count: areaRowCount)
                    }

                    struct AreaBox {
                        var minCol: Int
                        var maxCol: Int
                        var minRow: Int
                        var maxRow: Int
                        var count: Int
                    }
                    var boxes: [String: AreaBox] = [:]
                    for y in 0..<areaRowCount {
                        for x in 0..<areaColCount {
                            let tok = grid[y][x]
                            if tok.allSatisfy({ $0 == "." }) { continue }
                            guard panels[tok] != nil else {
                                throw PackValidationError("Unknown panel '\(tok)' at \(p).areas[\(y)]" + suggestion(tok, Array(panels.keys)))
                            }
                            if var existing = boxes[tok] {
                                existing.minCol = min(existing.minCol, x)
                                existing.maxCol = max(existing.maxCol, x)
                                existing.minRow = min(existing.minRow, y)
                                existing.maxRow = max(existing.maxRow, y)
                                existing.count += 1
                                boxes[tok] = existing
                            } else {
                                boxes[tok] = AreaBox(minCol: x, maxCol: x, minRow: y, maxRow: y, count: 1)
                            }
                        }
                    }

                    var parsedCells: [CompiledCell] = []
                    for (panelID, box) in boxes {
                        let spanW = box.maxCol - box.minCol + 1
                        let spanH = box.maxRow - box.minRow + 1
                        guard spanW * spanH == box.count else {
                            throw PackValidationError("Area '\(panelID)' at \(p).areas must form a single rectangle")
                        }
                        for y in box.minRow...box.maxRow {
                            for x in box.minCol...box.maxCol {
                                guard grid[y][x] == panelID else {
                                    throw PackValidationError("Area '\(panelID)' at \(p).areas must form a single rectangle")
                                }
                            }
                        }
                        parsedCells.append(CompiledCell(panel: panelID, col: box.minCol, row: box.minRow, colSpan: spanW, rowSpan: spanH))
                    }
                    cells = parsedCells.sorted { a, b in
                        if a.row != b.row { return a.row < b.row }
                        if a.col != b.col { return a.col < b.col }
                        return a.panel < b.panel
                    }
                } else {
                    guard let rawCols = r["cols"] as? [Any], !rawCols.isEmpty, rawCols.count <= 64,
                          let rawRows = r["rows"] as? [Any], !rawRows.isEmpty, rawRows.count <= 64 else {
                        throw PackValidationError("Invalid cols/rows tracks at \(p)")
                    }
                    cols = try rawCols.enumerated().map { try parseTrack($0.element, "\(p).cols[\($0.offset)]") }
                    rows = try rawRows.enumerated().map { try parseTrack($0.element, "\(p).rows[\($0.offset)]") }
                    guard let cellObjects = r["cells"] as? [Any] else { throw PackValidationError("Invalid \(p).cells") }
                    var occupied = Set<Int>()
                    for (j, rawCell) in cellObjects.enumerated() {
                        let cp = "\(p).cells[\(j)]"
                        let c = try object(rawCell, cp, ["panel", "cell"])
                        let panelID = try string(c["panel"], cp + ".panel")
                        guard panels[panelID] != nil else {
                            throw PackValidationError("Unknown panel '\(panelID)' at \(cp)" + suggestion(panelID, Array(panels.keys)))
                        }
                        guard let coords = c["cell"] as? [Any], coords.count == 4 else { throw PackValidationError("Invalid cell rect at \(cp)") }
                        let v = try coords.enumerated().map { try integer($0.element, "\(cp).cell[\($0.offset)]", default: -1) }
                        guard v[0] >= 0, v[1] >= 0, v[2] > 0, v[3] > 0, v[0] + v[2] <= cols.count, v[1] + v[3] <= rows.count else {
                            throw PackValidationError("Cell out of bounds at \(cp)")
                        }
                        for y in v[1]..<(v[1] + v[3]) {
                            for x in v[0]..<(v[0] + v[2]) {
                                guard occupied.insert(y * cols.count + x).inserted else {
                                    throw PackValidationError("Overlapping grid cell at \(cp)")
                                }
                            }
                        }
                        cells.append(CompiledCell(panel: panelID, col: v[0], row: v[1], colSpan: v[2], rowSpan: v[3]))
                    }
                }
                let inset = try number(r["inset"], p + ".inset", default: 12)
                let gap = try number(r["gap"], p + ".gap", default: 10)
                guard inset >= 0, gap >= 0 else { throw PackValidationError("Invalid inset/gap at \(p)") }
                regions.append(CompiledRegion(
                    anchor: try enumValue(r["anchor"], p + ".anchor", AnchorKind.self, default: .fill),
                    inset: inset, gap: gap,
                    width: try length(r["width"] ?? "100%", p + ".width"),
                    height: try length(r["height"] ?? "100%", p + ".height"),
                    cols: cols, rows: rows, cells: cells
                ))
            }
            let maxAspect = try l["maxAspect"].map { try number($0, path + ".maxAspect") }
            if let a = maxAspect, a <= 0 { throw PackValidationError("Invalid maxAspect at \(path)") }
            let portrait = try l["portrait"].map { try string($0, path + ".portrait") }
            if let portrait, portrait != "transpose" { throw PackValidationError("Invalid portrait mode at \(path)") }
            layouts[key] = CompiledLayout(regions: regions, maxAspect: maxAspect, portrait: portrait)
        }
        guard layouts["full"] != nil, layouts["compact"] != nil else {
            throw PackValidationError("Both 'full' and 'compact' layouts are required")
        }

        guard root["rules"] == nil || root["rules"] is [Any],
              let ruleObjects = (root["rules"] ?? []) as? [Any], ruleObjects.count <= 32 else {
            throw PackValidationError("rules must be an array of at most 32 rules")
        }
        var rules: [CompiledRule] = []
        for (i, rawRule) in ruleObjects.enumerated() {
            let path = "rules[\(i)]"
            let r = try object(rawRule, path, ["scope", "metric", "op", "value", "clearValue", "holdTicks", "set"])
            let scope = try r["scope"].map { try string($0, path + ".scope") }
            if let scope, panels[scope] == nil {
                throw PackValidationError("Unknown rule scope '\(scope)' at \(path)" + suggestion(scope, Array(panels.keys)))
            }
            let metricStr = try string(r["metric"], path + ".metric")
            guard let metric = MetricID(rawValue: metricStr), metric.kind == .scalar || metric.kind == .state else {
                throw PackValidationError("Invalid rule metric '\(metricStr)' at \(path)" + suggestion(metricStr, MetricID.allCases.map(\.rawValue)))
            }
            groups.formUnion(metric.group)
            let op = try enumValue(r["op"], path + ".op", RuleOp.self)
            var numericValue: Double? = nil, clearNumericValue: Double? = nil, stateValue: String? = nil
            if metric.kind == .state {
                guard op == .eq else { throw PackValidationError("State metric rule at \(path) must use op 'eq'") }
                guard r["clearValue"] == nil else { throw PackValidationError("State metric rule at \(path) does not accept clearValue") }
                let sv = try string(r["value"], path + ".value")
                let allowedStates = metric.validStates ?? []
                guard allowedStates.contains(sv.lowercased()) else {
                    throw PackValidationError("Invalid state '\(sv)' for '\(metric.rawValue)' at \(path).value" + suggestion(sv.lowercased(), allowedStates))
                }
                stateValue = sv
            } else {
                numericValue = try number(r["value"], path + ".value")
                clearNumericValue = try r["clearValue"].map { try number($0, path + ".clearValue") }
            }
            let hold = try integer(r["holdTicks"], path + ".holdTicks", default: clearNumericValue == nil ? 2 : 0)
            guard hold >= 0 else { throw PackValidationError("Invalid holdTicks at \(path)") }
            var override = RuleOverride()
            if let rawSet = r["set"] {
                let setObj = try object(rawSet, path + ".set", ["accent", "border", "scrim", "chrome"])
                if setObj["accent"] != nil { override.accent = try color(setObj["accent"], path + ".set.accent", default: "#ffffff") }
                if setObj["border"] != nil { override.border = try color(setObj["border"], path + ".set.border", default: "#ffffff") }
                if setObj["scrim"] != nil { override.scrim = try color(setObj["scrim"], path + ".set.scrim", default: "#000000b8") }
                if setObj["chrome"] != nil { override.chrome = try enumValue(setObj["chrome"], path + ".set.chrome", ChromeStyle.self) }
            }
            rules.append(CompiledRule(scope: scope, metric: metric, op: op, numericValue: numericValue, clearNumericValue: clearNumericValue, stateValue: stateValue, holdTicks: hold, set: override))
        }

        let resolvedThemeStyle = (theme ?? .default).style.withResolvedTokens(resolvedTokens)
        return CompiledPack(
            id: id, name: name,
            description: try string(root["description"] ?? "", "description"),
            panels: panels, layouts: layouts, rules: rules, requiredGroups: groups,
            themeStyle: resolvedThemeStyle
        )
    }

    public static func resolveLayout(
        pack: CompiledPack, mode: PackMode, displaySize: PackSize, visibleRect: PackRect, backingScale: Double,
        hiddenPanels: Set<String> = []
    ) throws -> ResolvedDisplayPlan {
        guard displaySize.width.isFinite, displaySize.height.isFinite,
              visibleRect.x.isFinite, visibleRect.y.isFinite, visibleRect.width.isFinite, visibleRect.height.isFinite,
              displaySize.width > 0, displaySize.height > 0, visibleRect.width > 0, visibleRect.height > 0,
              backingScale.isFinite, backingScale > 0, backingScale <= 8 else {
            throw PackValidationError("Invalid display geometry")
        }
        let portrait = visibleRect.height > visibleRect.width
        let suffix = portrait ? "@portrait" : (visibleRect.width / max(1, visibleRect.height) >= 2.2 ? "@wide" : "")
        let special = mode.rawValue + suffix
        let hasSpecial = !suffix.isEmpty && pack.layouts[special] != nil
        guard let layout = pack.layouts[hasSpecial ? special : mode.rawValue] else {
            throw PackValidationError("Missing layout for mode '\(mode.rawValue)'")
        }

        var stage = visibleRect
        if let maxAspect = layout.maxAspect, stage.width / stage.height > maxAspect {
            let w = stage.height * maxAspect
            stage.x += (stage.width - w) / 2
            stage.width = w
        }

        func dimension(_ spec: LengthSpec, _ total: Double) -> Double {
            switch spec {
            case .pt(let n): return n
            case .percent(let n): return total * n / 100
            case .vmin(let n): return min(stage.width, stage.height) * n / 100
            }
        }
        func trackSizes(_ tracks: [TrackSpec], available: Double, gap: Double) -> [Double] {
            let totalGap = gap * Double(max(0, tracks.count - 1))
            let usable = max(0, available - totalGap)
            var fixed = 0.0, fr = 0.0
            for t in tracks {
                switch t { case .pt(let n): fixed += n; case .fr(let n): fr += n }
            }
            if fixed > usable && fixed > 0 {
                let scaleDown = usable / fixed
                return tracks.map { if case .pt(let n) = $0 { return n * scaleDown } else { return 0 } }
            }
            let remaining = max(0, usable - fixed)
            return tracks.map {
                switch $0 {
                case .pt(let n): return n
                case .fr(let n): return fr > 0 ? remaining * n / fr : 0
                }
            }
        }

        var placed: [PlacedPanel] = []
        var resources = ResourceEstimate()
        var activeGroups: MetricGroup = []
        var placedPanelIDs = Set<String>()
        var collapsiblePanelIDs = Set<String>()
        var hasCollapsedPanels = false
        var warnings: [String] = []

        for region in layout.regions {
            let width = min(stage.width, dimension(region.width, stage.width))
            let height = min(stage.height, dimension(region.height, stage.height))
            let inset = region.inset
            guard width >= inset * 2, height >= inset * 2 else { throw PackValidationError("Region inset exceeds region bounds") }
            let rx: Double, ry: Double
            switch region.anchor {
            case .topLeft, .left, .bottomLeft: rx = stage.x
            case .topRight, .right, .bottomRight: rx = stage.x + stage.width - width
            default: rx = stage.x + (stage.width - width) / 2
            }
            switch region.anchor {
            case .topLeft, .top, .topRight: ry = stage.y
            case .bottomLeft, .bottom, .bottomRight: ry = stage.y + stage.height - height
            default: ry = stage.y + (stage.height - height) / 2
            }
            let rect = PackRect(x: rx + inset, y: ry + inset, width: width - 2 * inset, height: height - 2 * inset)
            let transpose = portrait && !hasSpecial && layout.portrait == "transpose"
            let rawColTracks = transpose ? region.rows : region.cols
            let rawRowTracks = transpose ? region.cols : region.rows

            struct TransposedCell {
                let panel: String
                let col, row, colSpan, rowSpan: Int
            }
            var visibleCells: [TransposedCell] = []
            var hiddenTransposedCells: [TransposedCell] = []
            for cell in region.cells {
                // Always include the collapse condition's capability group for every cell in the active layout,
                // whether currently visible or hidden, so Underlay polls the condition and transitions cleanly.
                if let panel = pack.panels[cell.panel], let m = panel.collapseWhenUnavailable {
                    activeGroups.formUnion(m.group)
                    collapsiblePanelIDs.insert(panel.id)
                }
                let transposed = TransposedCell(
                    panel: cell.panel,
                    col: transpose ? cell.row : cell.col,
                    row: transpose ? cell.col : cell.row,
                    colSpan: transpose ? cell.rowSpan : cell.colSpan,
                    rowSpan: transpose ? cell.colSpan : cell.rowSpan
                )
                if hiddenPanels.contains(cell.panel) {
                    hasCollapsedPanels = true
                    hiddenTransposedCells.append(transposed)
                    continue
                }
                visibleCells.append(transposed)
            }
            guard !visibleCells.isEmpty else { continue }

            // Compact out a row/column ONLY when hidden cells covered the entire row/column across the grid,
            // so intentional empty cells in other columns/rows are never collapsed.
            let hasHiddenInRegion = !hiddenTransposedCells.isEmpty
            let activeCols: [Int]
            let activeRows: [Int]
            if hasHiddenInRegion {
                var hiddenColCoverage = Array(repeating: Set<Int>(), count: rawColTracks.count)
                var hiddenRowCoverage = Array(repeating: Set<Int>(), count: rawRowTracks.count)
                for hc in hiddenTransposedCells {
                    for c in hc.col..<(hc.col + hc.colSpan) where c < rawColTracks.count {
                        for r in hc.row..<(hc.row + hc.rowSpan) where r < rawRowTracks.count {
                            hiddenColCoverage[c].insert(r)
                            hiddenRowCoverage[r].insert(c)
                        }
                    }
                }
                activeCols = (0..<rawColTracks.count).filter { hiddenColCoverage[$0].count < rawRowTracks.count }
                activeRows = (0..<rawRowTracks.count).filter { hiddenRowCoverage[$0].count < rawColTracks.count }
            } else {
                activeCols = Array(0..<rawColTracks.count)
                activeRows = Array(0..<rawRowTracks.count)
            }
            let colMap = Dictionary(uniqueKeysWithValues: activeCols.enumerated().map { ($1, $0) })
            let rowMap = Dictionary(uniqueKeysWithValues: activeRows.enumerated().map { ($1, $0) })
            let compCells = visibleCells.map { vc -> TransposedCell in
                let mappedCols = (vc.col..<(vc.col + vc.colSpan)).compactMap { colMap[$0] }
                let mappedRows = (vc.row..<(vc.row + vc.rowSpan)).compactMap { rowMap[$0] }
                let c0 = mappedCols.min() ?? 0
                let c1 = (mappedCols.max() ?? c0) + 1
                let r0 = mappedRows.min() ?? 0
                let r1 = (mappedRows.max() ?? r0) + 1
                return TransposedCell(panel: vc.panel, col: c0, row: r0, colSpan: c1 - c0, rowSpan: r1 - r0)
            }
            let cols = trackSizes(activeCols.map { rawColTracks[$0] }, available: rect.width, gap: region.gap)
            let rows = trackSizes(activeRows.map { rawRowTracks[$0] }, available: rect.height, gap: region.gap)

            // When a single-column panel is hidden while sibling columns keep that row alive,
            // smoothly redistribute vertical space ONLY in column segments where a hidden cell actually freed space.
            var cellFrames: [PackRect] = compCells.map { cell in
                let cx = rect.x + cols.prefix(cell.col).reduce(0, +) + region.gap * Double(cell.col)
                let cy = rect.y + rows.prefix(cell.row).reduce(0, +) + region.gap * Double(cell.row)
                let cw = cols[cell.col..<(cell.col + cell.colSpan)].reduce(0, +) + region.gap * Double(max(0, cell.colSpan - 1))
                let ch = rows[cell.row..<(cell.row + cell.rowSpan)].reduce(0, +) + region.gap * Double(max(0, cell.rowSpan - 1))
                return PackRect(x: cx, y: cy, width: cw, height: ch)
            }
            if hasHiddenInRegion {
                for c in 0..<cols.count {
                    let origC = activeCols[c]
                    var blockedRows = Set<Int>()
                    for cell in compCells where cell.col <= c && (cell.col + cell.colSpan) > c && cell.colSpan > 1 {
                        for r in cell.row..<(cell.row + cell.rowSpan) { blockedRows.insert(r) }
                    }
                    // Preserve intentional empty cells in the same column by treating rows covered by neither
                    // a visible cell nor a hidden cell as vertical redistribution barriers.
                    for r in 0..<rows.count {
                        let origR = activeRows[r]
                        let coveredByVisible = compCells.contains { cell in
                            cell.col <= c && (cell.col + cell.colSpan) > c
                                && cell.row <= r && (cell.row + cell.rowSpan) > r
                        }
                        let coveredByHidden = hiddenTransposedCells.contains { hc in
                            hc.col <= origC && origC < (hc.col + hc.colSpan)
                                && hc.row <= origR && origR < (hc.row + hc.rowSpan)
                        }
                        if !coveredByVisible && !coveredByHidden {
                            blockedRows.insert(r)
                        }
                    }
                    var segStart = 0
                    while segStart < rows.count {
                        while segStart < rows.count && blockedRows.contains(segStart) { segStart += 1 }
                        var segEnd = segStart
                        while segEnd < rows.count && !blockedRows.contains(segEnd) { segEnd += 1 }
                        if segEnd > segStart {
                            let freedByHidden = hiddenTransposedCells.contains { hc in
                                hc.col <= origC && origC < (hc.col + hc.colSpan)
                                    && activeRows[segStart..<segEnd].contains { origR in
                                        hc.row <= origR && origR < (hc.row + hc.rowSpan)
                                    }
                            }
                            let segIndices = compCells.indices.filter { idx in
                                let cell = compCells[idx]
                                return cell.col == c && cell.colSpan == 1 && cell.row >= segStart && (cell.row + cell.rowSpan) <= segEnd
                            }.sorted { compCells[$0].row < compCells[$1].row }
                            let coveredRows = segIndices.reduce(0) { $0 + compCells[$1].rowSpan }
                            if freedByHidden && !segIndices.isEmpty && coveredRows < (segEnd - segStart) {
                                let segTop = rect.y + rows.prefix(segStart).reduce(0, +) + region.gap * Double(segStart)
                                let segHeight = rows[segStart..<segEnd].reduce(0, +) + region.gap * Double(max(0, segEnd - segStart - 1))
                                let weights = segIndices.map { TrackSpec.fr(max(1.0, cellFrames[$0].height)) }
                                let redist = trackSizes(weights, available: segHeight, gap: region.gap)
                                var y = segTop
                                for (k, idx) in segIndices.enumerated() {
                                    cellFrames[idx].y = y
                                    cellFrames[idx].height = redist[k]
                                    y += redist[k] + region.gap
                                }
                            }
                        }
                        segStart = segEnd
                    }
                }
            }

            for (cellIdx, cell) in compCells.enumerated() {
                let frame = cellFrames[cellIdx].snapped(scale: backingScale).clamped(to: visibleRect)

                guard let panel = pack.panels[cell.panel] else { throw PackValidationError("Missing panel '\(cell.panel)'") }
                placedPanelIDs.insert(panel.id)
                let chromeLayout = Self.resolvePanelChrome(
                    panel: panel,
                    frame: frame,
                    themeStyle: pack.themeStyle,
                    panelIndex: placed.count + 1
                )
                let chromeAccentLayers: Int
                switch pack.themeStyle.frameStyle {
                case .terminalBox: chromeAccentLayers = 0
                case .esperFrame: chromeAccentLayers = 2
                case .quakeArmor: chromeAccentLayers = (!chromeLayout.isCompact && chromeLayout.hasHeaderWidget && frame.height >= 72) ? 2 : 0
                case .spartanVisor: chromeAccentLayers = chromeLayout.isCompact ? 2 : 3
                case .arcReactor: chromeAccentLayers = (!chromeLayout.isCompact && frame.height >= 80) ? 3 : 1
                case .crtPhosphor: chromeAccentLayers = (!chromeLayout.isCompact && chromeLayout.hasHeaderWidget && frame.height >= 72) ? 1 : 0
                case .lcarsElbow: chromeAccentLayers = (!chromeLayout.isCompact && chromeLayout.lcarsRailWidth >= 10 && frame.width >= 240 && frame.height >= 92) ? 6 : 2
                case .avionicsBezel: chromeAccentLayers = (!chromeLayout.isCompact && chromeLayout.hasHeaderWidget && frame.height >= 72) ? 2 : 0
                }
                // container + frame + elbowFillet + explicitChrome + hazardReplicator + hazardTile + structural accents
                resources.expandedLayers += 6 + chromeAccentLayers
                guard resources.expandedLayers <= 1500 else {
                    throw PackValidationError("Resource budget exceeded in panel '\(panel.id)'")
                }
                let ci = chromeLayout.contentInsets
                let inner = PackRect(
                    x: frame.x + ci.left,
                    y: frame.y + ci.top,
                    width: max(0, frame.width - ci.left - ci.right),
                    height: max(0, frame.height - ci.top - ci.bottom)
                )
                let widgetTracks = panel.widgets.map(\.size)
                let vSizes = panel.stack == .v ? trackSizes(widgetTracks, available: inner.height, gap: panel.gap) : []
                let hSizes = panel.stack == .h ? trackSizes(widgetTracks, available: inner.width, gap: panel.gap) : []
                var cursorY = inner.y, cursorX = inner.x
                var widgets: [PlacedWidget] = []
                let panelStartRasterBytes = resources.ownedRasterBytes

                for (index, widget) in panel.widgets.enumerated() {
                    var w = inner
                    if panel.stack == .v {
                        w.y = cursorY; w.height = vSizes[index]
                        cursorY += vSizes[index] + panel.gap
                    } else if panel.stack == .h {
                        w.x = cursorX; w.width = hSizes[index]
                        cursorX += hSizes[index] + panel.gap
                    }
                    if let aspect = widget.aspect, w.width > 0, w.height > 0 {
                        if w.width / w.height > aspect {
                            let nw = w.height * aspect; w.x += (w.width - nw) / 2; w.width = nw
                        } else {
                            let nh = w.width / aspect; w.y += (w.height - nh) / 2; w.height = nh
                        }
                    }
                    w = w.snapped(scale: backingScale).clamped(to: visibleRect)
                    widgets.append(PlacedWidget(widget: widget, rect: w))
                    for m in widget.bind { activeGroups.formUnion(m.group) }
                    if let tmpl = widget.template {
                        for seg in tmpl.segments { if case .value(let m, _) = seg { activeGroups.formUnion(m.group) } }
                    }

                    switch widget.kind {
                    case .text:
                        resources.expandedLayers += 1
                        guard widget.color.a >= 153, widget.fontSize >= 9 else {
                            throw PackValidationError("Illegible text in panel '\(panel.id)' (alpha >= 0.6 and fontSize >= 9 required)")
                        }
                        let black = RGBA8(r: 0, g: 0, b: 0), white = RGBA8(r: 255, g: 255, b: 255)
                        if [black, white].contains(where: {
                            let bg = panel.scrim.composited(over: $0)
                            return widget.color.composited(over: bg).contrastRatio(against: bg) < 3.0
                        }) {
                            warnings.append("Low text contrast in '\(panel.id)'")
                        }
                        let tm = Self.textSurfaceMetrics(
                            widthPt: w.width, heightPt: w.height,
                            fontSize: widget.fontSize, backingScale: backingScale
                        )
                        let stride = ((tm.pixelWidth * 4 + 63) / 64) * 64
                        resources.ownedRasterBytes += stride * tm.pixelHeight * 2
                    case .dotPlot, .trace:
                        let hasAxis = w.width >= 150 && w.height >= 42
                        resources.expandedLayers += hasAxis ? 2 : 1
                        let plotW = max(16, w.width - (hasAxis ? 46 : 0))
                        let pw = min(760, max(32, Int(ceil(plotW))))
                        let ph = min(260, max(16, Int(ceil(max(1, w.height)))))
                        resources.plotTexels += pw * ph
                        let pStride = ((pw * 4 + 63) / 64) * 64
                        var bytes = pStride * ph * 2
                        if hasAxis {
                            let aScale = min(backingScale, max(0.5, 640.0 / max(1.0, w.height)))
                            let axisW = max(1, Int(ceil(46 * aScale)))
                            let axisH = max(1, Int(ceil(w.height * aScale)))
                            let aStride = ((axisW * 4 + 63) / 64) * 64
                            bytes += aStride * axisH * 2
                        }
                        resources.ownedRasterBytes += bytes
                    case .table:
                        resources.expandedLayers += 1
                        let tm = Self.tableSurfaceMetrics(
                            widthPt: w.width, heightPt: w.height,
                            rows: widget.rows, fontSize: widget.fontSize, backingScale: backingScale
                        )
                        let stride = ((tm.pixelWidth * 4 + 63) / 64) * 64
                        resources.ownedRasterBytes += stride * tm.pixelHeight * 2
                    case .arc:
                        resources.expandedLayers += 2
                        let area = w.width * w.height * backingScale * backingScale
                        guard area < 1e9 else { throw PackValidationError("Shape bounding area overflow in '\(panel.id)'") }
                        resources.shapeAreaPx += Int(area)
                    case .segments:
                        resources.expandedLayers += widget.columns
                    case .matrix:
                        resources.expandedLayers += 1
                        let rawPx = max(1.0, w.width * w.height * backingScale * backingScale)
                        let mScale = rawPx > 380_000 ? max(0.25, backingScale * sqrt(380_000 / rawPx)) : backingScale
                        let mw = max(1, Int(ceil(w.width * mScale)))
                        let mh = max(1, Int(ceil(w.height * mScale)))
                        let stride = ((mw * 4 + 63) / 64) * 64
                        resources.ownedRasterBytes += stride * mh * 2
                    case .hazard:
                        resources.expandedLayers += 2
                    case .atlas:
                        resources.expandedLayers += 1
                        let aw = min(520, max(64, Int(ceil(max(1, w.width)))))
                        let ah = min(220, max(32, Int(ceil(max(1, w.height)))))
                        resources.plotTexels += aw * ah
                        let aStride = ((aw * 4 + 63) / 64) * 64
                        resources.ownedRasterBytes += aStride * ah * 2
                    }

                    guard resources.expandedLayers <= 1500,
                          resources.plotTexels <= 1_200_000,
                          resources.shapeAreaPx <= 4_000_000,
                          resources.ownedRasterBytes <= 24 * 1024 * 1024 else {
                        throw PackValidationError("Resource budget exceeded in panel '\(panel.id)' (layers=\(resources.expandedLayers), texels=\(resources.plotTexels), shapePx=\(resources.shapeAreaPx), raster=\(formatBytes(Double(resources.ownedRasterBytes))))")
                    }
                }
                let panelRasterBytes = max(0, resources.ownedRasterBytes - panelStartRasterBytes)
                placed.append(PlacedPanel(panel: panel, rect: frame, widgets: widgets, chromeLayout: chromeLayout, rasterBytes: panelRasterBytes))
            }
        }

        for rule in pack.rules where rule.scope == nil || placedPanelIDs.contains(rule.scope!) {
            activeGroups.formUnion(rule.metric.group)
        }
        let bounds = placed.map(\.rect).reduce(nil as PackRect?) { acc, r in acc.map { $0.union(r) } ?? r }
            ?? PackRect(x: visibleRect.x, y: visibleRect.y, width: 0, height: 0)
        return ResolvedDisplayPlan(
            panels: placed, windowBounds: bounds.clamped(to: visibleRect), resources: resources,
            requiredGroups: activeGroups, warnings: warnings,
            collapsiblePanelIDs: collapsiblePanelIDs, hasCollapsedPanels: hasCollapsedPanels
        )
    }

    private static func stableSerialCode(for panelID: String, index: Int) -> String {
        var h: UInt32 = 2166136261
        for b in panelID.utf8 {
            h ^= UInt32(b)
            h &*= 16777619
        }
        let prefix = ((index - 1) % 9) + 1
        let suffix = Int(h % 900) + 100
        return "\(prefix)\(suffix)"
    }

    private static func resolvePanelChrome(
        panel: CompiledPanel,
        frame: PackRect,
        themeStyle: ThemeStyle,
        panelIndex: Int
    ) -> ResolvedPanelChrome {
        let hasHeader = panel.widgets.first?.role == .header
        let isCompact = panel.stack == .h || frame.height < 84 || frame.width < 220
        let serial = stableSerialCode(for: panel.id, index: panelIndex)
        let base = panel.inset
        if panel.hasExplicitChrome && panel.chrome != .hazard {
            return ResolvedPanelChrome(
                isCompact: isCompact, hasHeaderWidget: hasHeader,
                contentInsets: PackInsets(uniform: base),
                serialCode: serial, panelIndex: panelIndex
            )
        }

        switch themeStyle.frameStyle {
        case .lcarsElbow:
            if !isCompact && frame.width >= 240 && frame.height >= 92 {
                let railW = min(16.0, max(10.0, (frame.width * 0.036).rounded()))
                let headerH = hasHeader ? 22.0 : 12.0
                let insets = PackInsets(
                    top: hasHeader ? 2.0 : (headerH + 6.0),
                    left: railW + 18.0,
                    bottom: base + 6.0,
                    right: base + 2.0
                )
                return ResolvedPanelChrome(
                    isCompact: false, hasHeaderWidget: hasHeader, contentInsets: insets,
                    lcarsRailWidth: railW, lcarsHeaderHeight: headerH,
                    serialCode: serial, panelIndex: panelIndex
                )
            } else {
                let capW = min(10.0, max(6.0, frame.width * 0.03))
                let insets = PackInsets(
                    top: base,
                    left: base + capW + 4.0,
                    bottom: base,
                    right: base + capW + 4.0
                )
                return ResolvedPanelChrome(
                    isCompact: true, hasHeaderWidget: hasHeader, contentInsets: insets,
                    lcarsRailWidth: capW, lcarsHeaderHeight: 0,
                    serialCode: serial, panelIndex: panelIndex
                )
            }
        case .quakeArmor:
            if !isCompact && hasHeader {
                let insets = PackInsets(top: 6.0, left: base + 3.0, bottom: base + 3.0, right: base + 3.0)
                return ResolvedPanelChrome(
                    isCompact: false, hasHeaderWidget: true, contentInsets: insets,
                    serialCode: serial, panelIndex: panelIndex
                )
            }
            return ResolvedPanelChrome(
                isCompact: isCompact, hasHeaderWidget: hasHeader,
                contentInsets: PackInsets(uniform: base + (isCompact ? 0 : 2)),
                serialCode: serial, panelIndex: panelIndex
            )
        case .esperFrame, .spartanVisor:
            let extra = isCompact ? 1.0 : 3.0
            return ResolvedPanelChrome(
                isCompact: isCompact, hasHeaderWidget: hasHeader,
                contentInsets: PackInsets(top: base + extra, left: base + extra, bottom: base + extra, right: base + extra),
                serialCode: serial, panelIndex: panelIndex
            )
        case .crtPhosphor, .avionicsBezel, .arcReactor:
            let extra = isCompact ? 0.0 : 2.0
            return ResolvedPanelChrome(
                isCompact: isCompact, hasHeaderWidget: hasHeader,
                contentInsets: PackInsets(top: base + extra, left: base + extra, bottom: base + extra, right: base + extra),
                serialCode: serial, panelIndex: panelIndex
            )
        case .terminalBox:
            return ResolvedPanelChrome(
                isCompact: isCompact, hasHeaderWidget: hasHeader,
                contentInsets: PackInsets(uniform: base),
                serialCode: serial, panelIndex: panelIndex
            )
        }
    }
}
