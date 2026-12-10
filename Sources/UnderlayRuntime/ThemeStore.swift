import CoreFoundation
import Darwin
import Dispatch
import Foundation

// MARK: - Declarative Theme Validation & WCAG Linting

public struct ThemeValidationError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum ThemeLintSeverity: String, Codable, Sendable {
    case error
    case warning
}

public struct ThemeLintIssue: Equatable, Codable, Sendable {
    public var severity: ThemeLintSeverity
    public var token: String
    public var backdrop: String
    public var ratio: Double
    public var minimum: Double
    public var message: String

    public init(severity: ThemeLintSeverity, token: String, backdrop: String, ratio: Double, minimum: Double, message: String) {
        self.severity = severity
        self.token = token
        self.backdrop = backdrop
        self.ratio = ratio
        self.minimum = minimum
        self.message = message
    }
}

public struct ThemeLintReport: Equatable, Sendable {
    public var themeKey: String
    public var themeName: String
    public var isUserTheme: Bool
    public var issues: [ThemeLintIssue]
    public var minInkContrast: Double
    public var minMutedContrast: Double
    public var minSemanticContrast: Double

    public var errorCount: Int { issues.filter { $0.severity == .error }.count }
    public var warningCount: Int { issues.filter { $0.severity == .warning }.count }
    public var passed: Bool { errorCount == 0 }
    public var passedStrict: Bool { errorCount == 0 && warningCount == 0 }

    public init(
        themeKey: String,
        themeName: String,
        isUserTheme: Bool,
        issues: [ThemeLintIssue],
        minInkContrast: Double,
        minMutedContrast: Double,
        minSemanticContrast: Double
    ) {
        self.themeKey = themeKey
        self.themeName = themeName
        self.isUserTheme = isUserTheme
        self.issues = issues
        self.minInkContrast = minInkContrast
        self.minMutedContrast = minMutedContrast
        self.minSemanticContrast = minSemanticContrast
    }
}

public enum ThemeCompiler {
    public static let maxFileBytes = 64 * 1024
    public static let maxNestingDepth = 6

    public static let darkWallpaper = RGBA8(r: 12, g: 14, b: 18)
    public static let midWallpaper = RGBA8(r: 96, g: 102, b: 112)
    public static let brightWallpaper = RGBA8(r: 200, g: 204, b: 212)

    public static func loadThemeFile(at url: URL, withinRoot root: URL? = nil) throws -> Data {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let root {
            let base = root.resolvingSymlinksInPath().standardizedFileURL.path
            guard path.hasPrefix(base == "/" ? "/" : base + "/") else {
                throw ThemeValidationError("Theme file escapes allowed themes directory")
            }
        }
        let resolved = URL(fileURLWithPath: path)
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maxFileBytes else {
            throw ThemeValidationError("Theme must be a regular file of at most \(maxFileBytes) bytes")
        }
        let data = try Data(contentsOf: resolved)
        guard data.count <= maxFileBytes else {
            throw ThemeValidationError("Theme exceeds \(maxFileBytes) byte file size limit")
        }
        return data
    }

    public static func compile(
        data: Data,
        fileURL: URL? = nil,
        allowBuiltInID: Bool = false
    ) -> Result<PackTheme, ThemeValidationError> {
        do {
            return .success(try parse(data, fileURL: fileURL, allowBuiltInID: allowBuiltInID))
        } catch let err as ThemeValidationError {
            return .failure(err)
        } catch {
            return .failure(ThemeValidationError(error.localizedDescription))
        }
    }

