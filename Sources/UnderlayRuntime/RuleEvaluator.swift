import Foundation

public struct EvaluatedRules: Equatable, Sendable {
    public var global: RuleOverride
    public var perPanel: [String: RuleOverride]
    public init(global: RuleOverride = RuleOverride(), perPanel: [String: RuleOverride] = [:]) {
        self.global = global
        self.perPanel = perPanel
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
}

public final class RuleEvaluator {
    private struct RuleState {
        var active = false
        var holdRemaining = 0
    }
    private var states: [RuleState] = []
    private var lastSampleMonotonicNs: UInt64?

    public init() {}

    public func reset() {
        states.removeAll()
        lastSampleMonotonicNs = nil
    }

    public func evaluate(rules: [CompiledRule], resolve: (MetricID) -> MetricValue) -> EvaluatedRules {
        evaluateInternal(rules: rules, advanceHold: true, resolve: resolve)
    }

    public func evaluate(rules: [CompiledRule], sampleMonotonicNs: UInt64, resolve: (MetricID) -> MetricValue) -> EvaluatedRules {
        let advanceHold: Bool
        if let prev = lastSampleMonotonicNs {
            advanceHold = sampleMonotonicNs != prev
        } else {
            advanceHold = true
        }
        lastSampleMonotonicNs = sampleMonotonicNs
        return evaluateInternal(rules: rules, advanceHold: advanceHold, resolve: resolve)
    }

    private func evaluateInternal(rules: [CompiledRule], advanceHold: Bool, resolve: (MetricID) -> MetricValue) -> EvaluatedRules {
        if states.count != rules.count {
            states = Array(repeating: RuleState(), count: rules.count)
        }
        var global = RuleOverride()
        var perPanel: [String: RuleOverride] = [:]

        for (i, rule) in rules.enumerated() {
            let value = resolve(rule.metric)
            let entered = matchesEnter(rule: rule, value: value)
            let cleared = matchesClear(rule: rule, value: value)
            if entered {
                states[i].active = true
                states[i].holdRemaining = rule.holdTicks
            } else if states[i].active {
                if advanceHold {
                    if states[i].holdRemaining > 0 {
                        states[i].holdRemaining -= 1
                    } else if cleared {
                        states[i].active = false
                    }
                } else if rule.holdTicks == 0 && cleared {
                    states[i].active = false
                }
            }
            guard states[i].active else { continue }
            if let scope = rule.scope {
                perPanel[scope] = merge(perPanel[scope] ?? RuleOverride(), with: rule.set)
            } else {
                global = merge(global, with: rule.set)
            }
        }
        return EvaluatedRules(global: global, perPanel: perPanel)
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
