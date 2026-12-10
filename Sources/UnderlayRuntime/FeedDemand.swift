import Darwin
import Foundation
import TelemetryCore

/// Demand-driven feed contract written atomically by `Underlay.app` to `~/.config/underlay/demand.json`.
/// External companion collectors (such as `underlay-feeds`) read this file so they only collect
/// optional feeds currently shown on active displays, while `Underlay.app` stays 100% network-free.
public struct FeedDemand: Equatable, Codable, Sendable {
    public static let schemaVersion = 1

    public var schemaVersion: Int
    public var updatedAtUnixSeconds: Double
    public var activeFeeds: [String]
    public var activeDisplayCount: Int
    public var isPeeking: Bool
    public var isPaused: Bool

    public init(
        updatedAtUnixSeconds: Double,
        activeFeeds: [String],
        activeDisplayCount: Int,
        isPeeking: Bool = false,
        isPaused: Bool = false
    ) {
        self.schemaVersion = Self.schemaVersion
        self.updatedAtUnixSeconds = updatedAtUnixSeconds
        self.activeFeeds = Array(Set(activeFeeds)).sorted()
        self.activeDisplayCount = max(0, activeDisplayCount)
        self.isPeeking = isPeeking
        self.isPaused = isPaused
    }

    /// Maps active telemetry capabilities into canonical optional local feed names.
    public static func activeFeeds(for capabilities: SampleCapabilities) -> [String] {
        var feeds: [String] = []
        if capabilities.contains(.codingAgents) { feeds.append("agent-events") }
        if capabilities.contains(.aiQuotas) { feeds.append("ai-quotas") }
        if capabilities.contains(.devPulse) { feeds.append("dev-pulse") }
        if capabilities.contains(.networkRoute) { feeds.append("net-rtt") }
        return feeds.sorted()
    }

    public func signature() -> String {
        "\(activeFeeds.joined(separator: ","))|\(activeDisplayCount)|\(isPeeking)|\(isPaused)"
    }
}

public enum FeedDemandStore {
    public static let filename = "demand.json"

    public static func defaultDemandURL(configURL: URL) -> URL {
        configURL.deletingLastPathComponent().appendingPathComponent(filename)
    }

    public static func encodeJSON(_ demand: FeedDemand) throws -> Data {
        let payload: [String: Any] = [
            "schemaVersion": demand.schemaVersion,
            "updatedAt": demand.updatedAtUnixSeconds,
            "activeFeeds": demand.activeFeeds,
            "activeDisplayCount": demand.activeDisplayCount,
            "isPeeking": demand.isPeeking,
            "isPaused": demand.isPaused,
        ]
        var data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        data.append(0x0A)
        return data
    }

    public static func parseJSON(_ data: Data) -> FeedDemand? {
        guard data.count <= HardenedFeedReader.maxFeedBytes,
              let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let version = root["schemaVersion"] as? Int, version == FeedDemand.schemaVersion,
              let updatedAt = root["updatedAt"] as? Double, updatedAt.isFinite,
              let activeFeeds = root["activeFeeds"] as? [String] else {
            return nil
        }
        let displays = (root["activeDisplayCount"] as? Int) ?? 0
        let peeking = (root["isPeeking"] as? Bool) ?? false
        let paused = (root["isPaused"] as? Bool) ?? false
        return FeedDemand(
            updatedAtUnixSeconds: updatedAt,
            activeFeeds: activeFeeds,
            activeDisplayCount: displays,
            isPeeking: peeking,
            isPaused: paused
        )
    }

    /// Writes `demand.json` atomically with `0600` mode using descriptor-relative `O_NOFOLLOW` I/O.
    public static func writeAtomically(_ demand: FeedDemand, to url: URL) throws {
        let dirURL = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let dirFd = open(dirURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard dirFd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
        }
        defer { close(dirFd) }

        let data = try encodeJSON(demand)
        let tmpName = ".demand-\(UUID().uuidString).tmp"
        let fd = openat(dirFd, tmpName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var renamed = false
        defer {
            if !renamed { _ = unlinkat(dirFd, tmpName, 0) }
        }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    written += n
                }
            }
            _ = fchmod(fd, 0o600)
            close(fd)
        } catch {
            close(fd)
            throw error
        }
        let targetName = url.lastPathComponent
        guard renameat(dirFd, tmpName, dirFd, targetName) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        renamed = true
    }
}
