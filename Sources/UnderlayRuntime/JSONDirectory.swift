import Darwin
import Dispatch
import Foundation

/// Views and themes have the same file layout: a JSON file or a named file
/// one directory down. Watch directories for replacements and files for edits.
final class JSONDirectory {
    private let root: URL
    private let basename: String
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var children = Set<String>()
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var debounce: DispatchWorkItem?
    private var onChange: (() -> Void)?

    init(root: URL, basename: String) {
        self.root = root
        self.basename = basename
        queue = DispatchQueue(label: "UnderlayRuntime.\(basename)Directory")
    }

    static func resolvedPath(for url: URL, within root: URL?) -> String? {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if let root {
            let base = root.resolvingSymlinksInPath().standardizedFileURL.path
            guard path.hasPrefix(base == "/" ? "/" : base + "/") else { return nil }
        }
        return path
    }

    func files() throws -> [(label: String, url: URL)] {
        let fm = FileManager.default
        let items: [URL]
        var missing = false
        do {
            items = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            items = []
            missing = true
        }
        let extensions = ["json5", "json", "jsonc"]
        var files: [(String, URL)] = []
        var paths = Set<String>()
        func watch(_ url: URL) {
            guard paths.count < 64, let path = Self.resolvedPath(for: url, within: root) else { return }
            paths.insert(path)
        }
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if extensions.contains(item.pathExtension.lowercased()) {
                files.append((item.lastPathComponent, item))
                watch(item)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      Self.resolvedPath(for: item, within: root) != nil {
                watch(item)
                for ext in extensions {
                    let name = "\(basename).\(ext)"
                    let file = item.appendingPathComponent(name)
                    if fm.fileExists(atPath: file.path) {
                        files.append(("\(item.lastPathComponent)/\(name)", file))
                        watch(file)
                        break
                    }
                }
            }
        }
        lock.withLock {
            children = paths
            refreshSources(rootMissing: missing)
        }
        return files
    }

    func startWatching(onChange: @escaping () -> Void) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        lock.withLock {
            self.onChange = onChange
            refreshSources()
        }
    }

    // Called with the lock held. Only register the resolved in-tree targets
    // that the loader would read, even when an editor uses symlinks.
    private func refreshSources(rootMissing: Bool = false) {
        guard onChange != nil else { return }
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        // The directory's own descriptor dies on deletion. Watch only its parent
        // until the folder returns, ignoring writes to sibling config files.
        let watchParent = rootMissing || !FileManager.default.fileExists(atPath: rootPath)
        let desired: Set<String> = watchParent
            ? [root.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path]
            : children.union([rootPath])
        for path in sources.keys where !desired.contains(path) {
            sources.removeValue(forKey: path)?.cancel()
        }
        for path in desired where sources[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib, .extend], queue: queue
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.withLock {
                    guard self.sources[path] === source else { return }
                    // An atomic save replaces the inode. Reopen it on the next scan.
                    if !source.data.intersection([.rename, .delete]).isEmpty {
                        self.sources.removeValue(forKey: path)?.cancel()
                    }
                    if watchParent && !FileManager.default.fileExists(atPath: self.root.path) { return }
                    self.scheduleReload()
                }
            }
            source.setCancelHandler { close(fd) }
            sources[path] = source
            source.resume()
        }
        // Catch a restore between enumeration and registration.
        if watchParent && FileManager.default.fileExists(atPath: root.path) { scheduleReload() }
    }

    private func scheduleReload() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let callback = self.lock.withLock { self.onChange }
            callback?()
        }
        debounce = work
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func stopWatching() {
        lock.withLock {
            debounce?.cancel()
            debounce = nil
            onChange = nil
            for source in sources.values { source.cancel() }
            sources.removeAll()
        }
    }

    deinit { stopWatching() }
}
