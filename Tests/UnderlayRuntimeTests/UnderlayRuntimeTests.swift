import Dispatch
import Foundation
import Testing
@testable import UnderlayRuntime

@Suite struct UnderlayRuntimeTests {
    @Test func defaultsAndParsing() {
        let defaults = UnderlayConfig()
        #expect(defaults.intervalAcMs == 2_000)
        #expect(defaults.intervalBatteryMs == 15_000)
        #expect(defaults.pauseOnLowPower && !defaults.hideInScreenCapture)
        #expect(defaults.builtInLayout == .horizon && defaults.externalLayout == .horizon)
        let parsed = UnderlayConfig.parse("""
            # comment
            interval_ac_ms = 20 # clamp
            interval_battery_ms = 999999
            pause_on_low_power = NO
            hide_in_screen_capture = 1
            layout.built-in = CANVAS
            layout.external = off
            layout.ab-cd = Horizon
            unknown = ignored
            interval_ac_ms = invalid
            layout.external = invalid
            """)
        #expect(parsed.intervalAcMs == 500 && parsed.intervalBatteryMs == 120_000)
        #expect(!parsed.pauseOnLowPower && parsed.hideInScreenCapture)
        #expect(parsed.builtInLayout == .canvas && parsed.externalLayout == .off)
        #expect(parsed.displayLayouts["AB-CD"] == .horizon)
        #expect(UnderlayConfig(intervalAcMs: 100_000, intervalBatteryMs: 1).intervalAcMs == 60_000)
        #expect(UnderlayConfig(intervalBatteryMs: 1).intervalBatteryMs == 2_000)
        for value in ["true", "1", "yes"] {
            #expect(UnderlayConfig.parse("hide_in_screen_capture = \(value)").hideInScreenCapture)
        }
        for value in ["false", "0", "no"] {
            #expect(!UnderlayConfig.parse("pause_on_low_power = \(value)").pauseOnLowPower)
        }
    }

    @Test func serializationAndResolution() {
        var config = UnderlayConfig(builtInLayout: .off, externalLayout: .canvas, displayLayouts: [" z ": .off])
        config.setLayout(.horizon, forDisplayUUID: " a ")
        #expect(config.resolveLayout(displayUUID: " A ", isBuiltIn: true) == .horizon)
        #expect(config.resolveLayout(displayUUID: nil, isBuiltIn: true) == .off)
        #expect(config.resolveLayout(displayUUID: "missing", isBuiltIn: false) == .canvas)
        let text = config.serialize()
        #expect(text.hasSuffix("\n"))
        #expect(text.range(of: "layout.A =")!.lowerBound < text.range(of: "layout.Z =")!.lowerBound)
        #expect(UnderlayConfig.parse(text) == config)
    }

    @Test func configPaths() {
        let home = URL(fileURLWithPath: "/tmp/underlay-home")
        #expect(UnderlayConfig.defaultConfigURL(environment: ["UNDERLAY_CONFIG": "~/custom", "XDG_CONFIG_HOME": "/tmp/xdg"], homeDirectory: home).path == "/tmp/underlay-home/custom")
        #expect(UnderlayConfig.defaultConfigURL(environment: ["UNDERLAY_CONFIG": "/tmp/custom"], homeDirectory: home).path == "/tmp/custom")
        #expect(UnderlayConfig.defaultConfigURL(environment: ["UNDERLAY_CONFIG": "", "XDG_CONFIG_HOME": "/tmp/xdg"], homeDirectory: home).path == "/tmp/xdg/underlay/config")
        #expect(UnderlayConfig.defaultConfigURL(environment: [:], homeDirectory: home).path == "/tmp/underlay-home/.config/underlay/config")
    }

    @Test func atomicSaveAndWatch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nested/config")
        let initial = UnderlayConfig()
        try initial.saveAtomically(to: url)
        #expect(UnderlayConfig.load(from: url) == initial)
        let delivered = DispatchSemaphore(value: 0)
        let watcher = ConfigDirectoryWatcher(configURL: url) { config in
            if config.intervalAcMs == 3_000 { delivered.signal() }
        }
        watcher.start()
        defer { watcher.stop() }
        let changed = UnderlayConfig(intervalAcMs: 3_000)
        try changed.saveAtomically(to: url)
        #expect(delivered.wait(timeout: .now() + 2) == .success)
        #expect(UnderlayConfig.load(from: url) == changed)
    }

    @Test func powerPriorityAndCadence() {
        let config = UnderlayConfig()
        var state = RuntimeState(isHidden: true, isSleeping: true, isScreenLocked: true,
                                 isLowPowerMode: true, allSurfacesOccluded: true, hasActiveDisplays: false)
        #expect(PowerPolicy.decide(state: state, config: config) == .paused(.hidden))
        state.isHidden = false
        #expect(PowerPolicy.decide(state: state, config: config) == .paused(.sleeping))
        state.isSleeping = false
        #expect(PowerPolicy.decide(state: state, config: config) == .paused(.screenLocked))
        state.isScreenLocked = false
        #expect(PowerPolicy.decide(state: state, config: config) == .paused(.lowPowerMode))
        #expect(PowerPolicy.decide(state: state, config: UnderlayConfig(pauseOnLowPower: false)) == .paused(.noActiveDisplays))
        state.isLowPowerMode = false
        #expect(PowerPolicy.decide(state: state, config: config) == .paused(.noActiveDisplays))
        state.hasActiveDisplays = true
        #expect(PowerPolicy.decide(state: state, config: config) == .paused(.occluded))
        state.allSurfacesOccluded = false
        #expect(PowerPolicy.decide(state: state, config: config) == .active(intervalMs: 2_000, leewayMs: 500))
        state.isOnBattery = true
        #expect(PowerPolicy.decide(state: state, config: config) == .active(intervalMs: 15_000, leewayMs: 500))
        #expect(PowerPolicy.decide(state: RuntimeState(), config: UnderlayConfig(intervalAcMs: 500)) == .active(intervalMs: 500, leewayMs: 125))
    }
}
