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

@Suite struct PackEngineTests {
    @Test func starterPacksResolve() throws {
        #expect(BuiltInPacks.all.count == 7)
        for source in BuiltInPacks.all {
            let pack = try PackCompiler.compile(data: Data(source.json5.utf8)).get()
            for fixture in PackCompiler.standardDisplayFixtures {
                for mode in PackMode.allCases {
                    let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                    #expect(!plan.panels.isEmpty)
                    for panel in plan.panels {
                        for placed in panel.widgets {
                            #expect(placed.rect.width >= 20, "Widget too narrow in \(source.id) [\(fixture.name)/\(mode.rawValue)]")
                            #expect(placed.rect.height >= 12, "Widget too short in \(source.id) [\(fixture.name)/\(mode.rawValue)]")
                        }
                    }
                    if mode == .compact {
                        #expect(!plan.requiredGroups.contains(.processes), "Compact \(source.id) should not require process scanning")
                    }
                    #expect(plan.resources.expandedLayers <= 1500)
                    #expect(plan.resources.plotTexels <= 512_000)
                    #expect(plan.resources.shapeAreaPx <= 4_000_000)
                    #expect(plan.resources.ownedRasterBytes <= 8 * 1024 * 1024)
                }
            }
        }
    }
    @Test func rejectsStringMetricInNumericAndMalformedTokens() throws {
        let source = try #require(BuiltInPacks.all.first)
        let badTokens = source.json5.replacingOccurrences(of: "tokens: {", with: "tokens: [1,2,3], _drop: {")
        if case .success = PackCompiler.compile(data: Data(badTokens.utf8)) { Issue.record("Expected tokens type error") }
        #expect(throws: PackValidationError.self) { try TextTemplate("{network.interface:pct0}") }
        let good = try TextTemplate("{network.interface:str}")
        #expect(good.render { _ in .string("en1") } == "en1")
    }
    @Test func rejectsUnknownKeyAndBadBinding() throws {
        let source = try #require(BuiltInPacks.all.first)
        let badKey = source.json5.replacingOccurrences(of: "color: '$ink'", with: "colr: '$ink'")
        if case .failure(let error) = PackCompiler.compile(data: Data(badKey.utf8)) {
            #expect(error.message.contains("did you mean 'color'"))
        } else { Issue.record("Expected unknown key error") }
        let badMetric = source.json5.replacingOccurrences(of: "bind: 'cpu.history'", with: "bind: 'memory.pressure'")
        if case .success = PackCompiler.compile(data: Data(badMetric.utf8)) { Issue.record("Expected metric kind error") }
    }
    @Test func safeTemplates() throws {
        let template = try TextTemplate("%s %@ %n {cpu.total:pct0}")
        #expect(template.render { _ in .number(0.5) } == "%s %@ %n 50%")
        #expect(throws: PackValidationError.self) { try TextTemplate("{cpu.totl}") }
    }
    @Test func limits() throws {
        if case .success = PackCompiler.compile(data: Data(repeating: 32, count: 256 * 1024 + 1)) { Issue.record("Expected file size error") }
        let source = try #require(BuiltInPacks.all.first)
        for text in [source.json5.replacingOccurrences(of: "columns: 240", with: "columns: 513"), String(repeating: "[", count: 14) + "0" + String(repeating: "]", count: 14)] {
            if case .success = PackCompiler.compile(data: Data(text.utf8)) { Issue.record("Expected validation error") }
        }
        let lowAlpha = source.json5.replacingOccurrences(of: "#eef1f6ff", with: "#eef1f640")
        let pack = try PackCompiler.compile(data: Data(lowAlpha.utf8)).get(), fixture = PackCompiler.standardDisplayFixtures[0]
        #expect(throws: PackValidationError.self) { try PackCompiler.resolveLayout(pack: pack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale) }
    }
    @Test func rejectsSymlinkEscape() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: PackValidationError.self) { try PackCompiler.loadPackFile(at: link, withinRoot: root) }
    }
    @Test func contrastWarning() throws {
        let source = try #require(BuiltInPacks.all.first)
        let text = source.json5.replacingOccurrences(of: "#eef1f6ff", with: "#181a1eff")
        let pack = try PackCompiler.compile(data: Data(text.utf8)).get(), fixture = PackCompiler.standardDisplayFixtures[0]
        let plan = try PackCompiler.resolveLayout(pack: pack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
        #expect(!plan.warnings.isEmpty)
    }
}
