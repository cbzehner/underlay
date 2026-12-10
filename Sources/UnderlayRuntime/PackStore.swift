import Darwin
import Dispatch
import Foundation

public struct PackDescriptor: Equatable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var isUserPack: Bool
    public var fileURL: URL?
    public var pack: CompiledPack
}

public final class PackStore {
    public let packsDirectory: URL
    private let sentinelURL: URL
    private let queue = DispatchQueue(label: "UnderlayRuntime.PackStore")
    private let lock = NSLock()
    private var builtIns: [String: PackDescriptor] = [:]
    private var userPacks: [String: PackDescriptor] = [:]
    private var userPackSources: [String: Data] = [:]
    private var lastGoodUserPacks: [String: PackDescriptor] = [:]
    private var lastGoodUserSources: [String: Data] = [:]
    private var themedPackCache: [(packID: String, theme: PackTheme, pack: CompiledPack)] = []
    private var lastErrors: [String: String] = [:]
    private var source: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?
    private var onChange: (() -> Void)?
    private var _activeTheme: PackTheme

    public var activeTheme: PackTheme {
        lock.lock(); defer { lock.unlock() }
        return _activeTheme
    }

    public init(packsDirectory: URL, sentinelDirectory: URL? = nil, theme: PackTheme = .default) {
        self.packsDirectory = packsDirectory
        self.sentinelURL = (sentinelDirectory ?? packsDirectory.deletingLastPathComponent()).appendingPathComponent("boot.sentinel")
        self._activeTheme = theme
        compileBuiltInsLocked(theme: theme)
        reloadUserPacks()
    }

    public func setTheme(_ theme: PackTheme) {
        lock.lock()
        let changed = _activeTheme != theme
        _activeTheme = theme
        if changed {
            compileBuiltInsLocked(theme: theme)
            themedPackCache.removeAll()
        }
        lock.unlock()
        if changed {
            reloadUserPacks()
        }
    }

    private func compileBuiltInsLocked(theme: PackTheme) {
        var next: [String: PackDescriptor] = [:]
        for src in BuiltInPacks.all {
            if case .success(let compiled) = PackCompiler.compile(data: Data(src.json5.utf8), theme: theme) {
                next[src.id] = PackDescriptor(id: src.id, name: src.name, description: src.description, isUserPack: false, fileURL: nil, pack: compiled)
            }
        }
        builtIns = next
    }

    private func fallbackDescriptorLocked() -> PackDescriptor {
        if let preferred = builtIns[BuiltInPacks.defaultID] { return preferred }
        return builtIns.values.first!
    }

    public var fallbackDescriptor: PackDescriptor {
        lock.lock(); defer { lock.unlock() }
        return fallbackDescriptorLocked()
    }

    public var fallbackPack: CompiledPack {
        fallbackDescriptor.pack
    }

    public func allDescriptors() -> [PackDescriptor] {
        lock.lock(); defer { lock.unlock() }
        let builtInOrder = BuiltInPacks.all.compactMap { builtIns[$0.id] }
        let userList = userPacks.values.sorted { $0.id < $1.id }
        return builtInOrder + userList
    }

    public func pack(id: String) -> PackDescriptor? {
        lock.lock(); defer { lock.unlock() }
        if let user = userPacks[id] { return user }
        return builtIns[id]
    }

    public func resolveDescriptor(for id: String, bootFallback: Bool = false) -> PackDescriptor {
        lock.lock(); defer { lock.unlock() }
        if !bootFallback {
            if let user = userPacks[id] { return user }
            if let builtIn = builtIns[id] { return builtIn }
        }
        return fallbackDescriptorLocked()
    }

