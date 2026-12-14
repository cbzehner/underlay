import Darwin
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
    private let directory: JSONDirectory
    private let lock = NSLock()
    private let reloadLock = NSLock()
    private var files: [PackFile] = []
    private var directoryError: String?
    private var catalogs: [String: Catalog] = [:]
    private var _activeTheme: PackTheme

    private struct PackFile {
        let url: URL
        let id: String?
        let data: Result<Data, Error>

        init(url: URL, root: URL) {
            self.url = url
            data = Result { try PackCompiler.loadPackFile(at: url, withinRoot: root) }
            // An ID identifies a failed assignment for diagnostics. Only the compiler
            // can admit a file to the list of selectable views.
            let object = try? JSONSerialization.jsonObject(with: data.get(), options: [.json5Allowed]) as? [String: Any]
            id = object?["id"] as? String
        }
    }

    private struct Catalog {
        let theme: PackTheme
        var builtIns: [String: PackDescriptor] = [:]
        var users: [String: (descriptor: PackDescriptor, data: Data)] = [:]
        var errors: [URL: String] = [:]

        init(theme: PackTheme, files: [PackFile]) {
            self.theme = theme
            for src in BuiltInPacks.all {
                if case .success(let pack) = PackCompiler.compile(data: Data(src.json5.utf8), theme: theme) {
                    builtIns[src.id] = PackDescriptor(id: src.id, name: src.name, description: src.description, isUserPack: false, fileURL: nil, pack: pack)
                }
            }
            reload(files)
        }

        var fallback: PackDescriptor { builtIns[BuiltInPacks.defaultID] ?? builtIns.values.first! }

        func descriptor(_ id: String) -> PackDescriptor? {
            users[id]?.descriptor ?? builtIns[id]
        }

        mutating func reload(_ files: [PackFile]) {
            let prior = users
            users = [:]
            errors = [:]
            for file in files {
                do {
                    let data = try file.data.get()
                    let pack = try PackStore.compileUserPack(data, theme: theme)
                    guard users[pack.id] == nil else { throw PackValidationError("Duplicate pack id '\(pack.id)'") }
                    let descriptor = PackDescriptor(id: pack.id, name: pack.name, description: pack.description, isUserPack: true, fileURL: file.url, pack: pack)
                    users[pack.id] = (descriptor, data)
                } catch {
                    errors[file.url] = error.localizedDescription
                }
            }
            // Retain only this theme's last valid version of a still-present, broken file.
            // Never restore a deleted file or let an old ID shadow a successful rename.
            for (id, old) in prior where users[id] == nil {
                guard let url = old.descriptor.fileURL, errors[url] != nil,
                      let file = files.first(where: { $0.url == url }),
                      file.id == nil || file.id == id else { continue }
                users[id] = old
            }
        }
    }

    private static func compileUserPack(_ data: Data, theme: PackTheme) throws -> CompiledPack {
        let pack = try PackCompiler.compile(data: data, theme: theme, overrideExistingTokens: false).get()
        guard BuiltInPacks.source(id: pack.id) == nil else {
            throw PackValidationError("User pack id '\(pack.id)' cannot shadow built-in pack")
        }
        let laptop = PackCompiler.standardDisplayFixtures[0]
        for mode in [PackMode.full, .compact] {
            _ = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale)
        }
        return pack
    }

    public var activeTheme: PackTheme {
        lock.withLock { _activeTheme }
    }

    public init(packsDirectory: URL, sentinelDirectory: URL? = nil, theme: PackTheme = .default) {
        self.packsDirectory = packsDirectory
        directory = JSONDirectory(root: packsDirectory, basename: "pack")
        self.sentinelURL = (sentinelDirectory ?? packsDirectory.deletingLastPathComponent()).appendingPathComponent("boot.sentinel")
        self._activeTheme = theme
        reloadUserPacks()
    }

    public func setTheme(_ theme: PackTheme) {
        lock.withLock {
            _activeTheme = theme
            _ = catalogLocked(theme)
        }
    }

    private func catalogLocked(_ requested: PackTheme?) -> Catalog {
        let theme = requested ?? _activeTheme
        if let cached = catalogs[theme.themeKey], cached.theme == theme { return cached }
        // Bound retained variants even if many custom themes are previewed.
        if catalogs.count >= 16, catalogs[theme.themeKey] == nil,
           let key = catalogs.keys.first(where: { $0 != _activeTheme.themeKey }) {
            catalogs.removeValue(forKey: key)
        }
        let catalog = Catalog(theme: theme, files: files)
        catalogs[theme.themeKey] = catalog
        return catalog
    }

    public var fallbackDescriptor: PackDescriptor {
        lock.withLock { catalogLocked(nil).fallback }
    }

    public var fallbackPack: CompiledPack { fallbackDescriptor.pack }

    public func allDescriptors(theme: PackTheme? = nil) -> [PackDescriptor] {
        lock.withLock {
            let catalog = catalogLocked(theme)
            return BuiltInPacks.all.compactMap { catalog.builtIns[$0.id] }
                + catalog.users.values.map(\.descriptor).sorted { $0.id < $1.id }
        }
    }

    public func pack(id: String, theme: PackTheme? = nil) -> PackDescriptor? {
        lock.withLock { catalogLocked(theme).descriptor(id) }
    }

    public func resolveDescriptor(for id: String, theme: PackTheme? = nil, bootFallback: Bool = false) -> PackDescriptor {
        lock.withLock {
            let catalog = catalogLocked(theme)
            return bootFallback ? catalog.fallback : catalog.descriptor(id) ?? catalog.fallback
        }
    }

    public func resolvePack(for id: String, theme: PackTheme, bootFallback: Bool = false) -> (pack: CompiledPack, isUserPack: Bool) {
        let descriptor = resolveDescriptor(for: id, theme: theme, bootFallback: bootFallback)
        return (descriptor.pack, descriptor.isUserPack)
    }

    public func fallbackPack(theme: PackTheme) -> CompiledPack {
        lock.withLock { catalogLocked(theme).fallback.pack }
    }

    public func validationError(for id: String, theme: PackTheme) -> String? {
        lock.withLock {
            let catalog = catalogLocked(theme)
            let url = catalog.users[id]?.descriptor.fileURL ?? files.first(where: { $0.id == id })?.url
            return url.flatMap { catalog.errors[$0] }
        }
    }

    public func lastErrorSummary(excludingPackIDs: Set<String> = []) -> String? {
        lock.withLock {
            if let directoryError { return directoryError }
            let catalog = catalogLocked(nil)
            for file in files {
                if let id = file.id, excludingPackIDs.contains(id) { continue }
                guard let error = catalog.errors[file.url],
                      catalogs.values.allSatisfy({ $0.errors[file.url] != nil }) else { continue }
                return "\(file.url.lastPathComponent): \(error)"
            }
            return nil
        }
    }

    public func reloadUserPacks() {
        reloadLock.lock(); defer { reloadLock.unlock() }
        let discovered: [PackFile]
        do {
            discovered = try directory.files().map { PackFile(url: $0.url, root: packsDirectory) }
        } catch {
            lock.withLock { directoryError = error.localizedDescription }
            return
        }
        lock.withLock {
            directoryError = nil
            files = discovered
            for key in catalogs.keys { catalogs[key]?.reload(discovered) }
            _ = catalogLocked(nil)
        }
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

    public func duplicatePack(id: String, theme: PackTheme? = nil) throws -> (id: String, url: URL) {
        let baseSource: String
        let targetTheme = theme ?? activeTheme
        let data = lock.withLock { catalogLocked(targetTheme).users[id]?.data }
        if let data, let source = String(data: data, encoding: .utf8) {
            baseSource = source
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
        while lock.withLock({ files.contains { $0.id == newID } }) || FileManager.default.fileExists(atPath: packsDirectory.appendingPathComponent("\(newID).json5").path) {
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
        let compiled = try Self.compileUserPack(Data(updated.utf8), theme: targetTheme)
        guard compiled.id == newID else {
            throw PackValidationError("Duplicated pack id mismatch")
        }
        let target = packsDirectory.appendingPathComponent("\(newID).json5")
        let tmp = packsDirectory.appendingPathComponent(".\(newID)-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(updated.utf8).write(to: tmp, options: .withoutOverwriting)
        guard renamex_np(tmp.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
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
        directory.startWatching { [weak self] in
            guard let self else { return }
            self.reloadUserPacks()
            onChange()
        }
    }

    public func stopWatching() { directory.stopWatching() }
}
