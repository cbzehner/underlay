import Dispatch
import Foundation
import Testing
@testable import UnderlayRuntime

@Suite struct UnderlayRuntimeTests {
    @Test func defaultsAndParsing() {
        let defaults = UnderlayConfig()
        #expect(defaults.intervalAcMs == 2_000)
        #expect(defaults.intervalBatteryMs == 3_000)
        #expect(defaults.pauseOnLowPower && !defaults.hideInScreenCapture)
        #expect(defaults.builtInAssignment == .pack(id: "ricer", mode: .full))
        #expect(defaults.externalAssignment == .pack(id: "ricer", mode: .full))
        let parsed = UnderlayConfig.parse("""
            # comment
            interval_ac_ms = 20 # clamp
            interval_battery_ms = 999999
            pause_on_low_power = NO
            hide_in_screen_capture = 1
            layout.built-in = CANVAS
            layout.external = off
            layout.ab-cd = Horizon
            display.ef-01 = visor:full
            unknown = ignored
            interval_ac_ms = invalid
            display.external = invalid
            """)
        #expect(parsed.intervalAcMs == 500 && parsed.intervalBatteryMs == 120_000)
        #expect(!parsed.pauseOnLowPower && parsed.hideInScreenCapture)
        #expect(parsed.builtInAssignment == .pack(id: "ricer", mode: .full))
        #expect(parsed.externalAssignment == .off)
        #expect(parsed.displayAssignments["AB-CD"] == .pack(id: "ricer", mode: .compact))
        #expect(parsed.displayAssignments["EF-01"] == .pack(id: "visor", mode: .full))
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
        var config = UnderlayConfig(builtInAssignment: .off, externalAssignment: .pack(id: "visor", mode: .full), displayAssignments: [" z ": .off])
        config.setAssignment(.pack(id: "arena", mode: .compact), forDisplayUUID: " a ")
        #expect(config.resolveAssignment(displayUUID: " A ", isBuiltIn: true) == .pack(id: "arena", mode: .compact))
        #expect(config.resolveAssignment(displayUUID: nil, isBuiltIn: true) == .off)
        #expect(config.resolveAssignment(displayUUID: "missing", isBuiltIn: false) == .pack(id: "visor", mode: .full))
        let text = config.serialize()
        #expect(text.hasSuffix("\n"))
        #expect(text.range(of: "display.A =")!.lowerBound < text.range(of: "display.Z =")!.lowerBound)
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
        #expect(PowerPolicy.decide(state: state, config: config) == .active(intervalMs: 3_000, leewayMs: 500))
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
                    #expect(plan.resources.plotTexels <= 1_200_000)
                    #expect(plan.resources.shapeAreaPx <= 4_000_000)
                    #expect(plan.resources.ownedRasterBytes <= 24 * 1024 * 1024)
                }
            }
        }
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

    @Test func rejectsStringMetricInNumericAndMalformedTokens() throws {
        let malformedTokens = """
        {
          schemaVersion: 1, id: 't', name: 'T',
          tokens: [1, 2, 3],
          panels: { p: { widgets: [{ kind: 'text', text: 'HI', color: '#ffffff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """
        if case .failure(let err) = PackCompiler.compile(data: Data(malformedTokens.utf8)) {
            #expect(err.message == "tokens must be an object")
        } else { Issue.record("Expected tokens type error") }

        let stringInArc = """
        {
          schemaVersion: 1, id: 't', name: 'T',
          panels: { p: { widgets: [{ kind: 'arc', bind: 'network.interface', color: '#ffffff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """
        if case .success = PackCompiler.compile(data: Data(stringInArc.utf8)) {
            Issue.record("Expected string metric rejected in arc widget")
        }
        #expect(throws: PackValidationError.self) { try TextTemplate("{network.interface:pct0}") }
        let good = try TextTemplate("{network.interface:str}")
        #expect(good.render { _ in .string("en1") } == "en1")
    }

    @Test func safeTemplates() throws {
        let template = try TextTemplate("%s %@ %n {cpu.total:pct0}")
        #expect(template.render { _ in .number(0.5) } == "%s %@ %n 50%")
        let split = try TextTemplate("CPU {cpu.total:pct0}\t{cpu.busyCores:float1} of {cpu.coreCount:int} cores")
        #expect(split.render { $0 == .cpuTotal ? .number(0.25) : ($0 == .cpuBusyCores ? .number(4.0) : .number(16)) } == "CPU 25%\t4.0 of 16 cores")
        #expect(throws: PackValidationError.self) { try TextTemplate("{cpu.totl}") }
    }

    @Test func limits() throws {
        if case .success = PackCompiler.compile(data: Data(repeating: 32, count: 256 * 1024 + 1)) { Issue.record("Expected file size error") }
        let source = try #require(BuiltInPacks.all.first)
        for text in [source.json5.replacingOccurrences(of: "columns: 120", with: "columns: 513"), String(repeating: "[", count: 14) + "0" + String(repeating: "]", count: 14)] {
            if case .success = PackCompiler.compile(data: Data(text.utf8)) { Issue.record("Expected validation error") }
        }
        let lowAlpha = source.json5.replacingOccurrences(of: "#f2f4f8ff", with: "#f2f4f840")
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
        let text = source.json5.replacingOccurrences(of: "#f2f4f8ff", with: "#181a1eff")
        let pack = try PackCompiler.compile(data: Data(text.utf8)).get(), fixture = PackCompiler.standardDisplayFixtures[0]
        let plan = try PackCompiler.resolveLayout(pack: pack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
        #expect(!plan.warnings.isEmpty)
    }

    @Test func ruleEvaluatorHysteresisAndHold() throws {
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "flight")!.json5.utf8)).get()
        let eval = RuleEvaluator()
        let r1 = eval.evaluate(rules: pack.rules) { $0 == .cpuTotal ? .number(0.90) : .state("NORMAL") }
        #expect(r1.perPanel["scopeCpu"]?.chrome == .hazard)
        // Below 0.85 but above clearValue 0.75 -> stays active!
        let r2 = eval.evaluate(rules: pack.rules) { $0 == .cpuTotal ? .number(0.80) : .state("NORMAL") }
        #expect(r2.perPanel["scopeCpu"]?.chrome == .hazard)
        // At or below 0.75 -> clears!
        let r3 = eval.evaluate(rules: pack.rules) { $0 == .cpuTotal ? .number(0.70) : .state("NORMAL") }
        #expect(r3.perPanel["scopeCpu"] == nil)

        // State rule with holdTicks = 2 stays active for 2 ticks after leaving critical.
        let s1 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("CRITICAL") : .number(0.2) }
        #expect(s1.perPanel["coreBank"]?.chrome == .hazard)
        let s2 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("NORMAL") : .number(0.2) }
        #expect(s2.perPanel["coreBank"]?.chrome == .hazard)
        let s3 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("NORMAL") : .number(0.2) }
        #expect(s3.perPanel["coreBank"]?.chrome == .hazard)
        let s4 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("NORMAL") : .number(0.2) }
        #expect(s4.perPanel["coreBank"] == nil)
    }

    @Test func packStoreDuplicateAndLastGoodRetention() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PackStore(packsDirectory: dir.appendingPathComponent("packs"), sentinelDirectory: dir)
        #expect(store.allDescriptors().count == 7)
        let (dupID, url) = try store.duplicatePack(id: "ricer")
        #expect(dupID == "my-ricer")
        #expect(store.pack(id: dupID)?.isUserPack == true)
        // Corrupt the user pack on disk: last-known-good remains loaded and error is surfaced.
        try Data("{ invalid".utf8).write(to: url)
        store.reloadUserPacks()
        #expect(store.pack(id: dupID) != nil)
        #expect(store.lastErrorSummary() != nil)
        // Validly rename ID inside the file: old ID is removed cleanly (no ghost pack).
        let renamed = BuiltInPacks.source(id: "ricer")!.json5.replacingOccurrences(of: "id: 'ricer'", with: "\"id\":\"renamed-pack\"")
        try Data(renamed.utf8).write(to: url)
        store.reloadUserPacks()
        #expect(store.pack(id: dupID) == nil)
        #expect(store.pack(id: "renamed-pack")?.isUserPack == true)
        let (dup2, _) = try store.duplicatePack(id: "renamed-pack")
        #expect(dup2 == "my-renamed-pack")
        #expect(store.pack(id: dup2)?.isUserPack == true)
        // Boot sentinel roundtrip.
        #expect(!store.hadUncleanUserPackBoot())
        store.markLoadingUserPack()
        #expect(store.hadUncleanUserPackBoot())
        store.clearLoadingSentinel()
        #expect(!store.hadUncleanUserPackBoot())
    }
}