    /// Resolves a compiled pack using an arbitrary per-display `PackTheme` (built-in or custom),
    /// reusing the default theme cache when `theme == activeTheme` and caching alternate themes.
    public func resolvePack(for id: String, theme: PackTheme, bootFallback: Bool = false) -> (pack: CompiledPack, isUserPack: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if theme == _activeTheme {
            if !bootFallback {
                if let user = userPacks[id] { return (user.pack, true) }
                if let builtIn = builtIns[id] { return (builtIn.pack, false) }
            }
            let fb = fallbackDescriptorLocked()
            return (fb.pack, fb.isUserPack)
        }

        let targetID: String
        let isUser: Bool
        let rawData: Data?
        if !bootFallback, let userData = userPackSources[id], userPacks[id] != nil {
            targetID = id
            isUser = true
            rawData = userData
        } else if !bootFallback, let src = BuiltInPacks.source(id: id) {
            targetID = id
            isUser = false
            rawData = Data(src.json5.utf8)
        } else {
            let fbID = BuiltInPacks.defaultID
            targetID = fbID
            isUser = false
            rawData = BuiltInPacks.source(id: fbID).map { Data($0.json5.utf8) }
        }

        if let hit = themedPackCache.first(where: { $0.packID == targetID && $0.theme == theme }) {
            return (hit.pack, isUser)
        }
        if let rawData,
           case .success(let compiled) = PackCompiler.compile(data: rawData, theme: theme, overrideExistingTokens: !isUser) {
            if themedPackCache.count >= 32 {
                themedPackCache.removeFirst()
            }
            themedPackCache.append((packID: targetID, theme: theme, pack: compiled))
            return (compiled, isUser)
        }
        let fb = fallbackDescriptorLocked()
        return (fb.pack, fb.isUserPack)
    }

    public func fallbackPack(theme: PackTheme) -> CompiledPack {
        resolvePack(for: BuiltInPacks.defaultID, theme: theme, bootFallback: true).pack
    }

