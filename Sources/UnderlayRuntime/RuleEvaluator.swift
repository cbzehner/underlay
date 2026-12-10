import Foundation

public struct EvaluatedRules: Equatable, Sendable {
    public struct VisualState: Equatable, Sendable {
        public var global: RuleOverride
        public var perPanel: [String: RuleOverride]
        public var panelAttention: [String: AttentionLevel]
        public var maxAttention: AttentionLevel
    }

    public var global: RuleOverride
    public var perPanel: [String: RuleOverride]
    public var provenance: [RuleProvenance]
    public var panelAttention: [String: AttentionLevel]
    public var maxAttention: AttentionLevel

    public var visualState: VisualState {
        VisualState(global: global, perPanel: perPanel, panelAttention: panelAttention, maxAttention: maxAttention)
    }

    public init(
        global: RuleOverride = RuleOverride(),
        perPanel: [String: RuleOverride] = [:],
        provenance: [RuleProvenance] = [],
        panelAttention: [String: AttentionLevel] = [:],
        maxAttention: AttentionLevel = .nominal
    ) {
        self.global = global
        self.perPanel = perPanel
        self.provenance = provenance
        self.panelAttention = panelAttention
        self.maxAttention = maxAttention
    }

    public func effectivePanel(_ panel: CompiledPanel) -> CompiledPanel {
        var out = panel
        func apply(_ o: RuleOverride) {
            if let a = o.accent { out.accent = a }
            if let b = o.border { out.border = b }
            if let s = o.scrim { out.scrim = s }
            if let c = o.chrome { out.chrome = c }
        }
        apply(global)
        if let scoped = perPanel[panel.id] { apply(scoped) }
        return out
    }

    public func attention(for panelID: String) -> AttentionLevel {
        var level = panelAttention[panelID] ?? .nominal
        if global != RuleOverride() {
            let globalMax = provenance
                .filter { $0.panelID == nil }
                .map(\.attentionLevel)
                .max() ?? .notice
            level = max(level, globalMax)
        }
        return level
    }

    public func provenance(for panelID: String) -> [RuleProvenance] {
        provenance.filter { $0.panelID == nil || $0.panelID == panelID }
    }
}

public final class RuleEvaluator {
    private struct RuleState {
        var active = false
        var holdRemaining = 0
        var onsetMonotonicNs: UInt64 = 0
        var onsetWallUnixSeconds: Double?
        var onsetObservedAfterResume = false
        var consecutiveSamples = 0
        var lastTriggerValueSummary = "--"
    }
    private var states: [RuleState] = []
    private var lastRules: [CompiledRule] = []
    private var lastSampleMonotonicNs: UInt64?

    public init() {}

    public func reset() {
        states.removeAll()
        lastRules.removeAll()
        lastSampleMonotonicNs = nil
    }

    public func evaluate(rules: [CompiledRule], resolve: (MetricID) -> MetricValue) -> EvaluatedRules {
        evaluateInternal(
            rules: rules,
            advanceHold: true,
            sampleMonotonicNs: 0,
            wallUnixSeconds: nil,
            isPostPauseResume: false,
            resolve: resolve
        )
    }

    public func evaluate(rules: [CompiledRule], sampleMonotonicNs: UInt64, resolve: (MetricID) -> MetricValue) -> EvaluatedRules {
        evaluate(
            rules: rules,
            sampleMonotonicNs: sampleMonotonicNs,
            wallUnixSeconds: nil,
            isPostPauseResume: false,
            resolve: resolve
        )
    }

    public func evaluate(
        rules: [CompiledRule],
        sampleMonotonicNs: UInt64,
        wallUnixSeconds: Double?,
        isPostPauseResume: Bool = false,
        expireHolds: Bool = false,
        observedGroups: MetricGroup? = nil,
        resolve: (MetricID) -> MetricValue
    ) -> EvaluatedRules {
        let advanceHold: Bool
        if let prev = lastSampleMonotonicNs {
            advanceHold = sampleMonotonicNs != prev
        } else {
            advanceHold = true
        }
        lastSampleMonotonicNs = sampleMonotonicNs
        return evaluateInternal(
            rules: rules,
            advanceHold: advanceHold,
            sampleMonotonicNs: sampleMonotonicNs,
            wallUnixSeconds: wallUnixSeconds,
            isPostPauseResume: isPostPauseResume,
            expireHolds: expireHolds,
            observedGroups: observedGroups,
            resolve: resolve
        )
    }

