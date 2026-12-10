public struct RuntimeState: Equatable, Sendable {
    public var isHidden: Bool
    public var isSleeping: Bool
    public var isScreenLocked: Bool
    public var isLowPowerMode: Bool
    public var isOnBattery: Bool
    public var allSurfacesOccluded: Bool
    public var hasActiveDisplays: Bool
    public var isPeeking: Bool

    public init(isHidden: Bool = false, isSleeping: Bool = false, isScreenLocked: Bool = false,
                isLowPowerMode: Bool = false, isOnBattery: Bool = false,
                allSurfacesOccluded: Bool = false, hasActiveDisplays: Bool = true,
                isPeeking: Bool = false) {
        self.isHidden = isHidden
        self.isSleeping = isSleeping
        self.isScreenLocked = isScreenLocked
        self.isLowPowerMode = isLowPowerMode
        self.isOnBattery = isOnBattery
        self.allSurfacesOccluded = allSurfacesOccluded
        self.hasActiveDisplays = hasActiveDisplays
        self.isPeeking = isPeeking
    }
}

public enum PauseReason: String, Equatable, Sendable {
    case hidden, sleeping, screenLocked, lowPowerMode, noActiveDisplays, occluded

    public var label: String {
        switch self {
        case .hidden: return "Hidden"
        case .sleeping: return "Sleeping"
        case .screenLocked: return "Screen locked"
        case .lowPowerMode: return "Low power mode"
        case .noActiveDisplays: return "No active displays"
        case .occluded: return "Occluded"
        }
    }
}

public enum ScheduleDecision: Equatable, Sendable {
    case active(intervalMs: Int, leewayMs: Int)
    case paused(PauseReason)
}

public enum PowerPolicy {
    public static func decide(state: RuntimeState, config: UnderlayConfig) -> ScheduleDecision {
        if state.isPeeking {
            if state.isSleeping { return .paused(.sleeping) }
            if state.isScreenLocked { return .paused(.screenLocked) }
            let interval = state.isOnBattery ? config.intervalBatteryMs : config.intervalAcMs
            return .active(intervalMs: interval, leewayMs: min(500, max(50, interval / 4)))
        }
        if state.isHidden { return .paused(.hidden) }
        if state.isSleeping { return .paused(.sleeping) }
        if state.isScreenLocked { return .paused(.screenLocked) }
        if state.isLowPowerMode && config.pauseOnLowPower { return .paused(.lowPowerMode) }
        if !state.hasActiveDisplays { return .paused(.noActiveDisplays) }
        if state.allSurfacesOccluded { return .paused(.occluded) }
        let interval = state.isOnBattery ? config.intervalBatteryMs : config.intervalAcMs
        return .active(intervalMs: interval, leewayMs: min(500, max(50, interval / 4)))
    }
}
