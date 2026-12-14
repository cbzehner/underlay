import Darwin
import Foundation
import TelemetryCore

/// On-demand diagnostics shared by Settings and the CLI. No collectors are started.
public enum LocalFeed: CaseIterable {
    case agents, quotas, builds, latency

    public var filename: String {
        switch self {
        case .agents: return DarwinAgentEventFeedProbe.feedFilename
        case .quotas: return DarwinAIQuotaProbe.feedFilename
        case .builds: return DarwinDevPulseFeedProbe.feedFilename
        case .latency: return DarwinNetworkRouteProbe.rttFeedFilename
        }
    }

    public enum DirectoryStatus: String {
        case ok, missing, symlinkRejected, notDirectory, permissionDenied, ioError
    }

    public static func directoryStatus(at url: URL) -> DirectoryStatus {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            switch errno {
            case ENOENT: return .missing
            case EACCES, EPERM: return .permissionDenied
            case ENOTDIR: return .notDirectory
            default: return .ioError
            }
        }
        if (info.st_mode & S_IFMT) == S_IFLNK { return .symlinkRejected }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .notDirectory }
        guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              access(url.path, R_OK | X_OK) == 0 else { return .permissionDenied }
        return .ok
    }

    public struct Report {
        public enum Status: String {
            case live, stale, missing, invalid, permissionDenied, tooLarge, ioError
        }
        public let status: Status
        public var bytes: Int?
        public var reason: String?
    }

    public func inspect(in directory: URL, now: Double = Date().timeIntervalSince1970) -> Report {
        switch HardenedFeedReader.read(directoryPath: directory.path, filename: filename) {
        case .data(let data, _):
            do {
                let freshness: SampleFreshness
                switch self {
                case .agents:
                    let raw = try CodingAgentProbeLogic.parseAgentEventFeed(data: data).get()
                    freshness = CodingAgentProbeLogic.evaluateAgentEventFeed(sample: .loaded(raw), wallUnixSeconds: now).freshness
                case .quotas:
                    let raw = try AIQuotaProbeLogic.parse(data: data).get()
                    freshness = AIQuotaProbeLogic.buildSnapshot(raw: .loaded(raw), monotonicNs: 0, wallUnixSeconds: now).status.freshness
                case .builds:
                    let raw = try DevPulseProbeLogic.parseFeed(data: data).get()
                    freshness = DevPulseProbeLogic.evaluateFeed(sample: .loaded(raw), wallUnixSeconds: now).freshness
                case .latency:
                    let raw = try NetworkRouteProbeLogic.parseRTTFeed(data: data).get()
                    freshness = NetworkRouteProbeLogic.evaluateRTT(sample: .loaded(raw), wallUnixSeconds: now).freshness
                }
                return Report(status: freshness == .live ? .live : .stale, bytes: data.count)
            } catch {
                return Report(status: .invalid, bytes: data.count, reason: error.localizedDescription)
            }
        case .missing: return Report(status: .missing)
        case .permissionDenied(let reason): return Report(status: .permissionDenied, reason: reason)
        case .tooLarge: return Report(status: .tooLarge, reason: "Exceeds 64 KiB limit")
        case .ioError(let code): return Report(status: .ioError, reason: String(cString: strerror(code)))
        case .unchanged: return Report(status: .live)
        }
    }
}