    private func evaluateInternal(
        rules: [CompiledRule],
        advanceHold: Bool,
        sampleMonotonicNs: UInt64,
        wallUnixSeconds: Double?,
        isPostPauseResume: Bool,
        expireHolds: Bool = false,
        observedGroups: MetricGroup? = nil,
        resolve: (MetricID) -> MetricValue
    ) -> EvaluatedRules {
        if states.count != rules.count || lastRules != rules {
            states = Array(repeating: RuleState(), count: rules.count)
            lastRules = rules
        }
        var global = RuleOverride()
        var perPanel: [String: RuleOverride] = [:]
        var provenance: [RuleProvenance] = []
        var panelAttention: [String: AttentionLevel] = [:]
        var maxAttention: AttentionLevel = .nominal

        for (i, rule) in rules.enumerated() {
            // For partial occluded Sentinel probes, leave unsampled-domain rule states untouched.
            if let observedGroups, !observedGroups.isSuperset(of: rule.metric.group) {
                if states[i].active {
                    if let scope = rule.scope {
                        perPanel[scope] = merge(perPanel[scope] ?? RuleOverride(), with: rule.set)
                    } else {
                        global = merge(global, with: rule.set)
                    }
                    let level = Self.attentionLevel(for: rule)
                    maxAttention = max(maxAttention, level)
                    if let scope = rule.scope {
                        panelAttention[scope] = max(panelAttention[scope] ?? .nominal, level)
                    }
                    provenance.append(RuleProvenance(
                        panelID: rule.scope,
                        metric: rule.metric,
                        op: rule.op,
                        thresholdSummary: Self.formatThreshold(for: rule),
                        triggerValueSummary: states[i].lastTriggerValueSummary,
                        attentionLevel: level,
                        onsetMonotonicNs: states[i].onsetMonotonicNs,
                        onsetWallUnixSeconds: states[i].onsetWallUnixSeconds,
                        onsetObservedAfterResume: states[i].onsetObservedAfterResume,
                        consecutiveSamples: states[i].consecutiveSamples,
                        holdRemaining: states[i].holdRemaining
                    ))
                }
                continue
            }

            let value = resolve(rule.metric)
            let entered = matchesEnter(rule: rule, value: value)
            let cleared = matchesClear(rule: rule, value: value)
            let valueText = Self.formatMetricValue(metric: rule.metric, value: value)

            if (isPostPauseResume || expireHolds) && states[i].active && !entered {
                // Expire pre-pause hold ticks so conditions that resolved while paused do not flash on resume.
                states[i].holdRemaining = 0
            }

            if entered {
                if !states[i].active {
                    states[i].active = true
                    states[i].onsetMonotonicNs = sampleMonotonicNs
                    states[i].onsetWallUnixSeconds = wallUnixSeconds
                    states[i].onsetObservedAfterResume = isPostPauseResume
                    states[i].consecutiveSamples = 1
                } else if advanceHold {
                    states[i].consecutiveSamples += 1
                }
                states[i].holdRemaining = rule.holdTicks
                states[i].lastTriggerValueSummary = valueText
            } else if states[i].active {
                if advanceHold {
                    if states[i].holdRemaining > 0 {
                        states[i].holdRemaining -= 1
                        states[i].consecutiveSamples += 1
                    } else if cleared {
                        states[i] = RuleState()
                    } else {
                        states[i].consecutiveSamples += 1
                        states[i].lastTriggerValueSummary = valueText
                    }
                } else if rule.holdTicks == 0 && cleared {
                    states[i] = RuleState()
                }
            }
            guard states[i].active else { continue }
            if let scope = rule.scope {
                perPanel[scope] = merge(perPanel[scope] ?? RuleOverride(), with: rule.set)
            } else {
                global = merge(global, with: rule.set)
            }
            let level = Self.attentionLevel(for: rule)
            maxAttention = max(maxAttention, level)
            if let scope = rule.scope {
                panelAttention[scope] = max(panelAttention[scope] ?? .nominal, level)
            }
            provenance.append(RuleProvenance(
                panelID: rule.scope,
                metric: rule.metric,
                op: rule.op,
                thresholdSummary: Self.formatThreshold(for: rule),
                triggerValueSummary: states[i].lastTriggerValueSummary,
                attentionLevel: level,
                onsetMonotonicNs: states[i].onsetMonotonicNs,
                onsetWallUnixSeconds: states[i].onsetWallUnixSeconds,
                onsetObservedAfterResume: states[i].onsetObservedAfterResume,
                consecutiveSamples: states[i].consecutiveSamples,
                holdRemaining: states[i].holdRemaining
            ))
        }
        return EvaluatedRules(
            global: global,
            perPanel: perPanel,
            provenance: provenance,
            panelAttention: panelAttention,
            maxAttention: maxAttention
        )
    }