    private static func parse(_ data: Data, fileURL: URL?, allowBuiltInID: Bool) throws -> PackTheme {
        guard data.count <= maxFileBytes else {
            throw ThemeValidationError("Theme exceeds \(maxFileBytes) byte limit")
        }
        let raw = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])

        func checkDepth(_ x: Any, _ depth: Int) throws {
            guard depth <= maxNestingDepth else {
                throw ThemeValidationError("Maximum theme nesting depth (\(maxNestingDepth)) exceeded")
            }
            if let dict = x as? [String: Any] {
                for v in dict.values { try checkDepth(v, depth + 1) }
            } else if let arr = x as? [Any] {
                for v in arr { try checkDepth(v, depth + 1) }
            }
        }
        try checkDepth(raw, 0)

        func object(_ x: Any?, _ path: String, _ keys: [String]) throws -> [String: Any] {
            guard let dict = x as? [String: Any] else {
                throw ThemeValidationError("\(path.isEmpty ? "root" : path) must be an object")
            }
            for key in dict.keys.sorted() where !keys.contains(key) {
                throw ThemeValidationError("Unknown key \(path.isEmpty ? key : path + "." + key)" + suggestion(key, keys))
            }
            return dict
        }

        func string(_ x: Any?, _ path: String) throws -> String {
            guard let s = x as? String else {
                throw ThemeValidationError("\(path) must be a string")
            }
            return s
        }

        func number(_ x: Any?, _ path: String) throws -> Double {
            guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                throw ThemeValidationError("\(path) must be a finite number")
            }
            return n.doubleValue
        }

        func bool(_ x: Any?, _ path: String) throws -> Bool {
            guard let n = x as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                throw ThemeValidationError("\(path) must be a boolean")
            }
            return n.boolValue
        }

        func enumValue<T: RawRepresentable>(_ x: Any?, _ path: String, _ type: T.Type) throws -> T where T.RawValue == String {
            let s = try string(x, path)
            guard let value = T(rawValue: s) else {
                throw ThemeValidationError("Invalid \(path): '\(s)'")
            }
            return value
        }

        let root = try object(raw, "", [
            "schemaVersion", "id", "name", "description", "extends",
            "chrome", "cornerRadius", "style", "tokens",
        ])
        let version = try number(root["schemaVersion"], "schemaVersion")
        guard version == 1 else {
            throw ThemeValidationError("schemaVersion must be 1")
        }

        let id = try string(root["id"], "id").trimmingCharacters(in: .whitespacesAndNewlines)
        guard ThemeSpec.isValidThemeKey(id) else {
            throw ThemeValidationError("Invalid theme id '\(id)' (must be 1..48 lowercase [a-z0-9-])")
        }
        if !allowBuiltInID && PackThemeID(rawValue: id) != nil {
            throw ThemeValidationError("User theme id '\(id)' cannot shadow built-in theme")
        }

        let name = try string(root["name"], "name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 48 else {
            throw ThemeValidationError("Invalid theme name (1..48 characters required)")
        }

        let description: String
        if let rawDesc = root["description"] {
            description = try string(rawDesc, "description").trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            description = ""
        }

        let baseID: PackThemeID
        if let rawExtends = root["extends"] {
            let ext = try string(rawExtends, "extends")
            guard let parsed = PackThemeID.parse(ext) else {
                throw ThemeValidationError("Unknown base theme '\(ext)' at extends" + suggestion(ext, PackThemeID.allCases.map(\.rawValue)))
            }
            baseID = parsed
        } else {
            baseID = .terminal
        }
        let baseTheme = PackTheme.theme(for: baseID)

        let chrome: ChromeStyle
        if let rawChrome = root["chrome"] {
            chrome = try enumValue(rawChrome, "chrome", ChromeStyle.self)
        } else {
            chrome = baseTheme.chrome
        }

        let cornerRadius: Double
        if let rawRadius = root["cornerRadius"] {
            let r = try number(rawRadius, "cornerRadius")
            guard r >= 0, r <= 24 else {
                throw ThemeValidationError("cornerRadius must be in 0..24")
            }
            cornerRadius = r
        } else {
            cornerRadius = baseTheme.cornerRadius
        }

        var mergedTokens = baseTheme.tokens
        if let rawTokens = root["tokens"] {
            guard let tokenObj = rawTokens as? [String: Any], tokenObj.count <= 32 else {
                throw ThemeValidationError("tokens must be an object with at most 32 entries")
            }
            for key in tokenObj.keys.sorted() {
                let hex = try string(tokenObj[key], "tokens.\(key)")
                guard RGBA8(hex: hex) != nil else {
                    throw ThemeValidationError("Invalid hex color '\(hex)' at tokens.\(key)")
                }
                mergedTokens[key] = hex
            }
        }

        var style = baseTheme.style
        style.themeID = baseID
        style.themeKey = id
        style.defaultChrome = chrome
        style.palette = PackTheme.makePalette(mergedTokens)

        if let rawStyle = root["style"] {
            let sObj = try object(rawStyle, "style", [
                "frameStyle", "headerStyle", "headerFont", "bodyFont",
                "pillStyle", "meterStyle", "plotMark", "matrixMark",
                "atlasMark", "scanlines", "monochromeAmber",
            ])
            if let v = sObj["frameStyle"] { style.frameStyle = try enumValue(v, "style.frameStyle", ThemeFrameStyle.self) }
            if let v = sObj["headerStyle"] { style.headerStyle = try enumValue(v, "style.headerStyle", ThemeHeaderStyle.self) }
            if let v = sObj["headerFont"] { style.headerFont = try enumValue(v, "style.headerFont", ThemeFontStyle.self) }
            if let v = sObj["bodyFont"] { style.bodyFont = try enumValue(v, "style.bodyFont", ThemeFontStyle.self) }
            if let v = sObj["pillStyle"] { style.pillStyle = try enumValue(v, "style.pillStyle", ThemePillStyle.self) }
            if let v = sObj["meterStyle"] { style.meterStyle = try enumValue(v, "style.meterStyle", ThemeMeterStyle.self) }
            if let v = sObj["plotMark"] { style.plotMark = try enumValue(v, "style.plotMark", ThemePlotMark.self) }
            if let v = sObj["matrixMark"] { style.matrixMark = try enumValue(v, "style.matrixMark", ThemeMatrixMark.self) }
            if let v = sObj["atlasMark"] { style.atlasMark = try enumValue(v, "style.atlasMark", ThemeAtlasMark.self) }
            if let v = sObj["scanlines"] { style.scanlines = try bool(v, "style.scanlines") }
            if let v = sObj["monochromeAmber"] { style.monochromeAmber = try bool(v, "style.monochromeAmber") }
        }

        return PackTheme(
            id: baseID,
            themeKey: id,
            name: name,
            description: description,
            chrome: chrome,
            cornerRadius: cornerRadius,
            tokens: mergedTokens,
            style: style,
            isUserTheme: !allowBuiltInID,
            fileURL: fileURL
        )
    }

    /// Evaluates WCAG 2.1 contrast floors across dark, mid, and bright wallpaper backdrops
    /// for both full-panel (`bg`) and compact-strip (`stripBg`) scrims.
    /// Hard errors enforce >= 7.0:1 for `ink`, >= 4.5:1 for `muted`, and >= 3.0:1 for `ok`/`warn`/`crit`
    /// over both dark (`#0c0e12`) and mid (`#606670`) wallpapers.
    public static func lint(theme: PackTheme) -> ThemeLintReport {
        let pal = theme.style.palette
        var issues: [ThemeLintIssue] = []

        for (scrimToken, scrimColor) in [("bg", pal.bg), ("stripBg", pal.stripBg)] {
            if scrimColor.a < 80 {
                issues.append(ThemeLintIssue(
                    severity: .error,
                    token: scrimToken,
                    backdrop: "scrim",
                    ratio: Double(scrimColor.a) / 255.0,
                    minimum: 80.0 / 255.0,
                    message: "\(scrimToken) alpha (\(scrimColor.a)/255) is too transparent for reliable desktop legibility"
                ))
            } else if scrimColor.a < 128 {
                issues.append(ThemeLintIssue(
                    severity: .warning,
                    token: scrimToken,
                    backdrop: "scrim",
                    ratio: Double(scrimColor.a) / 255.0,
                    minimum: 128.0 / 255.0,
                    message: "\(scrimToken) alpha (\(scrimColor.a)/255) is below 50%; bright wallpapers may reduce contrast"
                ))
            }
        }

        let panelBackdrops: [(String, RGBA8)] = [
            ("dark", pal.bg.composited(over: darkWallpaper)),
            ("mid", pal.bg.composited(over: midWallpaper)),
        ]
        var requiredBackdrops = panelBackdrops
        if pal.stripBg != pal.bg {
            requiredBackdrops.append(("strip-dark", pal.stripBg.composited(over: darkWallpaper)))
            requiredBackdrops.append(("strip-mid", pal.stripBg.composited(over: midWallpaper)))
        }
        let brightBackdrop = pal.bg.composited(over: brightWallpaper)
        let brightStripBackdrop = pal.stripBg.composited(over: brightWallpaper)

        var minInk = Double.greatestFiniteMagnitude
        var minMuted = Double.greatestFiniteMagnitude
        var minSemantic = Double.greatestFiniteMagnitude

        func contrast(_ fg: RGBA8, against bg: RGBA8) -> Double {
            fg.composited(over: bg).contrastRatio(against: bg)
        }

        for (label, scrim) in requiredBackdrops {
            let inkRatio = contrast(pal.ink, against: scrim)
            minInk = min(minInk, inkRatio)
            if inkRatio < 7.0 {
                issues.append(ThemeLintIssue(
                    severity: .error,
                    token: "ink",
                    backdrop: label,
                    ratio: inkRatio,
                    minimum: 7.0,
                    message: String(format: "ink contrast on %@ wallpaper is %.2f:1 (minimum 7.0:1)", label, inkRatio)
                ))
            }

            let mutedRatio = contrast(pal.muted, against: scrim)
            minMuted = min(minMuted, mutedRatio)
            if mutedRatio < 4.5 {
                issues.append(ThemeLintIssue(
                    severity: .error,
                    token: "muted",
                    backdrop: label,
                    ratio: mutedRatio,
                    minimum: 4.5,
                    message: String(format: "muted contrast on %@ wallpaper is %.2f:1 (minimum 4.5:1)", label, mutedRatio)
                ))
            }

            for (name, color) in [("ok", pal.ok), ("warn", pal.warn), ("crit", pal.crit)] {
                let ratio = contrast(color, against: scrim)
                minSemantic = min(minSemantic, ratio)
                if ratio < 3.0 {
                    issues.append(ThemeLintIssue(
                        severity: .error,
                        token: name,
                        backdrop: label,
                        ratio: ratio,
                        minimum: 3.0,
                        message: String(format: "%@ contrast on %@ wallpaper is %.2f:1 (minimum 3.0:1)", name, label, ratio)
                    ))
                }
            }
        }

        // Advisory bright wallpaper checks (warnings only)
        var brightBackdrops: [(String, RGBA8)] = [("bright", brightBackdrop)]
        if pal.stripBg != pal.bg {
            brightBackdrops.append(("strip-bright", brightStripBackdrop))
        }
        for (label, scrim) in brightBackdrops {
            let brightInk = contrast(pal.ink, against: scrim)
            if brightInk < 4.5 {
                issues.append(ThemeLintIssue(
                    severity: .warning,
                    token: "ink",
                    backdrop: label,
                    ratio: brightInk,
                    minimum: 4.5,
                    message: String(format: "ink contrast on %@ wallpaper is %.2f:1 (recommended >= 4.5:1)", label, brightInk)
                ))
            }
            let brightMuted = contrast(pal.muted, against: scrim)
            if brightMuted < 3.0 {
                issues.append(ThemeLintIssue(
                    severity: .warning,
                    token: "muted",
                    backdrop: label,
                    ratio: brightMuted,
                    minimum: 3.0,
                    message: String(format: "muted contrast on %@ wallpaper is %.2f:1 (recommended >= 3.0:1)", label, brightMuted)
                ))
            }
        }

        // Calm Mode quieted palette check
        let quiet = pal.quieted()
        for (label, scrim) in requiredBackdrops {
            let qMuted = contrast(quiet.muted, against: scrim)
            if qMuted < 4.5 {
                issues.append(ThemeLintIssue(
                    severity: .warning,
                    token: "muted(quiet)",
                    backdrop: label,
                    ratio: qMuted,
                    minimum: 4.5,
                    message: String(format: "quieted muted contrast on %@ wallpaper is %.2f:1 (recommended >= 4.5:1)", label, qMuted)
                ))
            }
        }

        return ThemeLintReport(
            themeKey: theme.themeKey,
            themeName: theme.name,
            isUserTheme: theme.isUserTheme,
            issues: issues,
            minInkContrast: minInk.isFinite ? minInk : 0,
            minMutedContrast: minMuted.isFinite ? minMuted : 0,
            minSemanticContrast: minSemantic.isFinite ? minSemantic : 0
        )
    }
}