    public func lastErrorSummary() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let first = lastErrors.keys.sorted().first, let msg = lastErrors[first] else { return nil }
        return "\(first): \(msg)"
    }

    public func reloadUserPacks() {
        let themeSnapshot = activeTheme
        var discovered: [String: PackDescriptor] = [:]
        var discoveredSources: [String: Data] = [:]
        var errors: [String: String] = [:]
        var failedPaths = Set<String>()
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: packsDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            var candidates: [URL] = []
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = item.pathExtension.lowercased()
                if ["json", "json5", "jsonc"].contains(ext) {
                    candidates.append(item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    for name in ["pack.json5", "pack.json", "pack.jsonc"] {
                        let candidate = item.appendingPathComponent(name)
                        if fm.fileExists(atPath: candidate.path) {
                            candidates.append(candidate)
                            break
                        }
                    }
                }
            }
            for file in candidates {
                let label = file.lastPathComponent
                do {
                    let data = try PackCompiler.loadPackFile(at: file, withinRoot: packsDirectory)
                    let compiled = try PackCompiler.compile(data: data, theme: themeSnapshot, overrideExistingTokens: false).get()
                    guard BuiltInPacks.source(id: compiled.id) == nil else {
                        errors[label] = "User pack id '\(compiled.id)' cannot shadow built-in pack"
                        failedPaths.insert(file.standardizedFileURL.path)
                        continue
                    }
                    // Pre-verify at least laptop geometry so invalid layout edits don't replace last-known-good.
                    let laptop = PackCompiler.standardDisplayFixtures[0]
                    _ = try PackCompiler.resolveLayout(pack: compiled, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale)
                    _ = try PackCompiler.resolveLayout(pack: compiled, mode: .compact, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale)
                    let desc = PackDescriptor(id: compiled.id, name: compiled.name, description: compiled.description, isUserPack: true, fileURL: file, pack: compiled)
                    discovered[compiled.id] = desc
                    discoveredSources[compiled.id] = data
                } catch {
                    errors[label] = error.localizedDescription
                    failedPaths.insert(file.standardizedFileURL.path)
                }
            }
        }
        lock.lock()
        // If setTheme changed the active theme while this reload was in flight, drop stale results.
        guard _activeTheme == themeSnapshot else {
            lock.unlock()
            return
        }
        // Keep last-known-good ONLY for files that failed validation in this reload (never ghost renamed IDs).
        for (id, prev) in lastGoodUserPacks where discovered[id] == nil {
            if let file = prev.fileURL, failedPaths.contains(file.standardizedFileURL.path) {
                discovered[id] = prev
                if let prevData = lastGoodUserSources[id] {
                    discoveredSources[id] = prevData
                }
            }
        }
        userPacks = discovered
        userPackSources = discoveredSources
        lastGoodUserPacks = discovered
        lastGoodUserSources = discoveredSources
        themedPackCache.removeAll()
        lastErrors = errors
        lock.unlock()
    }

    private static func stripBuiltInTokensBlock(from source: String) throws -> String {
        let pattern = #"(?m)^[ \t]*tokens\s*:\s*\{[^{}]*\}\s*,?[ \t]*\n?"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = source as NSString
        guard let match = regex.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)) else {
            return source
        }
        let comment = "  // Tokens inherit from the active theme. Add a tokens: { ... } block here to override specific colors.\n"
        return ns.replacingCharacters(in: match.range, with: comment)
    }

    public func duplicatePack(id: String) throws -> (id: String, url: URL) {
        let baseSource: String
        if let user = pack(id: id), user.isUserPack, let url = user.fileURL {
            baseSource = try String(contentsOf: url, encoding: .utf8)
        } else if let builtIn = BuiltInPacks.source(id: id) {
            baseSource = try Self.stripBuiltInTokensBlock(from: builtIn.json5)
        } else {
            throw PackValidationError("Unknown pack '\(id)'")
        }
        try FileManager.default.createDirectory(at: packsDirectory, withIntermediateDirectories: true)
        let stem = id.hasPrefix("my-") ? String(id.dropFirst(3)) : id
        let basePrefix = String("my-\(stem)".prefix(42))
        var suffix = 1
        var newID = basePrefix
        while pack(id: newID) != nil || FileManager.default.fileExists(atPath: packsDirectory.appendingPathComponent("\(newID).json5").path) {
            suffix += 1
            newID = "\(basePrefix)-\(suffix)"
        }
        let pattern = #"((?:"|')?id(?:"|')?\s*:\s*['"])"# + NSRegularExpression.escapedPattern(for: id) + #"(['"])"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = baseSource as NSString
        guard let match = regex.firstMatch(in: baseSource, range: NSRange(location: 0, length: ns.length)) else {
            throw PackValidationError("Could not rewrite pack id in duplicated source")
        }
        let updated = regex.stringByReplacingMatches(in: baseSource, range: match.range, withTemplate: "$1\(newID)$2")
        let compiled = try PackCompiler.compile(data: Data(updated.utf8), theme: activeTheme, overrideExistingTokens: false).get()
        guard compiled.id == newID else {
            throw PackValidationError("Duplicated pack id mismatch")
        }
        let target = packsDirectory.appendingPathComponent("\(newID).json5")
        let tmp = packsDirectory.appendingPathComponent(".\(newID)-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(updated.utf8).write(to: tmp, options: .withoutOverwriting)
        guard rename(tmp.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        reloadUserPacks()
        return (newID, target)
    }

    public func markLoadingUserPack() {
        try? FileManager.default.createDirectory(at: sentinelURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("loading\n".utf8).write(to: sentinelURL, options: .atomic)
    }

    public func clearLoadingSentinel() {
        try? FileManager.default.removeItem(at: sentinelURL)
    }

    public func hadUncleanUserPackBoot() -> Bool {
        FileManager.default.fileExists(atPath: sentinelURL.path)
    }

    public func startWatching(onChange: @escaping () -> Void) {
        try? FileManager.default.createDirectory(at: packsDirectory, withIntermediateDirectories: true)
        lock.lock()
        defer { lock.unlock() }
        self.onChange = onChange
        guard source == nil else { return }
        let fd = open(packsDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib], queue: queue)
        src.setEventHandler { [weak self] in self?.scheduleReload() }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    private func scheduleReload() {
        lock.lock()
        defer { lock.unlock() }
        guard source != nil else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reloadUserPacks()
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
        onChange = nil
        lock.unlock()
        old?.cancel()
    }

    deinit { stopWatching() }
}