    public static func attentionLevel(for rule: CompiledRule) -> AttentionLevel {
        if rule.set.chrome == .hazard { return .needsYou }
        if let state = rule.stateValue?.lowercased() {
            switch (rule.metric, state) {
            case (.memoryPressure, "critical"),
                 (.powerThermalState, "serious"), (.powerThermalState, "critical"),
                 (.procSentinelState, "runaway"),
                 (.diskHeadroomState, "critical"),
                 (.aiQuotaState, "critical"),
                 (.netLinkState, "offline"),
                 (.procAgentState, "stalled"), (.procAgentState, "approval"), (.procAgentState, "error"),
                 (.netEgressState, "anomaly"):
                return .needsYou
            default:
                return .notice
            }
        }
        if rule.metric == .cpuTotal, let threshold = rule.numericValue, threshold >= 0.80,
           rule.op == .gt || rule.op == .gte {
            return .needsYou
        }
        return .notice
    }

    private static func formatThreshold(for rule: CompiledRule) -> String {
        let opSym: String
        switch rule.op {
        case .gt: opSym = ">"
        case .gte: opSym = ">="
        case .lt: opSym = "<"
        case .lte: opSym = "<="
        case .eq: opSym = "="
        }
        if let state = rule.stateValue {
            return "\(opSym) \(state.lowercased())"
        }
        if let num = rule.numericValue {
            return "\(opSym) \(formatNumber(metric: rule.metric, value: num))"
        }
        return opSym
    }

    private static func formatMetricValue(metric: MetricID, value: MetricValue) -> String {
        switch value {
        case .state(let s): return s
        case .string(let s): return s
        case .unavailable: return "--"
        case .number(let n): return formatNumber(metric: metric, value: n)
        }
    }

    private static func formatNumber(metric: MetricID, value: Double) -> String {
        switch metric {
        case .cpuTotal, .cpuUser, .cpuSystem, .memoryUsedFraction, .diskUsedFraction,
             .diskFreeFraction, .diskAvailableFraction, .powerBatteryFraction,
             .powerBatteryHealth, .aiMaxUsedFraction, .aiCacheHitFraction, .netLossFraction:
            let pct = formatFixed(value * 100, digits: 0)
            return pct == "--" ? "--" : pct + "%"
        default:
            return formatFixed(value, digits: value == value.rounded() ? 0 : 1)
        }
    }

    private func matchesEnter(rule: CompiledRule, value: MetricValue) -> Bool {
        switch value {
        case .state(let s):
            guard let target = rule.stateValue else { return false }
            return s.lowercased() == target.lowercased()
        case .number(let n):
            guard let target = rule.numericValue else { return false }
            switch rule.op {
            case .gt: return n > target
            case .gte: return n >= target
            case .lt: return n < target
            case .lte: return n <= target
            case .eq: return abs(n - target) < 1e-6
            }
        case .string, .unavailable:
            return false
        }
    }

    private func matchesClear(rule: CompiledRule, value: MetricValue) -> Bool {
        if case .unavailable = value { return true }
        if let clear = rule.clearNumericValue, case .number(let n) = value {
            switch rule.op {
            case .gt, .gte: return n <= clear
            case .lt, .lte: return n >= clear
            case .eq: return abs(n - clear) >= 1e-6
            }
        }
        return !matchesEnter(rule: rule, value: value)
    }

    private func merge(_ base: RuleOverride, with next: RuleOverride) -> RuleOverride {
        RuleOverride(
            accent: next.accent ?? base.accent,
            border: next.border ?? base.border,
            scrim: next.scrim ?? base.scrim,
            chrome: next.chrome ?? base.chrome
        )
    }
}