// MARK: - Live User Theme Store (~/.config/underlay/themes/)

public final class ThemeStore {
    public let themesDirectory: URL
    private let queue = DispatchQueue(label: "UnderlayRuntime.ThemeStore")
    private let lock = NSLock()
    private var userThemes: [String: PackTheme] = [:]
    private var lastGoodUserThemes: [String: PackTheme] = [:]
    private var lastErrors: [String: String] = [:]
    private var source: DispatchSourceFileSystemObject?
    private var childSources: [String: DispatchSourceFileSystemObject] = [:]
    private var watchedChildPaths: [String] = []
    private var debounce: DispatchWorkItem?
    private var onChange: (() -> Void)?
    private static let maxWatchedChildNodes = 64

    public init(themesDirectory: URL) {
        self.themesDirectory = themesDirectory
        reloadUserThemes()
    }

    public func allThemes() -> [PackTheme] {
        lock.lock(); defer { lock.unlock() }
        let userList = userThemes.values.sorted { $0.themeKey < $1.themeKey }
        return PackTheme.all + userList
    }

    public func userThemeList() -> [PackTheme] {
        lock.lock(); defer { lock.unlock() }
        return userThemes.values.sorted { $0.themeKey < $1.themeKey }
    }

    public func theme(forKey key: String) -> PackTheme? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let builtIn = PackThemeID(rawValue: normalized) {
            return PackTheme.theme(for: builtIn)
        }
        lock.lock(); defer { lock.unlock() }
        return userThemes[normalized]
    }

    public func resolveTheme(forKey key: String) -> PackTheme {
        theme(forKey: key) ?? PackTheme.default
    }

    public func lastErrorSummary() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let first = lastErrors.keys.sorted().first, let msg = lastErrors[first] else { return nil }
        return "\(first): \(msg)"
    }

    public func errorsByFile() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return lastErrors
    }

    public func reloadUserThemes() {
        var discovered: [String: PackTheme] = [:]
        var errors: [String: String] = [:]
        var failedPaths = Set<String>()
        var childWatchTargets: [String] = []
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: themesDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            var candidates: [(label: String, url: URL)] = []
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = item.pathExtension.lowercased()
                if ["json", "json5", "jsonc"].contains(ext) {
                    candidates.append((item.lastPathComponent, item))
                    childWatchTargets.append(item.path)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    childWatchTargets.append(item.path)
                    for name in ["theme.json5", "theme.json", "theme.jsonc"] {
                        let candidate = item.appendingPathComponent(name)
                        if fm.fileExists(atPath: candidate.path) {
                            candidates.append(("\(item.lastPathComponent)/\(name)", candidate))
                            childWatchTargets.append(candidate.path)
                            break
                        }
                    }
                }
            }
            for entry in candidates {
                let label = entry.label
                let file = entry.url
                do {
                    let data = try ThemeCompiler.loadThemeFile(at: file, withinRoot: themesDirectory)
                    let compiled = try ThemeCompiler.compile(data: data, fileURL: file).get()
                    if discovered[compiled.themeKey] != nil {
                        errors[label] = "Duplicate theme id '\(compiled.themeKey)'"
                        failedPaths.insert(file.standardizedFileURL.path)
                        continue
                    }
                    discovered[compiled.themeKey] = compiled
                } catch {
                    errors[label] = error.localizedDescription
                    failedPaths.insert(file.standardizedFileURL.path)
                }
            }
        }
        lock.lock()
        // Keep last-known-good only for files that failed validation in this reload.
        for (id, prev) in lastGoodUserThemes where discovered[id] == nil {
            if let file = prev.fileURL, failedPaths.contains(file.standardizedFileURL.path) {
                discovered[id] = prev
            }
        }
        userThemes = discovered
        lastGoodUserThemes = discovered
        lastErrors = errors
        watchedChildPaths = Array(childWatchTargets.prefix(Self.maxWatchedChildNodes))
        let isWatching = (source != nil)
        let toRefresh = watchedChildPaths
        lock.unlock()
        if isWatching {
            refreshChildWatchers(paths: toRefresh)
        }
    }

    public func startWatching(onChange: @escaping () -> Void) {
        try? FileManager.default.createDirectory(at: themesDirectory, withIntermediateDirectories: true)
        lock.lock()
        self.onChange = onChange
        let alreadyStarted = (source != nil)
        if !alreadyStarted {
            let fd = open(themesDirectory.path, O_EVTONLY | O_CLOEXEC)
            if fd >= 0 {
                let src = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete, .attrib, .extend],
                    queue: queue
                )
                src.setEventHandler { [weak self] in self?.scheduleReload() }
                src.setCancelHandler { close(fd) }
                source = src
                src.resume()
            }
        }
        let paths = watchedChildPaths
        let active = (source != nil)
        lock.unlock()
        if active {
            refreshChildWatchers(paths: paths)
        }
    }

    private func refreshChildWatchers(paths: [String]) {
        let desired = Set(paths)
        lock.lock()
        guard source != nil else {
            lock.unlock()
            return
        }
        var cancelled: [DispatchSourceFileSystemObject] = []
        for (path, existing) in childSources where !desired.contains(path) {
            cancelled.append(existing)
            childSources.removeValue(forKey: path)
        }
        for path in paths where childSources[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .attrib, .extend],
                queue: queue
            )
            src.setEventHandler { [weak self] in
                guard let self else { return }
                let flags = src.data
                if flags.contains(.delete) || flags.contains(.rename) {
                    // Drop the stale file descriptor watcher so the next reload re-arms it on the new inode.
                    self.lock.lock()
                    if self.childSources[path] === src {
                        self.childSources.removeValue(forKey: path)
                    }
                    self.lock.unlock()
                    src.cancel()
                }
                self.scheduleReload()
            }
            src.setCancelHandler { close(fd) }
            childSources[path] = src
            src.resume()
        }
        lock.unlock()
        cancelled.forEach { $0.cancel() }
    }

    private func scheduleReload() {
        lock.lock()
        defer { lock.unlock() }
        guard source != nil else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reloadUserThemes()
            self.lock.lock()
            let cb = self.onChange
            self.lock.unlock()
            cb?()
        }
        debounce = work
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    public func stopWatching() {
        lock.lock()
        debounce?.cancel(); debounce = nil
        let old = source; source = nil
        let oldChildren = Array(childSources.values)
        childSources.removeAll()
        onChange = nil
        lock.unlock()
        old?.cancel()
        oldChildren.forEach { $0.cancel() }
    }

    deinit { stopWatching() }
}
