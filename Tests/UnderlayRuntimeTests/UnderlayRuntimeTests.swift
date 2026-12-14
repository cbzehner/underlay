import Dispatch
import Foundation
import TelemetryCore
import Testing
@testable import UnderlayRuntime

@Suite struct UnderlayRuntimeTests {
    @Test func defaultsAndParsing() {
        let defaults = UnderlayConfig()
        #expect(defaults.intervalAcMs == 2_000)
        #expect(defaults.intervalBatteryMs == 3_000)
        #expect(defaults.pauseOnLowPower && !defaults.hideInScreenCapture && defaults.quietMode)
        #expect(defaults.builtInAssignment == .pack(id: "workstation", mode: .full))
        #expect(defaults.externalAssignment == .pack(id: "workstation", mode: .full))
        #expect(defaults.themeSpec == .fixed("terminal"))
        let parsed = UnderlayConfig.parse("""
            # comment
            interval_ac_ms = 20 # clamp
            interval_battery_ms = 999999
            pause_on_low_power = NO
            hide_in_screen_capture = 1
            quiet_mode = false
            theme = bladerunner
            layout.built-in = CANVAS
            layout.external = off
            layout.ab-cd = Horizon
            display.ef-01 = netwatch:full
            unknown = ignored
            interval_ac_ms = invalid
            display.external = invalid
            """)
        #expect(parsed.intervalAcMs == 500 && parsed.intervalBatteryMs == 120_000)
        #expect(!parsed.pauseOnLowPower && parsed.hideInScreenCapture && !parsed.quietMode)
        #expect(parsed.themeSpec == .fixed("bladerunner"))
        #expect(parsed.builtInAssignment == .pack(id: "overview", mode: .full))
        #expect(parsed.externalAssignment == .off)
        #expect(parsed.displayAssignments["AB-CD"] == .pack(id: "overview", mode: .compact))
        #expect(parsed.displayAssignments["EF-01"] == .pack(id: "netwatch", mode: .full))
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
        var config = UnderlayConfig(themeSpec: .fixed("quake"), builtInAssignment: .off, externalAssignment: .pack(id: "netwatch", mode: .full), displayAssignments: [" z ": .off])
        config.setAssignment(.pack(id: "vitals", mode: .compact), forDisplayUUID: " a ")
        #expect(config.resolveAssignment(displayUUID: " A ", isBuiltIn: true) == .pack(id: "vitals", mode: .compact))
        #expect(config.resolveAssignment(displayUUID: nil, isBuiltIn: true) == .off)
        #expect(config.resolveAssignment(displayUUID: "missing", isBuiltIn: false) == .pack(id: "netwatch", mode: .full))
        let text = config.serialize()
        #expect(text.hasSuffix("\n"))
        #expect(text.contains("theme = quake"))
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
        #expect(BuiltInPacks.all.count == 4)
        #expect(PackTheme.all.count == 8)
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

    @Test func workstationKeepsAgentsFirstAndTheMapSecondary() throws {
        let pack = try PackCompiler.compileTarget("builtin:workstation")
        for display in PackCompiler.standardDisplayFixtures {
            for hidden: Set<String> in [[], ["aiQuotas"]] {
                let plan = try PackCompiler.resolveLayout(
                    pack: pack, mode: .full, displaySize: display.size, visibleRect: display.visibleRect,
                    backingScale: display.backingScale, hiddenPanels: hidden
                )
                let agents = try #require(plan.panels.first { $0.panel.id == "agents" })
                let atlas = try #require(plan.panels.first { $0.panel.id == "egressAtlas" })
                let builds = try #require(plan.panels.first { $0.panel.id == "devPulse" })
                #expect(agents.rect.y < atlas.rect.y)
                #expect(agents.rect.width * agents.rect.height > atlas.rect.width * atlas.rect.height)
                #expect(builds.widgets.contains { $0.widget.kind == .table })
                #expect(plan.panels.count == 9 - hidden.count)
                #expect(!PackCompiler.exceedsAggregateBudget(plan.resources))
            }
        }
    }

    @Test func rejectsUnknownKeyAndBadBinding() throws {
        let source = try #require(BuiltInPacks.source(id: "overview"))
        let badKey = source.json5.replacingOccurrences(of: "color: '$ok'", with: "colr: '$ok'")
        if case .failure(let error) = PackCompiler.compile(data: Data(badKey.utf8)) {
            #expect(error.message.contains("did you mean 'color'"))
        } else { Issue.record("Expected unknown key error") }
        let badMetric = """
        {
          schemaVersion: 1, id: 'bad-bind', name: 'Bad Bind',
          panels: { p: { widgets: [{ kind: 'dotPlot', bind: 'memory.pressure', color: '#ffffff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """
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
        let source = try #require(BuiltInPacks.source(id: "overview"))
        let tooWideCols = """
        {
          schemaVersion: 1, id: 'too-wide', name: 'Too Wide',
          panels: { p: { widgets: [{ kind: 'dotPlot', bind: 'cpu.history', columns: 513, color: '#ffffff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """
        for text in [tooWideCols, String(repeating: "[", count: 14) + "0" + String(repeating: "]", count: 14)] {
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
        let source = try #require(BuiltInPacks.source(id: "overview"))
        let text = source.json5.replacingOccurrences(of: "#f2f4f8ff", with: "#181a1eff")
        let pack = try PackCompiler.compile(data: Data(text.utf8)).get(), fixture = PackCompiler.standardDisplayFixtures[0]
        let plan = try PackCompiler.resolveLayout(pack: pack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
        #expect(!plan.warnings.isEmpty)
    }

    @Test func ruleEvaluatorHysteresisAndHold() throws {
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let eval = RuleEvaluator()
        let r1 = eval.evaluate(rules: pack.rules) { $0 == .cpuTotal ? .number(0.85) : .state("NORMAL") }
        #expect(r1.perPanel["cpu"] != nil)
        // Below 0.80 but above clearValue 0.70 -> stays active!
        let r2 = eval.evaluate(rules: pack.rules) { $0 == .cpuTotal ? .number(0.75) : .state("NORMAL") }
        #expect(r2.perPanel["cpu"] != nil)
        // At or below 0.70 -> clears!
        let r3 = eval.evaluate(rules: pack.rules) { $0 == .cpuTotal ? .number(0.65) : .state("NORMAL") }
        #expect(r3.perPanel["cpu"] == nil)

        // State rule with holdTicks = 2 stays active for 2 ticks after leaving critical.
        let s1 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("CRITICAL") : .number(0.2) }
        #expect(s1.perPanel["memDisk"] != nil)
        let s2 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("NORMAL") : .number(0.2) }
        #expect(s2.perPanel["memDisk"] != nil)
        let s3 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("NORMAL") : .number(0.2) }
        #expect(s3.perPanel["memDisk"] != nil)
        let s4 = eval.evaluate(rules: pack.rules) { $0 == .memoryPressure ? .state("NORMAL") : .number(0.2) }
        #expect(s4.perPanel["memDisk"] == nil)
    }

    @Test func packStoreDuplicateAndLastGoodRetention() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PackStore(packsDirectory: dir.appendingPathComponent("packs"), sentinelDirectory: dir)
        #expect(store.allDescriptors().count == BuiltInPacks.all.count)
        let (dupID, url) = try store.duplicatePack(id: "overview")
        #expect(dupID == "my-overview")
        #expect(store.pack(id: dupID)?.isUserPack == true)
        // Corrupt the user pack on disk: last-known-good remains loaded and error is surfaced.
        try Data("{ invalid".utf8).write(to: url)
        store.reloadUserPacks()
        #expect(store.pack(id: dupID) != nil)
        #expect(store.lastErrorSummary() != nil)
        // Validly rename ID inside the file: old ID is removed cleanly (no ghost pack).
        let renamed = BuiltInPacks.source(id: "overview")!.json5.replacingOccurrences(of: "id: 'overview'", with: "\"id\":\"renamed-pack\"")
        try Data(renamed.utf8).write(to: url)
        store.reloadUserPacks()
        #expect(store.pack(id: dupID) == nil)
        #expect(store.pack(id: "renamed-pack")?.isUserPack == true)
        let (dup2, _) = try store.duplicatePack(id: "renamed-pack")
        #expect(dup2 == "my-renamed-pack")
        #expect(store.pack(id: dup2)?.isUserPack == true)
        // Switching theme updates built-in view chrome and tokens cleanly.
        #expect(store.pack(id: "workstation")?.pack.panels["cpu"]?.chrome == .box)
        store.setTheme(PackTheme.theme(for: .bladerunner))
        #expect(store.pack(id: "workstation")?.pack.panels["cpu"]?.chrome == .chamfer)
        store.setTheme(PackTheme.theme(for: .quake))
        #expect(store.pack(id: "workstation")?.pack.panels["cpu"]?.chrome == .brackets)
        // User pack omitting local tokens inherits active theme tokens AND duplicates cleanly.
        let inheritedURL = dir.appendingPathComponent("packs/inherited.json5")
        try Data("""
        {
          schemaVersion: 1, id: 'inherited', name: 'Inherited',
          panels: { p: { module: 'devPorts', accent: '$sky' } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8).write(to: inheritedURL)
        store.reloadUserPacks()
        #expect(store.pack(id: "inherited")?.isUserPack == true)
        let (dupInherited, _) = try store.duplicatePack(id: "inherited")
        #expect(dupInherited == "my-inherited" && store.pack(id: dupInherited)?.isUserPack == true)
        // Duplicating a built-in view inherits the active theme and follows later theme changes.
        store.setTheme(PackTheme.theme(for: .bladerunner))
        let (dupWS, dupWSURL) = try store.duplicatePack(id: "workstation")
        #expect(dupWS == "my-workstation")
        #expect(store.pack(id: dupWS)?.pack.panels["cpu"]?.chrome == .chamfer)
        #expect(store.pack(id: dupWS)?.pack.panels["cpu"]?.accent == RGBA8(hex: "#22d3eeff"))
        store.setTheme(PackTheme.theme(for: .quake))
        #expect(store.pack(id: dupWS)?.pack.panels["cpu"]?.chrome == .brackets)
        #expect(store.pack(id: dupWS)?.pack.panels["cpu"]?.accent == RGBA8(hex: "#e8a848ff"))
        // User pack declaring its own token color keeps that custom color under any active theme, including when duplicated.
        let customTokenURL = dir.appendingPathComponent("packs/custom-tok.json5")
        try Data("""
        {
          schemaVersion: 1, id: 'custom-tok', name: 'Custom Tok',
          tokens: { ok: '#112233ff' },
          panels: { p: { module: 'cpu', accent: '$ok' } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8).write(to: customTokenURL)
        store.reloadUserPacks()
        #expect(store.pack(id: "custom-tok")?.pack.panels["p"]?.accent == RGBA8(hex: "#112233ff"))
        let (dupCustom, _) = try store.duplicatePack(id: "custom-tok")
        #expect(dupCustom == "my-custom-tok")
        #expect(store.pack(id: dupCustom)?.pack.panels["p"]?.accent == RGBA8(hex: "#112233ff"))
        #expect(store.pack(id: dupCustom)?.pack.panels["p"]?.chrome == .brackets)
        // CLI compileTarget matches PackStore semantics: built-ins override fallback tokens; custom files preserve explicit tokens and inherit omitted ones from the requested or default theme.
        let cliBuiltInDefault = try PackCompiler.compileTarget("builtin:workstation")
        #expect(cliBuiltInDefault.panels["cpu"]?.chrome == .box)
        #expect(cliBuiltInDefault.panels["cpu"]?.accent == RGBA8(hex: "#4ade80ff"))
        let cliBuiltInBR = try PackCompiler.compileTarget("builtin:workstation", theme: PackTheme.theme(for: .bladerunner))
        #expect(cliBuiltInBR.panels["cpu"]?.chrome == .chamfer)
        #expect(cliBuiltInBR.panels["cpu"]?.accent == RGBA8(hex: "#22d3eeff"))
        let cliDupDefault = try PackCompiler.compileTarget(dupWSURL.path)
        #expect(cliDupDefault.panels["cpu"]?.chrome == .box)
        #expect(cliDupDefault.panels["cpu"]?.accent == RGBA8(hex: "#4ade80ff"))
        let cliDupBR = try PackCompiler.compileTarget(dupWSURL.path, theme: PackTheme.theme(for: .bladerunner))
        #expect(cliDupBR.panels["cpu"]?.chrome == .chamfer)
        #expect(cliDupBR.panels["cpu"]?.accent == RGBA8(hex: "#22d3eeff"))
        let cliCustomDefault = try PackCompiler.compileTarget(customTokenURL.path)
        #expect(cliCustomDefault.panels["p"]?.accent == RGBA8(hex: "#112233ff"))
        #expect(cliCustomDefault.panels["p"]?.scrim == RGBA8(hex: "#0b0d12cc"))
        let cliCustomBR = try PackCompiler.compileTarget(customTokenURL.path, theme: PackTheme.theme(for: .bladerunner))
        #expect(cliCustomBR.panels["p"]?.accent == RGBA8(hex: "#112233ff"))
        #expect(cliCustomBR.panels["p"]?.scrim == PackTheme.theme(for: .bladerunner).style.palette.bg)
        #expect(cliCustomBR.panels["p"]?.chrome == .chamfer)
        #expect(cliCustomBR.themeStyle.frameStyle == .esperFrame)
        #expect(cliCustomBR.themeStyle.palette.ok == RGBA8(hex: "#112233ff"))
        // Boot sentinel roundtrip.
        #expect(!store.hadUncleanUserPackBoot())
        store.markLoadingUserPack()
        #expect(store.hadUncleanUserPackBoot())
        store.clearLoadingSentinel()
        #expect(!store.hadUncleanUserPackBoot())
    }

    @Test func ruleEvaluatorDecouplesHoldTicksFromForcedRepaints() throws {
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let eval = RuleEvaluator()
        // Tick 1 (ns=100): memory pressure critical (holdTicks=2) + sentinel runaway (holdTicks=0).
        let t1 = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 100) {
            if $0 == .memoryPressure { return .state("CRITICAL") }
            if $0 == .procSentinelState { return .state("RUNAWAY") }
            return .number(0.2)
        }
        #expect(t1.perPanel["memDisk"] != nil)
        #expect(t1.perPanel["sentinel"] != nil)

        // Forced repaint at SAME ns=100 after user ignores the runaway: holdTicks=0 rule clears immediately!
        let t1Ignored = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 100) {
            if $0 == .memoryPressure { return .state("CRITICAL") }
            if $0 == .procSentinelState { return .state("NOMINAL") }
            return .number(0.2)
        }
        #expect(t1Ignored.perPanel["sentinel"] == nil)
        #expect(t1Ignored.perPanel["memDisk"] != nil)

        // Tick 2 (ns=200): pressure returns to NORMAL -> holdRemaining 2 -> 1.
        let t2 = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 200) {
            $0 == .memoryPressure ? .state("NORMAL") : .number(0.2)
        }
        #expect(t2.perPanel["memDisk"] != nil)
        // Multiple forced repaints at SAME ns=200 must NOT decrement holdRemaining!
        for _ in 0..<5 {
            let repaint = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 200) {
                $0 == .memoryPressure ? .state("NORMAL") : .number(0.2)
            }
            #expect(repaint.perPanel["memDisk"] != nil)
        }

        // Tick 3 (ns=300): holdRemaining 1 -> 0 (still held for Tick 3!).
        let t3 = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 300) {
            $0 == .memoryPressure ? .state("NORMAL") : .number(0.2)
        }
        #expect(t3.perPanel["memDisk"] != nil)
        // Forced repaint during final hold tick (ns=300) must STILL stay held!
        let t3Repaint = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 300) {
            $0 == .memoryPressure ? .state("NORMAL") : .number(0.2)
        }
        #expect(t3Repaint.perPanel["memDisk"] != nil)

        // Tick 4 (ns=400): hold expired, rule clears cleanly.
        let t4 = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 400) {
            $0 == .memoryPressure ? .state("NORMAL") : .number(0.2)
        }
        #expect(t4.perPanel["memDisk"] == nil)
    }

    @Test func typedTableColumnsAndStateRulesValidation() throws {
        let customSentinel = """
        {
          schemaVersion: 1, id: 'custom-sentinel', name: 'Custom Sentinel',
          panels: {
            sentinel: {
              widgets: [{
                kind: 'table', bind: 'proc.sentinel', rows: 8, color: '#f2f4f8ff',
                columns: [
                  { field: 'name', label: 'PROCESS', width: '1fr' },
                  { field: 'pid', label: 'PID', align: 'trailing', width: '48pt' },
                  { field: 'flag', label: 'STATE', kind: 'pill', align: 'leading', width: '104pt' },
                  { field: 'wakeups', label: 'WKUP', align: 'trailing', width: '58pt' },
                  { field: 'cpuPct', label: 'CPU', align: 'trailing', width: '52pt' },
                ],
              }],
            },
          },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'sentinel', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'sentinel', cell: [0,0,1,1] }] }] },
          },
          rules: [
            { scope: 'sentinel', metric: 'proc.sentinelState', op: 'eq', value: 'wakeups', holdTicks: 0, set: { border: '#f59e0bff' } },
          ],
        }
        """
        let sentinel = try PackCompiler.compile(data: Data(customSentinel.utf8)).get()
        let sentinelTable = try #require(sentinel.panels["sentinel"]?.widgets.first { $0.kind == .table })
        #expect(sentinelTable.tableColumns?.map(\.field) == [.name, .pid, .flag, .wakeups, .cpuPct])
        #expect(sentinelTable.tableColumns?[2].kind == .pill)
        #expect(formatPerSec(0) == "0/s")
        #expect(formatPerSec(485) == "485/s")
        #expect(formatPerSec(1_250) == "1.3k/s")
        #expect(formatPerSec(12_400) == "12k/s")

        let badField = customSentinel.replacingOccurrences(of: "field: 'wakeups'", with: "field: 'wakeupz'")
        if case .failure(let err) = PackCompiler.compile(data: Data(badField.utf8)) {
            #expect(err.message.contains("did you mean 'wakeups'"))
        } else { Issue.record("Expected unknown table field error") }

        let badState = customSentinel.replacingOccurrences(of: "value: 'wakeups'", with: "value: 'bogus'")
        if case .failure(let err) = PackCompiler.compile(data: Data(badState.utf8)) {
            #expect(err.message.contains("Invalid state 'bogus' for 'proc.sentinelState'"))
        } else { Issue.record("Expected invalid sentinel state error") }

        // Legacy schemaVersion 1 pack with integer `columns` on a table widget remains valid and keeps bounds.
        let legacyTable = """
        {
          schemaVersion: 1, id: 'legacy-tbl', name: 'Legacy Table',
          panels: { p: { widgets: [{ kind: 'table', bind: 'proc.topCpu', columns: 12, rows: 6, color: '#ffffff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """
        let legacyCompiled = try PackCompiler.compile(data: Data(legacyTable.utf8)).get()
        let legacyWidget = try #require(legacyCompiled.panels["p"]?.widgets.first)
        #expect(legacyWidget.columns == 12 && legacyWidget.tableColumns == nil)
        let legacyTooWide = legacyTable.replacingOccurrences(of: "columns: 12", with: "columns: 513")
        if case .success = PackCompiler.compile(data: Data(legacyTooWide.utf8)) {
            Issue.record("Expected legacy table integer columns > 512 to fail validation")
        }

        // Reject out-of-range track weights (> 1_000_000) at compile time.
        let hugeWeight = customSentinel.replacingOccurrences(of: "width: '1fr'", with: "width: '1e308fr'")
        if case .success = PackCompiler.compile(data: Data(hugeWeight.utf8)) {
            Issue.record("Expected huge track weight to fail validation")
        }
    }

    @Test func tableProjectorSentinelWakeupsPillsAndCoverage() throws {
        let vitals = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "vitals")!.json5.utf8)).get()
        let sentinelWidget = try #require(vitals.panels["sentinel"]?.widgets.first { $0.kind == .table })
        let topCpuPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'top-cpu-test', name: 'Top CPU',
          panels: { proc: { widgets: [{ kind: 'table', bind: 'proc.topCpu', rows: 6, color: '#f2f4f8ff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'proc', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'proc', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let topCpuWidget = try #require(topCpuPack.panels["proc"]?.widgets.first { $0.kind == .table })

        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 10), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16_000_000_000, usedBytes: 8_000_000_000, appBytes: 4_000_000_000, wiredBytes: 2_000_000_000, compressedBytes: 2_000_000_000, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let orphan = ProcessRow(key: ProcessKey(pid: 48219, startAbstime: 100), name: "node-worker", cpuPercent: 180, footprintBytes: 300_000_000, flag: .orphanCpu, awakeAgeSeconds: 260, observedHotSeconds: 260, pkgWakeupsPerSec: 540)
        let wakeHog = ProcessRow(key: ProcessKey(pid: 412, startAbstime: 50), name: "WindowServer", cpuPercent: 20, footprintBytes: 400_000_000, flag: .none, pkgWakeupsPerSec: 320)
        let quiet = ProcessRow(key: ProcessKey(pid: 500, startAbstime: 60), name: "Finder", cpuPercent: 2, footprintBytes: 100_000_000, flag: .none, pkgWakeupsPerSec: 40)

        let procs = ProcessSnapshot(
            topCpu: [orphan, wakeHog, quiet], topMem: [wakeHog, orphan, quiet], deniedCount: 12,
            otherCpuPercent: 15.0, isBaseline: false,
            runaways: [orphan], topWakeups: [orphan, wakeHog, quiet], totalPkgWakeupsPerSec: 900,
            observedCount: 3, status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000, coverage: SampleCoverage(observedCount: 3, deniedCount: 12))
        )
        let snap = TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, processes: procs)
        let frame = TelemetryFrame(snapshot: snap, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)

        #expect(frame.resolveMetric(.procSentinelState) == .state("RUNAWAY"))
        #expect(frame.resolveMetric(.procWakeupsTotal) == .number(900))
        #expect(frame.resolveMetric(.procDeniedCount) == .number(12))

        // Sentinel pins runaway once (deduped), followed by wakeHog and quiet, with typed pill tones.
        let projected = TableProjector.project(widget: sentinelWidget, availableWidthPt: 520, frame: frame)
        #expect(projected.rows.count == 3)
        #expect(projected.rows[0].highlightTone == .critical)
        #expect(projected.rows[0].cells[2].kind == .pill && projected.rows[0].cells[2].tone == .critical && projected.rows[0].cells[2].text.hasPrefix("ORPHAN"))
        #expect(projected.rows[1].cells[2].text == "HIGH WKUP" && projected.rows[1].cells[2].tone == .warning)
        #expect(projected.rows[2].cells[2].text == "OK" && projected.rows[2].cells[2].tone == .ok)

        // Default proc.topCpu carries inlineBadge for flagged rows + honest system / unattributed remainder.
        let topCpuProj = TableProjector.project(widget: topCpuWidget, availableWidthPt: 400, frame: frame)
        #expect(topCpuProj.rows[0].inlineBadge?.tone == .critical)
        #expect(topCpuProj.rows.last?.isMuted == true)
        #expect(topCpuProj.rows.last?.cells.first?.text == "system / unattributed")

        // Ignoring the orphan drops sentinelState back to NOMINAL.
        let ignoredFrame = TelemetryFrame(snapshot: snap, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil, ignoredProcessKeys: [orphan.key])
        #expect(ignoredFrame.resolveMetric(.procSentinelState) == .state("NOMINAL"))

        // Permission-denied, unavailable, and stale empty freshness states project honest messages.
        let deniedSnap = TelemetrySnapshot(monotonicNs: 2_000, cpu: cpu, memory: mem, network: net, quantized: quant, processes: ProcessSnapshot(topCpu: [], topMem: [], deniedCount: 40, otherCpuPercent: nil, isBaseline: false, observedCount: 0))
        let deniedFrame = TelemetryFrame(snapshot: deniedSnap, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(deniedFrame.resolveMetric(.procSentinelState) == .state("UNAVAILABLE"))
        #expect(deniedFrame.resolveMetric(.procWakeupsTotal) == .unavailable)
        #expect(TableProjector.project(widget: sentinelWidget, availableWidthPt: 520, frame: deniedFrame).statusMessage == "Process inspection restricted")

        let unavailableProcs = ProcessSnapshot(topCpu: [], topMem: [], deniedCount: 0, otherCpuPercent: nil, isBaseline: false, observedCount: 0, status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: 3_000, coverage: SampleCoverage(observedCount: 0, deniedCount: 0)))
        let unavailableFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 3_000, cpu: cpu, memory: mem, network: net, quantized: quant, processes: unavailableProcs), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(unavailableFrame.resolveMetric(.procSentinelState) == .state("UNAVAILABLE"))
        #expect(unavailableFrame.resolveMetric(.procWakeupsTotal) == .unavailable)
        #expect(TableProjector.project(widget: sentinelWidget, availableWidthPt: 520, frame: unavailableFrame).statusMessage == "Process telemetry unavailable")

        let staleEmptyProcs = ProcessSnapshot(topCpu: [], topMem: [], deniedCount: 0, otherCpuPercent: nil, isBaseline: false, runaways: [], topWakeups: [], totalPkgWakeupsPerSec: 0, observedCount: 3, status: DomainStatus(freshness: .stale, updatedMonotonicNs: 1_000, coverage: SampleCoverage(observedCount: 3, deniedCount: 0)))
        let staleEmptyFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 4_000, cpu: cpu, memory: mem, network: net, quantized: quant, processes: staleEmptyProcs), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        let staleProjected = TableProjector.project(widget: sentinelWidget, availableWidthPt: 520, frame: staleEmptyFrame)
        #expect(staleProjected.statusMessage == "Stale process snapshot" && staleProjected.statusTone == .warning)

        // Column width resolution stays strictly within totalPx even when fixed > usable or fr weights are huge.
        let tightCols = [
            TableColumnSpec(field: .name, width: .fr(1)),
            TableColumnSpec(field: .flag, width: .pt(240)),
        ]
        let tightWidths = TableProjector.resolveColumnPixelWidths(columns: tightCols, totalPx: 200, gapPx: 6, scale: 1.0)
        #expect(tightWidths.count == 2 && tightWidths[0] >= 1 && tightWidths[1] >= 1)
        #expect(tightWidths.reduce(0, +) + 6 <= 200)

        let extremeCols = [
            TableColumnSpec(field: .name, width: .fr(1e308)),
            TableColumnSpec(field: .cpuPct, width: .pt(50)),
        ]
        let extremeWidths = TableProjector.resolveColumnPixelWidths(columns: extremeCols, totalPx: 200, gapPx: 6, scale: 1.0)
        #expect(extremeWidths.count == 2 && extremeWidths.reduce(0, +) + 6 <= 200)

        // Ultra-narrow widths clamp gaps and never overflow totalPx.
        let ultraCols = [
            TableColumnSpec(field: .name, width: .fr(1)),
            TableColumnSpec(field: .pid, width: .pt(48)),
            TableColumnSpec(field: .flag, width: .pt(100)),
            TableColumnSpec(field: .cpuPct, width: .pt(50)),
        ]
        let ultraWidths = TableProjector.resolveColumnPixelWidths(columns: ultraCols, totalPx: 12, gapPx: 8, scale: 1.0)
        #expect(ultraWidths.count == 4 && ultraWidths.reduce(0, +) <= 12)
        let tinyWidths = TableProjector.resolveColumnPixelWidths(columns: ultraCols, totalPx: 2, gapPx: 8, scale: 1.0)
        #expect(tinyWidths == [1, 1, 0, 0])
        #expect(TableProjector.resolveColumnPixelWidths(columns: ultraCols, totalPx: 0, gapPx: 8, scale: 1.0) == [0, 0, 0, 0])
    }

    @Test func stewardPackPowerMetricsFormatsAndAssertionsTable() throws {
        let vitalsSrc = try #require(BuiltInPacks.source(id: "vitals"))
        let steward = try PackCompiler.compile(data: Data(vitalsSrc.json5.utf8)).get()
        #expect(steward.requiredGroups.contains(.power))
        #expect(steward.requiredGroups.contains(.processes))

        // Validate vitals across every standard display fixture and mode with zero warnings.
        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: steward, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
            }
        }

        // Formatters
        #expect(formatWatts(18.46) == "18.5W")
        #expect(formatWatts(-14.2) == "-14.2W")
        #expect(formatSignedWatts(32.44) == "+32.4W")
        #expect(formatSignedWatts(-18.5) == "-18.5W")
        #expect(formatSignedWatts(-0.04) == "0.0W")
        #expect(formatSignedWatts(0.0) == "0.0W")
        #expect(formatDuration(13_500) == "3h 45m")
        #expect(formatDuration(45 * 60) == "45m")
        #expect(formatDuration(20) == "<1m")

        // Validation catches invalid thermal state and invalid assertion table field.
        let badTherm = vitalsSrc.json5.replacingOccurrences(of: "value: 'serious'", with: "value: 'molten'")
        if case .failure(let err) = PackCompiler.compile(data: Data(badTherm.utf8)) {
            #expect(err.message.contains("Invalid state 'molten' for 'power.thermalState'"))
        } else { Issue.record("Expected invalid power.thermalState error") }

        let badAssertionField = """
        {
          schemaVersion: 1, id: 'bad-assert', name: 'Bad Assert',
          panels: { p: { widgets: [{ kind: 'table', bind: 'power.sleepAssertions', columns: [{ field: 'wakeups' }] }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .failure(let err) = PackCompiler.compile(data: Data(badAssertionField.utf8)) {
            #expect(err.message.contains("not valid for 'power.sleepAssertions'"))
        } else { Issue.record("Expected invalid field on power.sleepAssertions error") }

        // Reject signed or mixed-unit 2-series mirror plots and non-alert hazard state bindings.
        let badMirrorSigned = """
        {
          schemaVersion: 1, id: 'bad-mirror', name: 'Bad Mirror',
          panels: { p: { widgets: [{ kind: 'trace', bind: ['power.systemWattsHistory', 'power.wattsHistory'], style: 'mirror' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .success = PackCompiler.compile(data: Data(badMirrorSigned.utf8)) {
            Issue.record("Expected 2-series mirror with signed wattsHistory to fail")
        }
        let badMirrorMixed = badMirrorSigned.replacingOccurrences(of: "'power.wattsHistory'", with: "'cpu.history'")
        if case .success = PackCompiler.compile(data: Data(badMirrorMixed.utf8)) {
            Issue.record("Expected 2-series mirror with mixed units to fail")
        }
        let badHazard = """
        {
          schemaVersion: 1, id: 'bad-hazard', name: 'Bad Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'power.lowPowerMode' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .failure(let err) = PackCompiler.compile(data: Data(badHazard.utf8)) {
            #expect(err.message.contains("Hazard widget"))
        } else { Issue.record("Expected non-alert hazard state binding to fail") }

        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 10), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16_000_000_000, usedBytes: 8_000_000_000, appBytes: 4_000_000_000, wiredBytes: 2_000_000_000, compressedBytes: 2_000_000_000, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let hardLock = SleepAssertionRow(pid: 500, processName: "backupd", assertionType: "PreventSystemSleep", assertionName: "Time Machine", scope: .hardSystem, ageSeconds: 180)
        let dispLock = SleepAssertionRow(pid: 69196, processName: "Amphetamine", assertionType: "PreventUserIdleDisplaySleep", assertionName: "Display Session", scope: .display, ageSeconds: 3600)
        let powerSnap = PowerSnapshot(
            source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: 0.56, batteryHealthFraction: 0.96, cycleCount: 101,
            timeRemainingSeconds: 13_500, batteryWatts: -22.4, systemWatts: 22.4, adapterWatts: 0,
            thermalLevel: .serious, sleepAssertions: [hardLock, dispLock],
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let frame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, power: powerSnap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [],
            powerWattsHistory: [-18.0, -22.4], powerSystemWattsHistory: [18.0, 22.4], packError: nil
        )
        #expect(frame.resolveMetric(.powerWatts) == .number(-22.4))
        #expect(frame.resolveMetric(.powerSystemWatts) == .number(22.4))
        #expect(frame.resolveMetric(.powerBatteryFraction) == .number(0.56))
        #expect(frame.resolveMetric(.powerChargeState) == .state("DISCHARGING"))
        #expect(frame.resolveMetric(.powerThermalState) == .state("SERIOUS"))
        #expect(frame.resolveMetric(.powerSleepLockCount) == .number(2))
        #expect(frame.resolveSeries(.powerWattsHistory) == [-18.0, -22.4])

        // Sleep assertions table projects typed pills and tones.
        let lockWidget = try #require(steward.panels["sleepLocks"]?.widgets.first { $0.kind == .table })
        let lockProj = TableProjector.project(widget: lockWidget, availableWidthPt: 480, frame: frame)
        #expect(lockProj.rows.count == 2)
        #expect(lockProj.rows[0].highlightTone == .critical && lockProj.rows[0].cells[1].text == "NO SLEEP" && lockProj.rows[0].cells[1].kind == .pill)
        #expect(lockProj.rows[1].highlightTone == .warning && lockProj.rows[1].cells[1].text == "DISPLAY" && lockProj.rows[1].cells[3].text == "1h")

        // RuleEvaluator activates amber on thermal SERIOUS and sleepLocks > 0, hazard on thermal CRITICAL.
        let eval = RuleEvaluator()
        let rSerious = eval.evaluate(rules: steward.rules, sampleMonotonicNs: 1_000) { frame.resolveMetric($0) }
        #expect(rSerious.perPanel["power"]?.chrome == nil && rSerious.perPanel["power"]?.accent != nil)
        #expect(rSerious.perPanel["sleepLocks"]?.accent != nil)
        let rCrit = eval.evaluate(rules: steward.rules, sampleMonotonicNs: 2_000) { $0 == .powerThermalState ? .state("CRITICAL") : frame.resolveMetric($0) }
        #expect(rCrit.perPanel["power"]?.chrome == .hazard)

        // Desktop Mac with no battery and zero locks projects CLEAR status + unavailable battery scalars.
        let desktopPower = PowerSnapshot(
            source: .ac, hasBattery: false, isCharging: false, isCharged: false, isLowPowerMode: false,
            thermalLevel: .nominal, sleepAssertions: [],
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 3_000)
        )
        let desktopFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 3_000, cpu: cpu, memory: mem, network: net, quantized: quant, power: desktopPower),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(desktopFrame.resolveMetric(.powerBatteryFraction) == .unavailable)
        #expect(desktopFrame.resolveMetric(.powerChargeState) == .state("AC"))
        let clearProj = TableProjector.project(widget: lockWidget, availableWidthPt: 480, frame: desktopFrame)
        #expect(clearProj.rows.isEmpty && clearProj.statusTone == .ok && clearProj.statusMessage == "CLEAR · No active sleep locks")

        // Stale empty power projects Stale power snapshot warning.
        var stalePower = desktopPower
        stalePower.status.freshness = .stale
        let staleFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 4_000, cpu: cpu, memory: mem, network: net, quantized: quant, power: stalePower),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        let staleProj = TableProjector.project(widget: lockWidget, availableWidthPt: 480, frame: staleFrame)
        #expect(staleProj.statusMessage == "Stale power snapshot" && staleProj.statusTone == .warning)

        // Unplugged at 100% (isCharged=true on battery) and UPS discharging both report DISCHARGING.
        let unpluggedFull = PowerSnapshot(
            source: .battery, hasBattery: true, isCharging: false, isCharged: true, isLowPowerMode: false,
            batteryFraction: 1.0, thermalLevel: .nominal, sleepAssertions: [],
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 5_000)
        )
        let unpluggedFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 5_000, cpu: cpu, memory: mem, network: net, quantized: quant, power: unpluggedFull),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(unpluggedFrame.resolveMetric(.powerChargeState) == .state("DISCHARGING"))

        let upsPower = PowerSnapshot(
            source: .ups, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: 0.85, thermalLevel: .nominal, sleepAssertions: [],
            totalSleepAssertionCount: 35, assertionsAvailable: true,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 6_000)
        )
        let upsFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 6_000, cpu: cpu, memory: mem, network: net, quantized: quant, power: upsPower),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(upsFrame.resolveMetric(.powerSource) == .state("UPS"))
        #expect(upsFrame.resolveMetric(.powerChargeState) == .state("DISCHARGING"))
        #expect(upsFrame.resolveMetric(.powerSleepLockCount) == .number(35))

        // Failed assertion query reports unavailable lock count and table message while battery stays live.
        let unavailAsserts = PowerSnapshot(
            source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
            batteryFraction: 0.50, thermalLevel: .nominal, sleepAssertions: [],
            totalSleepAssertionCount: 0, assertionsAvailable: false,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 7_000)
        )
        let unavailAssertsFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 7_000, cpu: cpu, memory: mem, network: net, quantized: quant, power: unavailAsserts),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(unavailAssertsFrame.resolveMetric(.powerBatteryFraction) == .number(0.50))
        #expect(unavailAssertsFrame.resolveMetric(.powerSleepLockCount) == .unavailable)
        let unavailAssertsProj = TableProjector.project(widget: lockWidget, availableWidthPt: 480, frame: unavailAssertsFrame)
        #expect(unavailAssertsProj.statusMessage == "Sleep assertions unavailable" && unavailAssertsProj.statusTone == .warning)
    }

    @Test func forgePackStorageMetricsTopDiskAndHeadroomRules() throws {
        let forgeSrc = try #require(BuiltInPacks.source(id: "vitals"))
        let forge = try PackCompiler.compile(data: Data(forgeSrc.json5.utf8)).get()
        #expect(forge.requiredGroups.contains(.storage))
        #expect(forge.requiredGroups.contains(.storagePurgeable))
        #expect(forge.requiredGroups.contains(.processes))

        // Validate vitals across every standard display fixture and mode with zero warnings.
        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: forge, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                if mode == .compact {
                    #expect(!plan.requiredGroups.contains(.storagePurgeable), "Compact vitals should not require CacheDelete purgeable XPC")
                    #expect(!plan.requiredGroups.contains(.processes))
                }
            }
        }

        // GiB/s rate formatting for NVMe throughput.
        #expect(formatRate(1_073_741_824 * 2.5) == "2.5 G/s")
        #expect(formatRate(524_288_000) == "500.0 M/s")

        // Validation rejects invalid headroom state and allows disk.headroomState on hazard widgets.
        let badHeadroom = forgeSrc.json5.replacingOccurrences(of: "value: 'low'", with: "value: 'full'")
        if case .failure(let err) = PackCompiler.compile(data: Data(badHeadroom.utf8)) {
            #expect(err.message.contains("Invalid state 'full' for 'disk.headroomState'"))
        } else { Issue.record("Expected invalid disk.headroomState error") }

        let goodHazard = """
        {
          schemaVersion: 1, id: 'disk-hz', name: 'Disk Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'disk.headroomState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 10), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let baselineDisk = StorageSnapshot(
            volumeName: "Macintosh HD", totalBytes: 1_000 * giB, usedBytes: 980 * giB, nonPurgeableUsedBytes: 980 * giB,
            freeBytes: 20 * giB, purgeableBytes: nil, availableBytes: 20 * giB,
            usedFraction: 0.98, freeFraction: 0.02, availableFraction: 0.02,
            headroom: .low, isIOBaseline: true, ioAvailable: true, spaceAvailable: true,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let baseFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, storage: baselineDisk),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        // Baseline I/O hides bogus zeros (.unavailable), unknown purgeable stays .unavailable, space metrics stay live.
        #expect(baseFrame.resolveMetric(.diskReadRate) == .unavailable)
        #expect(baseFrame.resolveMetric(.diskIops) == .unavailable)
        #expect(baseFrame.resolveMetric(.diskPurgeableBytes) == .unavailable)
        #expect(baseFrame.resolveMetric(.diskFreeBytes) == .number(Double(20 * giB)))
        #expect(baseFrame.resolveMetric(.diskVolumeName) == .string("Macintosh HD"))
        #expect(baseFrame.resolveMetric(.diskHeadroomState) == .state("LOW"))

        let writer = ProcessRow(key: ProcessKey(pid: 700, startAbstime: 50), name: "swift-frontend", cpuPercent: 80, footprintBytes: 512 * 1_048_576, diskReadBytesPerSec: 25_000_000, diskWriteBytesPerSec: 120_000_000)
        let procs = ProcessSnapshot(
            topCpu: [writer], topMem: [writer], deniedCount: 15, otherCpuPercent: 0, isBaseline: false,
            topDisk: [writer], observedCount: 1,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 2_000, coverage: SampleCoverage(observedCount: 1, deniedCount: 15))
        )
        let liveDisk = StorageSnapshot(
            volumeName: "Macintosh HD", totalBytes: 1_000 * giB, usedBytes: 992 * giB, nonPurgeableUsedBytes: 960 * giB,
            freeBytes: 8 * giB, purgeableBytes: 32 * giB, availableBytes: 40 * giB,
            usedFraction: 0.992, freeFraction: 0.008, availableFraction: 0.04,
            headroom: .critical, readBytesPerSec: 250_000_000, writeBytesPerSec: 150_000_000,
            readIOPS: 4_000, writeIOPS: 2_500, deviceCount: 1, primaryDeviceName: "APPLE SSD",
            isIOBaseline: false, ioAvailable: true, spaceAvailable: true,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 2_000)
        )
        let liveFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 2_000, cpu: cpu, memory: mem, network: net, quantized: quant, processes: procs, storage: liveDisk),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [],
            diskReadHistory: [250_000_000], diskWriteHistory: [150_000_000], packError: nil
        )
        #expect(liveFrame.resolveMetric(.diskReadRate) == .number(250_000_000))
        #expect(liveFrame.resolveMetric(.diskIops) == .number(6_500))
        #expect(liveFrame.resolveMetric(.diskPurgeableBytes) == .number(Double(32 * giB)))
        #expect(liveFrame.resolveMetric(.diskAvailableBytes) == .number(Double(40 * giB)))
        #expect(liveFrame.resolveSeries(.diskReadHistory) == [250_000_000])
        #expect(liveFrame.resolveSeries(.diskWriteHistory) == [150_000_000])

        let topDiskPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'top-disk-test', name: 'Top Disk',
          panels: { topDisk: { widgets: [{ kind: 'table', bind: 'proc.topDisk', rows: 6, color: '#f2f4f8ff' }] } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'topDisk', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'topDisk', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let topDiskWidget = try #require(topDiskPack.panels["topDisk"]?.widgets.first { $0.kind == .table })
        let diskProj = TableProjector.project(widget: topDiskWidget, availableWidthPt: 480, frame: liveFrame)
        #expect(diskProj.rows.count == 1)
        #expect(diskProj.rows[0].cells[0].text == "swift-frontend")
        #expect(diskProj.rows[0].cells[1].tone == .warning)
        #expect(diskProj.rows[0].cells[2].tone == .critical)

        // Empty topDisk shows honest user-process disk I/O status.
        let emptyProcs = ProcessSnapshot(topCpu: [], topMem: [], deniedCount: 10, otherCpuPercent: nil, isBaseline: false, topDisk: [], observedCount: 2, status: DomainStatus(freshness: .live, updatedMonotonicNs: 3_000))
        let emptyFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 3_000, cpu: cpu, memory: mem, network: net, quantized: quant, processes: emptyProcs), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        let emptyProj = TableProjector.project(widget: topDiskWidget, availableWidthPt: 480, frame: emptyFrame)
        #expect(emptyProj.rows.isEmpty && emptyProj.statusMessage == "0 user-process disk I/O observed")

        // Vitals rules escalate memDisk panel to amber on LOW and hazard on CRITICAL.
        let eval = RuleEvaluator()
        let rLow = eval.evaluate(rules: forge.rules, sampleMonotonicNs: 1_000) { baseFrame.resolveMetric($0) }
        #expect(rLow.perPanel["memDisk"]?.chrome == nil && rLow.perPanel["memDisk"]?.accent != nil)
        let rCrit = eval.evaluate(rules: forge.rules, sampleMonotonicNs: 2_000) { liveFrame.resolveMetric($0) }
        #expect(rCrit.perPanel["memDisk"]?.chrome == .hazard)
    }

    @Test func multiDisplayAggregateResourceBudget() throws {
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let fourK = PackCompiler.standardDisplayFixtures[1]
        let plan = try PackCompiler.resolveLayout(pack: pack, mode: .full, displaySize: fourK.size, visibleRect: fourK.visibleRect, backingScale: fourK.backingScale)
        let single = PackCompiler.aggregateResources([plan])
        #expect(!PackCompiler.exceedsAggregateBudget(single))
        let huge = ResourceEstimate(expandedLayers: 500, plotTexels: 100, shapeAreaPx: 100, ownedRasterBytes: PackCompiler.maxAggregateRasterBytes + 1)
        #expect(PackCompiler.exceedsAggregateBudget(huge))
    }

    @Test func quotaPackFormatsMeterValidationAndProjection() throws {
        // Additive formats: usd, count, signedPct0
        #expect(formatUSD(7.85) == "$7.85")
        #expect(formatUSD(0.4) == "$0.40")
        #expect(formatCompactCount(4_100_000) == "4.1M")
        #expect(formatCompactCount(850_000) == "850K")
        #expect(formatCompactCount(2_500) == "2.5K")
        #expect(formatCompactCount(950) == "950")
        #expect(formatSignedPct0(0.27) == "+27%")
        #expect(formatSignedPct0(-0.12) == "-12%")
        #expect(formatSignedPct0(0.0) == "0%")

        let quotaSrc = try #require(BuiltInPacks.source(id: "workstation"))
        let quota = try PackCompiler.compile(data: Data(quotaSrc.json5.utf8)).get()
        #expect(quota.requiredGroups.contains(.aiQuotas))
        #expect(quota.requiredGroups.contains(.processes))

        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: quota, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                #expect(plan.requiredGroups.contains(.aiQuotas))
            }
        }

        // Reject kind: 'meter' on non-meter fields
        let badMeter = """
        {
          schemaVersion: 1, id: 'bad-meter', name: 'Bad Meter',
          panels: { p: { widgets: [{ kind: 'table', bind: 'ai.quotas', columns: [{ field: 'name', label: 'PROVIDER', kind: 'meter', width: '1fr' }] }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .failure(let err) = PackCompiler.compile(data: Data(badMeter.utf8)) {
            #expect(err.message.contains("kind 'meter' is not supported for field 'name'"))
        } else { Issue.record("Expected meter validation failure on name field") }

        // Allow ai.quotaState on hazard widgets
        let goodHazard = """
        {
          schemaVersion: 1, id: 'ai-hz', name: 'AI Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'ai.quotaState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let aiTableWidget = try #require(quota.panels["aiQuotas"]?.widgets.first { $0.kind == .table })

        // Missing feed
        let missingAI = AIQuotaSnapshot(burnState: .unavailable, status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: 1_000))
        let missingFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: missingAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(missingFrame.resolveMetric(.aiQuotaState) == .state("UNAVAILABLE"))
        #expect(missingFrame.resolveMetric(.aiTodayCostUsd) == .unavailable)
        let missingProj = TableProjector.project(widget: aiTableWidget, availableWidthPt: 520, frame: missingFrame)
        #expect(missingProj.rows.isEmpty && (missingProj.statusMessage?.contains("NO FEED") == true))

        // Permission denied feed
        let deniedAI = AIQuotaSnapshot(burnState: .unavailable, errorReason: "Feeds directory must be mode 0700", status: DomainStatus(freshness: .permissionDenied, updatedMonotonicNs: 2_000))
        let deniedFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 2_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: deniedAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        let deniedProj = TableProjector.project(widget: aiTableWidget, availableWidthPt: 520, frame: deniedFrame)
        #expect(deniedProj.rows.isEmpty && deniedProj.statusTone == .warning && (deniedProj.statusMessage?.contains("FEED BLOCKED") == true))

        // Live hot + critical providers
        let claude = AIQuotaProviderRow(id: "claude", name: "Claude Max", window: "5h", usedFraction: 0.88, elapsedFraction: 0.45, weeklyUsedFraction: 0.41, paceDelta: 0.43, paceLevel: .hot, resetInSeconds: 7200, status: .ok)
        let gemini = AIQuotaProviderRow(id: "gemini", name: "Gemini", window: "24h", usedFraction: 0.98, elapsedFraction: 0.60, paceDelta: 0.38, paceLevel: .critical, resetLabel: "1h", status: .exhausted)
        let liveAI = AIQuotaSnapshot(
            providers: [claude, gemini], burnState: .critical, maxUsedFraction: 0.98, maxPaceDelta: 0.43,
            hotProviderCount: 2, topProviderName: "Gemini", todayCostUsd: 11.40, todayTokens: 5_200_000,
            cacheHitFraction: 0.84, feedAgeSeconds: 18, status: DomainStatus(freshness: .live, updatedMonotonicNs: 3_000)
        )
        let liveFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 3_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: liveAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(liveFrame.resolveMetric(.aiQuotaState) == .state("CRITICAL"))
        #expect(liveFrame.resolveMetric(.aiTopProvider) == .string("Gemini"))
        #expect(liveFrame.resolveMetric(.aiTodayCostUsd) == .number(11.40))

        let liveProj = TableProjector.project(widget: aiTableWidget, availableWidthPt: 520, frame: liveFrame)
        #expect(liveProj.rows.count == 2)
        #expect(liveProj.rows[0].cells[2].kind == .meter)
        #expect(liveProj.rows[0].cells[2].meterValue == 0.88)
        #expect(liveProj.rows[0].cells[2].meterMarker == 0.45)
        #expect(liveProj.rows[0].cells[2].meterSubValue == 0.41)
        #expect(liveProj.rows[0].cells[4].text == "+43% HOT" && liveProj.rows[0].cells[4].tone == .warning)
        #expect(liveProj.rows[1].cells[4].text == "EXHAUSTED" && liveProj.rows[1].cells[4].tone == .critical)
        #expect(liveProj.statusMessage == "TODAY $11.40 · 5.2M TOK · 84% CACHE")

        // Elevated (0.10 < delta <= 0.22) renders AHEAD pill rather than contradicting 0 HOT header
        let elevatedRow = AIQuotaProviderRow(id: "codex", name: "Codex", window: "5h", usedFraction: 0.55, elapsedFraction: 0.40, paceDelta: 0.15, paceLevel: .elevated, status: .ok)
        let elevAI = AIQuotaSnapshot(providers: [elevatedRow], burnState: .nominal, hotProviderCount: 0, status: DomainStatus(freshness: .live, updatedMonotonicNs: 4_000))
        let elevFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 4_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: elevAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        let elevProj = TableProjector.project(widget: aiTableWidget, availableWidthPt: 520, frame: elevFrame)
        #expect(elevProj.rows[0].cells[4].text == "+15% AHEAD" && elevProj.rows[0].cells[4].tone == .warning)

        let eval = RuleEvaluator()
        let res = eval.evaluate(rules: quota.rules, sampleMonotonicNs: 3_000) { liveFrame.resolveMetric($0) }
        #expect(res.perPanel["aiQuotas"]?.chrome == .hazard)

        // Degraded provider at >=95% usage carries critical pill tone matching meter & highlight
        let degCrit = AIQuotaProviderRow(id: "claude", name: "Claude", window: "5h", usedFraction: 0.96, paceLevel: .critical, status: .degraded)
        let degAI = AIQuotaSnapshot(providers: [degCrit], burnState: .critical, hotProviderCount: 1, status: DomainStatus(freshness: .live, updatedMonotonicNs: 5_000))
        let degFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 5_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: degAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        let degProj = TableProjector.project(widget: aiTableWidget, availableWidthPt: 520, frame: degFrame)
        #expect(degProj.rows[0].cells[4].text == "DEGRADED" && degProj.rows[0].cells[4].tone == .critical)
    }

    @Test func linkPackRouteMetricsFormatsAndHazardRules() throws {
        #expect(formatMilliseconds(0.2) == "<1ms")
        #expect(formatMilliseconds(14.2) == "14.2ms")
        #expect(formatMilliseconds(185.4) == "185ms")
        #expect(formatMbps(1000) == "1.0G")
        #expect(formatMbps(10_000) == "10G")
        #expect(formatMbps(300) == "300M")

        let linkSrc = try #require(BuiltInPacks.source(id: "netwatch"))
        let link = try PackCompiler.compile(data: Data(linkSrc.json5.utf8)).get()
        #expect(link.requiredGroups.contains(.networkRoute))
        #expect(link.requiredGroups.contains(.network))

        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: link, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                if mode == .full {
                    #expect(plan.requiredGroups.contains(.networkRoute))
                }
            }
        }

        let goodHazard = """
        {
          schemaVersion: 1, id: 'net-hz', name: 'Net Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'net.linkState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 120_000, txBytesPerSec: 40_000, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 117, txKBPerSec: 39)

        let offlineRoute = NetworkRouteSnapshot(
            linkState: .offline, interfaceName: "none", hardwareKind: "Offline",
            tunnelMode: .offline, rttMs: 14.2, jitterMs: 1.8, rttTarget: "1.1.1.1", rttFreshness: .live,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let offlineFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, networkRoute: offlineRoute),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], netRttHistory: [14.2], packError: nil
        )
        #expect(offlineFrame.resolveMetric(.netLinkState) == .state("OFFLINE"))
        #expect(offlineFrame.resolveMetric(.netTunnelMode) == .state("OFFLINE"))
        // Offline host suppresses RTT even if local feed is still within TTL
        #expect(offlineFrame.resolveMetric(.netRttMs) == .unavailable)
        #expect(offlineFrame.resolveMetric(.netJitterMs) == .unavailable)
        #expect(offlineFrame.resolveSeries(.netRttHistory) == [14.2])

        // Expired (stale) RTT feed returns .unavailable so stale latency does not linger forever
        let staleRttRoute = NetworkRouteSnapshot(
            linkState: .online, interfaceName: "en0", hardwareKind: "Wi-Fi",
            tunnelMode: .direct, rttMs: 14.2, jitterMs: 1.8, rttTarget: "1.1.1.1", rttFreshness: .stale,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 2_000)
        )
        let staleRttFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 2_000, cpu: cpu, memory: mem, network: net, quantized: quant, networkRoute: staleRttRoute),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(staleRttFrame.resolveMetric(.netRttMs) == .unavailable)
        #expect(staleRttFrame.resolveMetric(.netRttTarget) == .unavailable)

        let eval = RuleEvaluator()
        let res = eval.evaluate(rules: link.rules, sampleMonotonicNs: 1_000) { offlineFrame.resolveMetric($0) }
        #expect(res.perPanel["route"]?.chrome == .hazard)
    }

    @Test func agentsPackProjectionAndStalledHazardRules() throws {
        let src = try #require(BuiltInPacks.source(id: "workstation"))
        let pack = try PackCompiler.compile(data: Data(src.json5.utf8)).get()
        #expect(pack.requiredGroups.contains(.codingAgents))
        #expect(pack.requiredGroups.contains(.aiQuotas))

        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                #expect(plan.requiredGroups.contains(.codingAgents))
            }
        }

        let goodHazard = """
        {
          schemaVersion: 1, id: 'ag-hz', name: 'Agent Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'proc.agentState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let agentsTable = try #require(pack.panels["agents"]?.widgets.first { $0.kind == .table })

        let stalled = CodingAgentRow(key: ProcessKey(pid: 412, startAbstime: 10), agent: .claude, worktree: "underlay", state: .stalled, cpuPercent: 190, footprintBytes: 512 * 1_048_576, instanceCount: 3)
        let waiting = CodingAgentRow(key: ProcessKey(pid: 518, startAbstime: 20), agent: .pi, worktree: "app/wt-auth", state: .waiting, cpuPercent: 0.2, footprintBytes: 180 * 1_048_576)
        let snap = CodingAgentSnapshot(
            agents: [stalled, waiting], totalAgentCount: 4, fleetState: .stalled,
            activeCount: 0, waitingCount: 1, stalledCount: 3, totalBusyCores: 1.9, totalFootprintBytes: 692 * 1_048_576,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let frame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, codingAgents: snap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(frame.resolveMetric(.procAgentState) == .state("STALLED"))
        #expect(frame.resolveMetric(.procAgentCount) == .number(4))
        #expect(frame.resolveMetric(.procAgentStalledCount) == .number(3))

        let proj = TableProjector.project(widget: agentsTable, availableWidthPt: 520, frame: frame)
        #expect(proj.rows.count == 2)
        #expect(proj.rows[0].cells[0].text == "claude x3")
        #expect(proj.rows[0].cells[2].text == "STALLED" && proj.rows[0].cells[2].tone == .critical)
        #expect(proj.rows[0].cells[3].text == "23.8%" && proj.rows[0].cells[3].tone == .warning)
        #expect(proj.rows[0].highlightTone == .critical)
        #expect(proj.rows[1].cells[0].text == "pi" && proj.rows[1].cells[2].text == "WAITING" && proj.rows[1].cells[2].tone == .accent)

        let eval = RuleEvaluator()
        let res = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 1_000) { frame.resolveMetric($0) }
        #expect(res.perPanel["agents"]?.chrome == .hazard)
    }

    @Test func devPackBuildsTableAndFeedMetrics() throws {
        let devModulePack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'dev-mod-test', name: 'Dev Mod',
          panels: {
            devPulse: { module: 'devPulse', rows: 6 },
            agents: { module: 'agents', rows: 6 },
          },
          layouts: {
            full: { regions: [{ cols: ['1fr', '1fr'], rows: ['1fr'], cells: [{ panel: 'devPulse', cell: [0,0,1,1] }, { panel: 'agents', cell: [1,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'devPulse', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let pack = devModulePack
        #expect(pack.requiredGroups.contains(.devPulse))
        #expect(pack.requiredGroups.contains(.codingAgents))

        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                #expect(plan.requiredGroups.contains(.devPulse))
            }
        }

        let goodHazard = """
        {
          schemaVersion: 1, id: 'dev-hz', name: 'Dev Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'dev.buildState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.45, user: 0.35, system: 0.1, idle: 0.55, perCoreBusy: Array(repeating: 0.45, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 45, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let devTable = try #require(pack.panels["devPulse"]?.widgets.first { $0.kind == .table })
        let row = DevBuildRow(toolchain: "swift-frontend", repo: "underlay", workerCount: 4, state: .hot, cpuPercent: 320, footprintBytes: 800 * 1_048_576, elapsedSeconds: 95)
        let pulse = DevPulseSnapshot(
            builds: [row], totalBuildJobs: 4, buildState: .hot, totalBuildBusyCores: 3.2,
            containerRuntime: "OrbStack", runningContainers: 3, containerMemBytes: 1_181_116_006,
            worktreeCount: 4, dirtyWorktreeCount: 2, feedFreshness: .live,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let frame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, devPulse: pulse),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(frame.resolveMetric(.devBuildState) == .state("HOT"))
        #expect(frame.resolveMetric(.devBuildCount) == .number(4))
        #expect(frame.resolveMetric(.devContainerRuntime) == .string("OrbStack"))
        #expect(frame.resolveMetric(.devDirtyWorktreeCount) == .number(2))

        let proj = TableProjector.project(widget: devTable, availableWidthPt: 520, frame: frame)
        #expect(proj.rows.count == 1)
        #expect(proj.rows[0].cells[0].text == "swift-frontend x4")
        #expect(proj.rows[0].cells[2].text == "HOT" && proj.rows[0].cells[2].tone == .critical)
        #expect(proj.rows[0].cells[4].text == "01:35")
    }

    @Test func portsPackProjectionAndExposedRules() throws {
        let src = try #require(BuiltInPacks.source(id: "netwatch"))
        let pack = try PackCompiler.compile(data: Data(src.json5.utf8)).get()
        #expect(pack.requiredGroups.contains(.devPorts))

        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                #expect(plan.requiredGroups.contains(.devPorts))
            }
        }

        let goodHazard = """
        {
          schemaVersion: 1, id: 'port-hz', name: 'Port Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'net.listenerState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let portsTable = try #require(pack.panels["devPorts"]?.widgets.first { $0.kind == .table })
        let lanRow = DevPortRow(pid: 80, processName: "caddy", port: 8080, bindLabel: "0.0.0.0 LAN", isLanExposed: true, clientCount: 4, footprintBytes: 32 * 1_048_576)
        let localRow = DevPortRow(pid: 90, processName: "next-dev", port: 3000, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 2, footprintBytes: 256 * 1_048_576)
        let snap = DevPortsSnapshot(
            listeners: [lanRow, localRow], totalListenerCount: 2, lanExposedCount: 1, totalClientCount: 6,
            state: .exposed, status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let frame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, devPorts: snap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(frame.resolveMetric(.netListenerState) == .state("EXPOSED"))
        #expect(frame.resolveMetric(.netListenerCount) == .number(2))
        #expect(frame.resolveMetric(.netLanExposedCount) == .number(1))
        #expect(frame.resolveMetric(.netListenerClients) == .number(6))

        let proj = TableProjector.project(widget: portsTable, availableWidthPt: 520, frame: frame)
        #expect(proj.rows.count == 2)
        #expect(proj.rows[0].cells[0].text == ":8080")
        #expect(proj.rows[0].cells[2].text == "0.0.0.0 LAN" && proj.rows[0].cells[2].tone == .warning)
        #expect(proj.rows[0].highlightTone == .warning)
        #expect(proj.rows[1].cells[0].text == ":3000" && proj.rows[1].cells[2].tone == .muted)

        let eval = RuleEvaluator()
        let res = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 1_000) { frame.resolveMetric($0) }
        #expect(res.perPanel["devPorts"]?.border != nil)

        // Truncated empty scan must not falsely report CLEAR
        let truncEmptySnap = DevPortsSnapshot(
            listeners: [], totalListenerCount: 0, lanExposedCount: 0, totalClientCount: 0,
            state: .clear, truncated: true, status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let truncEmptyFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, devPorts: truncEmptySnap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        let truncEmptyProj = TableProjector.project(widget: portsTable, availableWidthPt: 520, frame: truncEmptyFrame)
        #expect(truncEmptyProj.rows.isEmpty)
        #expect(truncEmptyProj.statusTone == .warning)
        #expect(truncEmptyProj.statusMessage?.contains("PARTIAL SCAN") == true)

        // Truncated non-empty scan includes a partial-scan footer note
        let truncRowsSnap = DevPortsSnapshot(
            listeners: [localRow], totalListenerCount: 1, lanExposedCount: 0, totalClientCount: 2,
            state: .partial, truncated: true, status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let truncRowsFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, devPorts: truncRowsSnap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(truncRowsFrame.resolveMetric(.netListenerState) == .state("PARTIAL"))
        let truncRowsProj = TableProjector.project(widget: portsTable, availableWidthPt: 520, frame: truncRowsFrame)
        #expect(truncRowsProj.rows.count == 1)
        #expect(truncRowsProj.statusTone == .warning)
        #expect(truncRowsProj.statusMessage?.contains("Partial scan") == true)

        // Single-row truncated table attaches inline PARTIAL badge and selects PROCESS (col 1) instead of narrow PORT (col 0)
        var oneRowPorts = portsTable
        oneRowPorts.rows = 1
        let oneRowProj = TableProjector.project(widget: oneRowPorts, availableWidthPt: 520, frame: truncRowsFrame)
        #expect(oneRowProj.rows.count == 1)
        #expect(oneRowProj.rows[0].inlineBadge?.text == "PARTIAL")
        let portCols = oneRowProj.columns
        let portWidths = TableProjector.resolveColumnPixelWidths(columns: portCols, totalPx: 500, gapPx: 6, scale: 1.0)
        let chosenPortBadgeCol = TableProjector.inlineBadgeColumnIndex(
            columns: portCols, colWidths: portWidths, badgeWidthPx: 54, gapPx: 5, minTextPx: 24
        )
        #expect(chosenPortBadgeCol == 1)

        // Ultra-narrow table returns nil so renderer falls back to header bar badge
        let ultraNarrowWidths = TableProjector.resolveColumnPixelWidths(columns: portCols, totalPx: 120, gapPx: 4, scale: 1.0)
        #expect(TableProjector.inlineBadgeColumnIndex(
            columns: portCols, colWidths: ultraNarrowWidths, badgeWidthPx: 64, gapPx: 5, minTextPx: 24
        ) == nil)
    }

    @Test func atlasPackProjectionAndAnomalyRules() throws {
        let src = try #require(BuiltInPacks.source(id: "netwatch"))
        let pack = try PackCompiler.compile(data: Data(src.json5.utf8)).get()
        #expect(pack.requiredGroups.contains(.egressAtlas))
        #expect(pack.requiredGroups.contains(.devPorts))

        for fixture in PackCompiler.standardDisplayFixtures {
            for mode in PackMode.allCases {
                let plan = try PackCompiler.resolveLayout(pack: pack, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                #expect(plan.warnings.isEmpty)
                #expect(plan.requiredGroups.contains(.egressAtlas))
                #expect(plan.resources.ownedRasterBytes <= 24 * 1024 * 1024)
            }
        }

        // Atlas widget rejects bindings other than net.egressFlows
        let badAtlas = """
        {
          schemaVersion: 1, id: 'bad-atlas', name: 'Bad Atlas',
          panels: { p: { widgets: [{ kind: 'atlas', bind: 'net.listeners' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .success = PackCompiler.compile(data: Data(badAtlas.utf8)) {
            Issue.record("Expected atlas widget binding error")
        }

        // Hazard widget accepts net.egressState
        let goodHazard = """
        {
          schemaVersion: 1, id: 'atlas-hz', name: 'Atlas Hazard',
          panels: { p: { widgets: [{ kind: 'hazard', bind: 'net.egressState' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        _ = try PackCompiler.compile(data: Data(goodHazard.utf8)).get()

        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 8 * giB, appBytes: 4 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 25, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)

        let atlasTable = try #require(pack.panels["egressAtlas"]?.widgets.first { $0.kind == .table })
        let anomRow = EgressFlowRow(pid: 50, processName: "curl", remoteAddress: "140.82.114.4", remotePort: 4444, transport: .tcp, region: .usEast, latitude: 39.0, longitude: -77.5, flowCount: 1, isAnomalous: true)
        let normRow = EgressFlowRow(pid: 60, processName: "Safari", remoteAddress: "142.250.190.46", remotePort: 443, transport: .udp, region: .usWest, latitude: 37.4, longitude: -122.1, flowCount: 3, isAnomalous: false)
        let snap = EgressAtlasSnapshot(
            flows: [anomRow, normRow], totalFlowCount: 4, uniqueEndpointCount: 2, regionCount: 2, anomalyCount: 1,
            state: .anomaly, truncated: false, status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let frame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, egressAtlas: snap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(frame.resolveMetric(.netEgressState) == .state("ANOMALY"))
        #expect(frame.resolveMetric(.netEgressFlowCount) == .number(4))
        #expect(frame.resolveMetric(.netEgressEndpointCount) == .number(2))
        #expect(frame.resolveMetric(.netEgressRegionCount) == .number(2))
        #expect(frame.resolveMetric(.netEgressAnomalyCount) == .number(1))

        let proj = TableProjector.project(widget: atlasTable, availableWidthPt: 520, frame: frame)
        #expect(proj.rows.count == 2)
        #expect(proj.rows[0].cells[0].text == "curl")
        #expect(proj.rows[0].cells[2].text == "US-East" && proj.rows[0].cells[2].tone == .critical)
        #expect(proj.rows[0].cells[3].text == ":4444" && proj.rows[0].highlightTone == .critical)
        #expect(proj.rows[1].cells[3].text == "U:443" && proj.rows[1].highlightTone == nil)

        // Anomaly triggers hazard chrome on egressAtlas panel
        let eval = RuleEvaluator()
        let res = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 1_000) { frame.resolveMetric($0) }
        #expect(res.perPanel["egressAtlas"]?.chrome == .hazard)

        // Truncated empty scan reports PARTIAL SCAN (not CLEAR)
        let truncEmptySnap = EgressAtlasSnapshot(
            flows: [], totalFlowCount: 0, uniqueEndpointCount: 0, regionCount: 0, anomalyCount: 0,
            state: .partial, truncated: true, status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000)
        )
        let truncEmptyFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000, cpu: cpu, memory: mem, network: net, quantized: quant, egressAtlas: truncEmptySnap),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        #expect(truncEmptyFrame.resolveMetric(.netEgressState) == .state("PARTIAL"))
        let truncEmptyProj = TableProjector.project(widget: atlasTable, availableWidthPt: 520, frame: truncEmptyFrame)
        #expect(truncEmptyProj.rows.isEmpty && truncEmptyProj.statusTone == .warning)
        #expect(truncEmptyProj.statusMessage?.contains("PARTIAL SCAN") == true)
    }

    @Test func composableModulesAutoCollapseRedistributionAndFlushTableMetrics() throws {
        // Every PanelModule compiles cleanly with token inheritance and zero warnings
        for mod in PanelModule.allCases {
            let json = """
            {
              schemaVersion: 1, id: 'mod-\(mod.rawValue.lowercased())', name: 'Mod \(mod.rawValue)',
              tokens: { bg: '#0b0d12cc', ink: '#f2f4f8ff', muted: '#9aa4b5ff', hairline: '#ffffff20' },
              panels: { p: { module: '\(mod.rawValue)' } },
              layouts: {
                full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
                compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
              }
            }
            """
            let compiled = try PackCompiler.compile(data: Data(json.utf8)).get()
            let f = PackCompiler.standardDisplayFixtures[0]
            let plan = try PackCompiler.resolveLayout(pack: compiled, mode: .full, displaySize: f.size, visibleRect: f.visibleRect, backingScale: f.backingScale)
            #expect(plan.warnings.isEmpty && plan.panels.count == 1)
        }

        // Reject invalid module combinations
        let bothModAndWidgets = """
        {
          schemaVersion: 1, id: 'bad-mod', name: 'Bad',
          panels: { p: { module: 'agents', widgets: [{ kind: 'text', text: 'HI', color: '#ffffff' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .success = PackCompiler.compile(data: Data(bothModAndWidgets.utf8)) {
            Issue.record("Expected panel with both module and widgets to fail")
        }

        let rowsWithoutMod = """
        {
          schemaVersion: 1, id: 'bad-rows', name: 'Bad Rows',
          panels: { p: { rows: 5, widgets: [{ kind: 'text', text: 'HI', color: '#ffffff' }] } },
          layouts: { full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }, compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] } }
        }
        """
        if case .success = PackCompiler.compile(data: Data(rowsWithoutMod.utf8)) {
            Issue.record("Expected rows without module to fail")
        }

        // Auto-collapse in workstation: hiding aiQuotas redistributes vertical height cleanly across agents & devPorts,
        // keeps sibling columns fixed, and preserves .aiQuotas in requiredGroups so feed creation auto-reveals it!
        let ws = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let laptop = PackCompiler.standardDisplayFixtures[0]
        let visiblePlan = try PackCompiler.resolveLayout(pack: ws, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: [])
        let collapsedPlan = try PackCompiler.resolveLayout(pack: ws, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: ["aiQuotas"])

        #expect(visiblePlan.panels.count == 9)
        #expect(collapsedPlan.panels.count == 8)
        #expect(collapsedPlan.panels.first { $0.panel.id == "aiQuotas" } == nil)
        #expect(collapsedPlan.requiredGroups.contains(.aiQuotas))

        let visAgents = try #require(visiblePlan.panels.first { $0.panel.id == "agents" })
        let visPorts = try #require(visiblePlan.panels.first { $0.panel.id == "devPorts" })
        let colAgents = try #require(collapsedPlan.panels.first { $0.panel.id == "agents" })
        let colPorts = try #require(collapsedPlan.panels.first { $0.panel.id == "devPorts" })
        #expect(colAgents.rect.height > visAgents.rect.height + 50)
        #expect(colPorts.rect.height > visPorts.rect.height + 50)
        // Top of agents and bottom of devPorts stay flush with column 0 bounds, separated by the 10pt grid gap
        #expect(abs(colAgents.rect.y - visAgents.rect.y) <= 1.0)
        #expect(abs((colPorts.rect.y + colPorts.rect.height) - (visPorts.rect.y + visPorts.rect.height)) <= 1.0)
        #expect(abs(colPorts.rect.y - (colAgents.rect.y + colAgents.rect.height) - 10.0) <= 1.5)
        // Center column (egressAtlas) did not move
        let visAtlas = try #require(visiblePlan.panels.first { $0.panel.id == "egressAtlas" })
        let colAtlas = try #require(collapsedPlan.panels.first { $0.panel.id == "egressAtlas" })
        #expect(visAtlas.rect == colAtlas.rect)

        // TelemetryFrame.hiddenPanels(for:) only hides aiQuotas after aiQuotas has sampled & confirmed UNAVAILABLE
        let cpu = CPUSnapshot(totalBusy: 0.2, user: 0.15, system: 0.05, idle: 0.8, perCoreBusy: [], perfLevels: [])
        let mem = MemorySnapshot(pressure: .normal, totalBytes: 16_000_000_000, usedBytes: 8_000_000_000, appBytes: 4_000_000_000, wiredBytes: 2_000_000_000, compressedBytes: 2_000_000_000, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let quant = QuantizedTelemetry(cpuPercent: 20, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0)
        let unsampledFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 1, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: nil), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(unsampledFrame.hiddenPanels(for: ws).isEmpty)
        let missingAI = AIQuotaSnapshot(burnState: .unavailable, status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: 2))
        let missingFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 2, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: missingAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(missingFrame.hiddenPanels(for: ws) == ["aiQuotas"])
        // Permission-denied and malformed-JSON feeds keep the panel visible so diagnostics are never hidden
        let deniedAI = AIQuotaSnapshot(burnState: .unavailable, errorReason: "Feeds directory must be mode 0700", status: DomainStatus(freshness: .permissionDenied, updatedMonotonicNs: 2))
        let deniedFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 2, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: deniedAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(deniedFrame.hiddenPanels(for: ws).isEmpty)
        let invalidAI = AIQuotaSnapshot(burnState: .unavailable, errorReason: "Invalid JSON", status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: 2))
        let invalidFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 2, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: invalidAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(invalidFrame.hiddenPanels(for: ws).isEmpty)
        // Preserving previous collapse state when unsampled prevents multi-display occlusion rebuilds;
        // scoping to active layout's collapsiblePanelIDs prevents compact-mode rebuilds.
        #expect(unsampledFrame.hiddenPanels(for: ws, among: visiblePlan.collapsiblePanelIDs, preserving: ["aiQuotas"]) == ["aiQuotas"])
        let compactPlan = try PackCompiler.resolveLayout(pack: ws, mode: .compact, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale)
        #expect(compactPlan.collapsiblePanelIDs.isEmpty)
        #expect(missingFrame.hiddenPanels(for: ws, among: compactPlan.collapsiblePanelIDs).isEmpty)

        let liveAI = AIQuotaSnapshot(providers: [AIQuotaProviderRow(id: "c", name: "Claude", window: "5h", usedFraction: 0.4, paceLevel: .onPace, status: .ok)], burnState: .nominal, status: DomainStatus(freshness: .live, updatedMonotonicNs: 3))
        let liveFrame = TelemetryFrame(snapshot: TelemetrySnapshot(monotonicNs: 3, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: liveAI), cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
        #expect(liveFrame.hiddenPanels(for: ws).isEmpty)

        // Single-panel collapsible pack stays valid when collapsed (hasCollapsedPanels = true) and keeps .aiQuotas active to recover
        let singleOptionalPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'opt-only', name: 'Optional Only',
          panels: { q: { module: 'aiQuotas', collapseWhenUnavailable: 'ai.quotaState' } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'q', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'q', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let emptyOptPlan = try PackCompiler.resolveLayout(pack: singleOptionalPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: ["q"])
        #expect(emptyOptPlan.panels.isEmpty && emptyOptPlan.hasCollapsedPanels && emptyOptPlan.collapsiblePanelIDs == ["q"])
        #expect(emptyOptPlan.requiredGroups.contains(.aiQuotas))

        // Cross-domain collapse condition requests its capability group EVEN WHILE VISIBLE
        let crossDomainPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'cross-col', name: 'Cross Collapse',
          panels: { c: { module: 'cpu', collapseWhenUnavailable: 'ai.quotaState' } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'c', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'c', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let crossVisiblePlan = try PackCompiler.resolveLayout(pack: crossDomainPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: [])
        #expect(crossVisiblePlan.requiredGroups.contains(.aiQuotas))

        // Redistribution only expands column segments where a hidden cell freed space; intentional empty cells stay untouched
        let intentionalGapPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'gap-test', name: 'Gap Test',
          panels: {
            bl: { module: 'cpu' },
            tr: { module: 'aiQuotas', collapseWhenUnavailable: 'ai.quotaState' },
            br: { module: 'sentinel' }
          },
          layouts: {
            full: { regions: [{ cols: ['1fr', '1fr'], rows: ['1fr', '1fr'], cells: [
              { panel: 'bl', cell: [0,1,1,1] },
              { panel: 'tr', cell: [1,0,1,1] },
              { panel: 'br', cell: [1,1,1,1] }
            ] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'bl', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let gapVis = try PackCompiler.resolveLayout(pack: intentionalGapPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: [])
        let gapCol = try PackCompiler.resolveLayout(pack: intentionalGapPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: ["tr"])
        let blVis = try #require(gapVis.panels.first { $0.panel.id == "bl" })
        let blCol = try #require(gapCol.panels.first { $0.panel.id == "bl" })
        let brVis = try #require(gapVis.panels.first { $0.panel.id == "br" })
        let brCol = try #require(gapCol.panels.first { $0.panel.id == "br" })
        // Column 0 had no hidden panel -> bottom-left panel keeps its intentional top-left empty gap
        #expect(blVis.rect == blCol.rect)
        // Column 1 hid top-right -> bottom-right panel reclaims the vacated top-right space
        #expect(brCol.rect.height > brVis.rect.height + 100)

        // Same-column intentional gap: 3-row grid with empty [0,0], hidden [0,1], visible [0,2], full right [1,0..2].
        // Hiding [0,1] expands [0,2] into [0,1] ONLY while leaving the intentional [0,0] gap intact.
        let sameColGapPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'same-col-gap', name: 'Same Column Gap',
          panels: {
            mid: { module: 'aiQuotas', collapseWhenUnavailable: 'ai.quotaState' },
            bot: { module: 'cpu' },
            right: { module: 'sentinel' }
          },
          layouts: {
            full: { regions: [{ cols: ['1fr', '1fr'], rows: ['1fr', '1fr', '1fr'], cells: [
              { panel: 'mid', cell: [0,1,1,1] },
              { panel: 'bot', cell: [0,2,1,1] },
              { panel: 'right', cell: [1,0,1,3] }
            ] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'bot', cell: [0,0,1,1] }] }] }
          }
        }
        """.utf8)).get()
        let sameGapVis = try PackCompiler.resolveLayout(pack: sameColGapPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: [])
        let sameGapCol = try PackCompiler.resolveLayout(pack: sameColGapPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale, hiddenPanels: ["mid"])
        let midVis = try #require(sameGapVis.panels.first { $0.panel.id == "mid" })
        let botVis = try #require(sameGapVis.panels.first { $0.panel.id == "bot" })
        let botCol = try #require(sameGapCol.panels.first { $0.panel.id == "bot" })
        let rightVis = try #require(sameGapVis.panels.first { $0.panel.id == "right" })
        // botCol starts at midVis.rect.y (not rightVis.rect.y at row 0!) and spans rows 1..2
        #expect(abs(botCol.rect.y - midVis.rect.y) <= 1.0)
        #expect(botCol.rect.y > rightVis.rect.y + 100)
        #expect(botCol.rect.height > botVis.rect.height + 100)
        #expect(abs((botCol.rect.y + botCol.rect.height) - (botVis.rect.y + botVis.rect.height)) <= 1.0)

        // Wide tables span 100% flush width with quantized 0.125x scale steps; hero text stays crisp Retina
        let wide = PackCompiler.tableSurfaceMetrics(widthPt: 1200, heightPt: 260, rows: 10, fontSize: 11.5, backingScale: 2.0)
        #expect(wide.ptWidth == 1200.0)
        #expect(wide.pixelWidth * wide.pixelHeight <= 240_000)
        #expect((wide.scale * 8.0).rounded() == wide.scale * 8.0)
        let narrow = PackCompiler.tableSurfaceMetrics(widthPt: 420, heightPt: 120, rows: 5, fontSize: 11.0, backingScale: 2.0)
        #expect(narrow.ptWidth == 420.0 && narrow.scale == 2.0)
        let heroText = PackCompiler.textSurfaceMetrics(widthPt: 640, heightPt: 44, fontSize: 28, backingScale: 2.0)
        #expect(heroText.scale == 2.0)

        // Workstation aiQuotas table allocates 9 rows so 8 accounts + the TODAY/TOK/CACHE footer all render without dropping the 8th account.
        let wsPack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let wsPlan = try PackCompiler.resolveLayout(pack: wsPack, mode: .full, displaySize: laptop.size, visibleRect: laptop.visibleRect, backingScale: laptop.backingScale)
        let quotaPanel = try #require(wsPlan.panels.first { $0.panel.id == "aiQuotas" })
        let quotaTable = try #require(quotaPanel.widgets.first { $0.widget.kind == .table })
        #expect(quotaTable.widget.rows == 9)
        let eightProviders = (1...8).map { i in
            AIQuotaProviderRow(
                id: "p\(i)", name: "Provider \(i)", window: "7d",
                usedFraction: Double(i) * 0.1, paceLevel: .onPace, status: .ok
            )
        }
        let eightQuota = AIQuotaSnapshot(
            providers: eightProviders,
            burnState: .nominal,
            maxUsedFraction: 0.8,
            todayCostUsd: 1.25,
            todayTokens: 50_000,
            cacheHitFraction: 0.4,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000_000_000)
        )
        let eightFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000_000_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: eightQuota),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil
        )
        let projectedQuotas = TableProjector.project(widget: quotaTable.widget, availableWidthPt: quotaTable.rect.width, frame: eightFrame)
        #expect(projectedQuotas.rows.count == 8)
        #expect(projectedQuotas.statusMessage?.contains("TODAY $1.25") == true)

        // Reset duration formatting uses compact Xd Yh when > 24h and preserves minute precision up to 24h
        #expect(formatResetDuration(152 * 3_600 + 23 * 60) == "6d 8h")
        #expect(formatResetDuration(75 * 3_600 + 52 * 60) == "3d 4h")
        #expect(formatResetDuration(25 * 3_600 + 10 * 60) == "1d 1h")
        #expect(formatResetDuration(24 * 3_600) == "24h 0m")
        #expect(formatResetDuration(14 * 3_600 + 8 * 60) == "14h 8m")
        #expect(formatResetDuration(27 * 60) == "27m")

        // Every theme has distinct frame, header, pill, meter, plot, matrix, and atlas design grammar
        #expect(Set(PackTheme.all.map(\.style.frameStyle)).count == PackTheme.all.count)
        #expect(Set(PackTheme.all.map(\.style.headerStyle)).count == PackTheme.all.count)
        #expect(Set(PackTheme.all.map(\.style.pillStyle)).count == PackTheme.all.count)
        #expect(Set(PackTheme.all.map(\.style.meterStyle)).count == PackTheme.all.count)
        #expect(Set(PackTheme.all.map(\.style.plotMark)).count == PackTheme.all.count)
        #expect(Set(PackTheme.all.map(\.style.matrixMark)).count == PackTheme.all.count)
        #expect(Set(PackTheme.all.map(\.style.atlasMark)).count == PackTheme.all.count)

        // LCARS Deck full panels allocate left elbow rail insets while compact strips degrade cleanly
        let lcarsPack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8), theme: PackTheme.theme(for: .deck)).get()
        let lcarsFull = try PackCompiler.resolveLayout(pack: lcarsPack, mode: .full, displaySize: PackSize(width: 1440, height: 900), visibleRect: PackRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2)
        let lcarsAgents = try #require(lcarsFull.panels.first { $0.panel.id == "agents" })
        #expect(!lcarsAgents.chromeLayout.isCompact)
        #expect(lcarsAgents.chromeLayout.lcarsRailWidth >= 10)
        #expect(lcarsAgents.chromeLayout.hasHeaderWidget)
        #expect(lcarsAgents.chromeLayout.contentInsets.left > lcarsAgents.panel.inset)
        let lcarsCompact = try PackCompiler.resolveLayout(pack: lcarsPack, mode: .compact, displaySize: PackSize(width: 1440, height: 900), visibleRect: PackRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2)
        let lcarsStrip = try #require(lcarsCompact.panels.first)
        #expect(lcarsStrip.chromeLayout.isCompact)

        // Every built-in view compiles and passes layout + contrast checks under every built-in theme
        for view in BuiltInPacks.all {
            for theme in PackTheme.all {
                let compiled = try PackCompiler.compile(data: Data(view.json5.utf8), theme: theme).get()
                for fixture in PackCompiler.standardDisplayFixtures {
                    for mode in PackMode.allCases {
                        let plan = try PackCompiler.resolveLayout(pack: compiled, mode: mode, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
                        #expect(plan.warnings.isEmpty, "Warnings for \(view.id) x \(theme.id.rawValue) [\(fixture.name)/\(mode.rawValue)]: \(plan.warnings)")
                        #expect(plan.resources.ownedRasterBytes <= 24 * 1024 * 1024)
                    }
                }
            }
        }

        // Config parses/serializes ai_quotas_display = used | remaining (with left alias)
        let remCfg = UnderlayConfig.parse("ai_quotas_display = remaining\n")
        #expect(remCfg.aiQuotasDisplay == .remaining)
        #expect(UnderlayConfig.parse(remCfg.serialize()).aiQuotasDisplay == .remaining)
        #expect(UnderlayConfig.parse("ai_quotas_display = left\n").aiQuotasDisplay == .remaining)
        #expect(UnderlayConfig.parse("").aiQuotasDisplay == .used)

        // Remaining (% Left) projection flips headers, bar fill, pace marker, weekly sub-bar, and % text while keeping critical tones
        let remRows = [
            AIQuotaProviderRow(
                id: "codex-ok", name: "Codex Personal", window: "7d",
                usedFraction: 0.06, elapsedFraction: 0.92, weeklyUsedFraction: 0.10,
                paceDelta: -0.86, paceLevel: .cool, resetInSeconds: 152 * 3_600 + 23 * 60, status: .ok
            ),
            AIQuotaProviderRow(
                id: "codex-full", name: "Codex Work", window: "7d",
                usedFraction: 1.0, elapsedFraction: 0.92,
                paceDelta: 0.08, paceLevel: .critical, resetInSeconds: 14 * 3_600 + 5 * 60, status: .exhausted
            ),
        ]
        let remQuota = AIQuotaSnapshot(
            providers: remRows, burnState: .critical, maxUsedFraction: 1.0,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000_000_000)
        )
        let remFrame = TelemetryFrame(
            snapshot: TelemetrySnapshot(monotonicNs: 1_000_000_000, cpu: cpu, memory: mem, network: net, quantized: quant, aiQuotas: remQuota),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [],
            packError: nil, aiQuotasDisplay: .remaining
        )
        let remProj = TableProjector.project(widget: quotaTable.widget, availableWidthPt: 460, frame: remFrame)
        #expect(remProj.columns.first { $0.field == .quotaBar }?.label == "REMAINING")
        #expect(remProj.columns.first { $0.field == .usedPct }?.label == "LEFT")
        #expect(remProj.rows.count == 2)
        // Row 0: 6% used -> 94% left, bar=0.94, marker=0.08, sub=0.90, reset="6d 8h"
        let r0Bar = remProj.rows[0].cells[2]
        let r0Pct = remProj.rows[0].cells[3]
        let r0Rst = remProj.rows[0].cells[5]
        #expect(r0Pct.text == "94%" && r0Pct.tone == .neutral)
        #expect(abs((r0Bar.meterValue ?? -1) - 0.94) < 0.001)
        #expect(abs((r0Bar.meterMarker ?? -1) - 0.08) < 0.001)
        #expect(abs((r0Bar.meterSubValue ?? -1) - 0.90) < 0.001)
        #expect(r0Rst.text == "6d 8h")
        // Row 1: 100% used -> 0% left with critical tone preserved, reset="14h 5m"
        let r1Pct = remProj.rows[1].cells[3]
        let r1Rst = remProj.rows[1].cells[5]
        #expect(r1Pct.text == "0%" && r1Pct.tone == .critical)
        #expect(r1Rst.text == "14h 5m")
    }

    @Test func stalePackFallbackAndExplicitChromeInsets() throws {
        // Retired or missing pack IDs resolve to the built-in fallback descriptor instead of leaking stale IDs.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("underlay-stale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = PackStore(packsDirectory: tmpDir, theme: PackTheme.theme(for: .terminal))
        let resolvedUnknown = store.resolveDescriptor(for: "retired-pack")
        #expect(resolvedUnknown.id == BuiltInPacks.defaultID)
        #expect(resolvedUnknown.name == "Workstation")
        let resolvedKnown = store.resolveDescriptor(for: "netwatch")
        #expect(resolvedKnown.id == "netwatch")

        // role: "header" is only valid on text widgets.
        let badRoleJSON = """
        {
          schemaVersion: 1, id: 'bad-role', name: 'Bad Role',
          panels: {
            p: { widgets: [{ kind: 'trace', role: 'header', bind: 'cpu.history' }] }
          },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] }
          }
        }
        """
        switch PackCompiler.compile(data: Data(badRoleJSON.utf8)) {
        case .success:
            Issue.record("Expected role: 'header' on non-text widget to fail compilation")
        case .failure(let err):
            #expect(err.message.contains("role"))
        }

        // Explicit chrome: "none" or "box" override keeps uniform panel insets across themes (including Deck and Flight Deck).
        let explicitChromeJSON = """
        {
          schemaVersion: 1, id: 'explicit-chrome', name: 'Explicit Chrome',
          panels: {
            bare: { chrome: 'none', inset: 10, widgets: [{ kind: 'text', role: 'header', text: 'BARE' }] },
            boxed: { chrome: 'box', inset: 12, cornerRadius: 90, widgets: [{ kind: 'text', role: 'header', text: 'BOX\\tOK' }] }
          },
          layouts: {
            full: { regions: [{ cols: ['1fr', '1fr'], rows: ['1fr'], cells: [{ panel: 'bare', cell: [0,0,1,1] }, { panel: 'boxed', cell: [1,0,1,1] }] }] },
            compact: { regions: [{ cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'bare', cell: [0,0,1,1] }] }] }
          }
        }
        """
        for themeID in [PackThemeID.deck, .flight, .noir, .terminal] {
            let themedPack = try PackCompiler.compile(data: Data(explicitChromeJSON.utf8), theme: PackTheme.theme(for: themeID)).get()
            let themedPlan = try PackCompiler.resolveLayout(
                pack: themedPack, mode: .full,
                displaySize: PackSize(width: 1440, height: 900),
                visibleRect: PackRect(x: 0, y: 0, width: 1440, height: 900),
                backingScale: 2
            )
            let barePanel = try #require(themedPlan.panels.first { $0.panel.id == "bare" })
            #expect(barePanel.panel.hasExplicitChrome)
            #expect(barePanel.chromeLayout.lcarsRailWidth == 0)
            #expect(barePanel.chromeLayout.contentInsets == PackInsets(uniform: 10))
            let boxedPanel = try #require(themedPlan.panels.first { $0.panel.id == "boxed" })
            #expect(boxedPanel.panel.hasExplicitChrome)
            #expect(boxedPanel.chromeLayout.lcarsRailWidth == 0)
            #expect(boxedPanel.chromeLayout.contentInsets == PackInsets(uniform: 12))
        }
    }

    @Test func telemetryTraceCodecAndDeterministicReplay() throws {
        func makeSnap(
            ns: UInt64, cpuBusy: Double, memPressure: MemoryPressureLevel,
            powerUpdatedNs: UInt64, watts: Double,
            rttMs: Double, rttGenAt: Double,
            sentinelFlag: ProcessFlag?,
            aiBurn: AIQuotaBurnState?
        ) -> TelemetrySnapshot {
            let cpu = CPUSnapshot(totalBusy: cpuBusy, user: cpuBusy * 0.75, system: cpuBusy * 0.25, idle: max(0, 1 - cpuBusy), perCoreBusy: [cpuBusy, cpuBusy * 0.5], perfLevels: [])
            let giB: UInt64 = 1_073_741_824
            let mem = MemorySnapshot(pressure: memPressure, totalBytes: 32 * giB, usedBytes: 16 * giB, appBytes: 10 * giB, wiredBytes: 4 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 4 * giB, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.5)
            let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 25_000, txBytesPerSec: 8_000, isBaseline: false)
            let quant = QuantizedTelemetry(cpuPercent: Int((cpuBusy * 100).rounded()), memoryPercent: 50, memoryPressure: memPressure, networkInterface: "en0", rxKBPerSec: 24, txKBPerSec: 8)
            let power = PowerSnapshot(
                source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
                batteryFraction: 0.80, batteryWatts: -watts, systemWatts: watts, thermalLevel: .nominal,
                sleepAssertions: [], totalSleepAssertionCount: 0, assertionsAvailable: true,
                status: DomainStatus(freshness: .live, updatedMonotonicNs: powerUpdatedNs)
            )
            let route = NetworkRouteSnapshot(
                linkState: .online, interfaceName: "en0", hardwareKind: "Wi-Fi",
                tunnelMode: .direct, rttMs: rttMs, rttTarget: "1.1.1.1",
                rttFreshness: .live, rttGeneratedAtUnixSeconds: rttGenAt,
                status: DomainStatus(freshness: .live, updatedMonotonicNs: ns)
            )
            let runaways: [ProcessRow] = sentinelFlag.map { flag in
                [ProcessRow(key: ProcessKey(pid: 900, startAbstime: 1), name: "worker", cpuPercent: flag == .highCpu ? 240 : 12, footprintBytes: 256 * 1_048_576, flag: flag, pkgWakeupsPerSec: flag == .wakeups ? 600 : 10)]
            } ?? []
            let procs = ProcessSnapshot(
                topCpu: runaways, topMem: runaways, deniedCount: 0, otherCpuPercent: nil, isBaseline: false,
                runaways: runaways, topWakeups: runaways, totalPkgWakeupsPerSec: 600,
                observedCount: 1, status: DomainStatus(freshness: .live, updatedMonotonicNs: ns)
            )
            let ai: AIQuotaSnapshot
            if let burn = aiBurn {
                ai = AIQuotaSnapshot(
                    providers: [AIQuotaProviderRow(id: "claude", name: "Claude", window: "5h", usedFraction: burn == .critical ? 1.0 : 0.2, elapsedFraction: 0.3, paceDelta: 0.2, paceLevel: burn == .critical ? .critical : .cool, resetInSeconds: 3600, status: burn == .critical ? .exhausted : .ok)],
                    burnState: burn, maxUsedFraction: burn == .critical ? 1.0 : 0.2,
                    status: DomainStatus(freshness: .live, updatedMonotonicNs: ns)
                )
            } else {
                ai = AIQuotaSnapshot(providers: [], burnState: .unavailable, status: DomainStatus(freshness: .unavailable, updatedMonotonicNs: ns))
            }
            return TelemetrySnapshot(monotonicNs: ns, wallUnixSeconds: 1_765_000_000 + Double(ns) / 1e9, cpu: cpu, memory: mem, network: net, quantized: quant, processes: procs, power: power, aiQuotas: ai, networkRoute: route)
        }

        // Frame 0: nominal CPU, sentinel=wakeups ($warn), aiQuotas=critical (hazard), rttGenAt=100
        // Frame 1: CPU spike > 80%, sentinel escalates wakeups->runaway ($crit, same chrome!), same cached power+RTT gen, aiQuotas still critical
        // Frame 2: CPU recovers, sentinel clears, new power+RTT gen, aiQuotas collapses to unavailable (must emit EXIT!)
        let snaps = [
            makeSnap(ns: 1_000_000_000, cpuBusy: 0.20, memPressure: .normal, powerUpdatedNs: 1_000_000_000, watts: 12.0, rttMs: 14.0, rttGenAt: 100.0, sentinelFlag: .wakeups, aiBurn: .critical),
            makeSnap(ns: 2_000_000_000, cpuBusy: 0.92, memPressure: .normal, powerUpdatedNs: 1_000_000_000, watts: 12.0, rttMs: 14.0, rttGenAt: 100.0, sentinelFlag: .highCpu, aiBurn: .critical),
            makeSnap(ns: 3_000_000_000, cpuBusy: 0.35, memPressure: .normal, powerUpdatedNs: 3_000_000_000, watts: 18.5, rttMs: 21.5, rttGenAt: 160.0, sentinelFlag: nil, aiBurn: nil),
        ]

        // NDJSON round-trip for both LF and CRLF line endings with blank lines
        let encoded = try TelemetryTraceCodec.encodeNDJSON(snaps)
        let lfWithBlanks = Data(("\n" + String(decoding: encoded, as: UTF8.self) + "\n\n").utf8)
        let decodedLF = try TelemetryTraceCodec.decodeNDJSON(lfWithBlanks)
        #expect(decodedLF == snaps)
        let crlfData = Data(String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: "\n", with: "\r\n").utf8)
        let decodedCRLF = try TelemetryTraceCodec.decodeNDJSON(crlfData)
        #expect(decodedCRLF == snaps)

        // Reject unsupported schemaVersion and empty trace
        #expect(throws: TelemetryTraceError.self) {
            _ = try TelemetryTraceCodec.decodeLine(#"{"schemaVersion":99,"snapshot":{}}"#, lineNumber: 4)
        }
        #expect(throws: TelemetryTraceError.self) {
            _ = try TelemetryTraceCodec.decodeNDJSON(Data("   \r\n\n".utf8))
        }

        // History deduplication on cached power timestamp AND RTT feed generation timestamp
        let frames = TelemetryTraceReplayer.replayFrames(decodedLF)
        #expect(frames.count == 3)
        #expect(frames[2].cpuHistory == [0.20, 0.92, 0.35])
        #expect(frames[2].powerSystemWattsHistory == [12.0, 18.5])
        #expect(frames[2].netRttHistory == [14.0, 21.5])

        // Deterministic evaluation against Workstation detects CPU rule enter/exit, multi-tier sentinel escalation, and collapsed aiQuotas EXIT
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let fixture = PackCompiler.standardDisplayFixtures[0]
        let eval1 = try TelemetryTraceReplayer.evaluate(
            snapshots: decodedLF, pack: pack, mode: .full,
            displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale
        )
        let eval2 = try TelemetryTraceReplayer.evaluate(
            snapshots: decodedLF, pack: pack, mode: .full,
            displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale
        )
        #expect(eval1.frameCount == 3)
        #expect(eval1.frameTimesUs.count == 3)
        #expect(eval1.ruleActivations == eval2.ruleActivations)
        #expect(eval1.ruleTransitions == eval2.ruleTransitions)
        #expect(eval1.collapseTransitions == 1)
        #expect(eval1.ruleActivations["cpu"] == 1)
        #expect(eval1.ruleTransitions.contains { $0.panelID == "cpu" && $0.frameIndex == 1 && $0.entered })
        #expect(eval1.ruleTransitions.contains { $0.panelID == "cpu" && $0.frameIndex == 2 && !$0.entered })
        // Multi-tier sentinel escalation (wakeups -> runaway changes border/accent with same chrome) emits transitions at frame 0, 1, and exit at 2
        #expect(eval1.ruleTransitions.contains { $0.panelID == "sentinel" && $0.frameIndex == 0 && $0.entered })
        #expect(eval1.ruleTransitions.contains { $0.panelID == "sentinel" && $0.frameIndex == 1 && $0.entered })
        #expect(eval1.ruleTransitions.contains { $0.panelID == "sentinel" && $0.frameIndex == 2 && !$0.entered })
        // Collapsing rule-active aiQuotas panel on frame 2 emits EXIT
        #expect(eval1.ruleTransitions.contains { $0.panelID == "aiQuotas" && $0.frameIndex == 0 && $0.entered })
        #expect(eval1.ruleTransitions.contains { $0.panelID == "aiQuotas" && $0.frameIndex == 2 && !$0.entered })
        #expect(eval1.journalEvents == eval2.journalEvents)
        #expect(!eval1.journalEvents.isEmpty)
        #expect(eval1.finalAttention == .nominal)
        #expect(eval1.finalProvenance.isEmpty)
    }

    @Test func attentionSpineProvenanceAndEventJournal() throws {
        func makeFrame(
            ns: UInt64,
            wall: Double,
            cpuBusy: Double = 0.2,
            pressure: MemoryPressureLevel = .normal,
            thermal: ThermalLevel = .nominal,
            topCpu: [ProcessRow] = [],
            topMem: [ProcessRow] = [],
            runaways: [ProcessRow] = [],
            linkState: NetworkLinkState = .online,
            tunnelMode: NetworkTunnelMode = .direct,
            vpnIface: String? = nil
        ) -> TelemetryFrame {
            let giB: UInt64 = 1_073_741_824
            let cpu = CPUSnapshot(totalBusy: cpuBusy, user: cpuBusy, system: 0, idle: max(0, 1 - cpuBusy), perCoreBusy: [cpuBusy], perfLevels: [])
            let mem = MemorySnapshot(pressure: pressure, totalBytes: 32 * giB, usedBytes: 18 * giB, appBytes: 12 * giB, wiredBytes: 4 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 4 * giB, swapUsedBytes: 1 * giB, swapTotalBytes: 2 * giB, pageSize: 16_384, usedFraction: 0.56)
            let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 1000, txBytesPerSec: 500, isBaseline: false)
            let quant = QuantizedTelemetry(cpuPercent: Int((cpuBusy * 100).rounded()), memoryPercent: 56, memoryPressure: pressure, networkInterface: "en0", rxKBPerSec: 1, txKBPerSec: 1)
            let procs = ProcessSnapshot(
                topCpu: topCpu, topMem: topMem, deniedCount: 0, otherCpuPercent: nil, isBaseline: false,
                runaways: runaways, observedCount: max(1, topCpu.count + topMem.count),
                status: DomainStatus(freshness: .live, updatedMonotonicNs: ns)
            )
            let power = PowerSnapshot(
                source: .battery, hasBattery: true, isCharging: false, isCharged: false, isLowPowerMode: false,
                batteryFraction: 0.70, batteryWatts: -18, systemWatts: 18, thermalLevel: thermal,
                sleepAssertions: [], totalSleepAssertionCount: 0, assertionsAvailable: true,
                status: DomainStatus(freshness: .live, updatedMonotonicNs: ns)
            )
            let route = NetworkRouteSnapshot(
                linkState: linkState, interfaceName: "en0", hardwareKind: "Wi-Fi",
                tunnelMode: tunnelMode, vpnInterface: vpnIface,
                status: DomainStatus(freshness: .live, updatedMonotonicNs: ns)
            )
            let snap = TelemetrySnapshot(
                monotonicNs: ns, wallUnixSeconds: wall, cpu: cpu, memory: mem, network: net,
                quantized: quant, processes: procs, power: power, networkRoute: route
            )
            return TelemetryFrame(snapshot: snap, cpuHistory: [cpuBusy], memoryHistory: [0.56], netRxHistory: [1000], netTxHistory: [500], packError: nil)
        }

        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let evaluator = RuleEvaluator()
        var journal = EventJournal(capacity: 4, coalesceWindowSeconds: 60)

        let swiftProc = ProcessRow(key: ProcessKey(pid: 420, startAbstime: 10), name: "swift-frontend", cpuPercent: 612, footprintBytes: 16 * 1_073_741_824)
        let baseWall = 1_765_000_000.0

        // 1. Post-pause resume with critical memory + thermal serious -> records pause gap + onsetObservedAfterResume + causal culprit!
        let f1 = makeFrame(
            ns: 10_000_000_000, wall: baseWall + 10, cpuBusy: 0.90,
            pressure: .critical, thermal: .serious,
            topCpu: [swiftProc], topMem: [swiftProc]
        )
        let e1 = evaluator.evaluate(
            rules: pack.rules, sampleMonotonicNs: f1.snapshot.monotonicNs,
            wallUnixSeconds: f1.snapshot.wallUnixSeconds, isPostPauseResume: true
        ) { f1.resolveMetric($0) }
        #expect(e1.maxAttention == .needsYou)
        #expect(e1.attention(for: "memDisk") == .needsYou)
        #expect(e1.attention(for: "cpu") == .needsYou)
        #expect(e1.attention(for: "agents") == .nominal)
        let memProv = try #require(e1.provenance(for: "memDisk").first { $0.metric == .memoryPressure })
        #expect(memProv.onsetObservedAfterResume)
        #expect(memProv.consecutiveSamples == 1)
        #expect(memProv.explanation(nowMonotonicNs: 10_000_000_000, nowWallUnixSeconds: baseWall + 10).contains("first observed on resume"))

        let emitted1 = journal.fold(
            frame: f1, evaluated: e1,
            isPostPauseResume: true, pauseGapSeconds: 240, pauseReason: .sleeping
        )
        #expect(emitted1.contains { $0.kind == .samplingPaused && $0.summary.contains("4m") && $0.summary.contains("Sleeping") })
        #expect(emitted1.contains { $0.summary.contains("Thermal serious") && $0.summary.contains("swift-frontend 612%") })
        #expect(emitted1.contains { $0.summary.contains("Memory pressure critical") && $0.summary.contains("swift-frontend 16.0G") })

        // 2. Sustained sample (tick 2): no duplicate journal entries, consecutiveSamples increments to 2
        let f2 = makeFrame(
            ns: 12_000_000_000, wall: baseWall + 12, cpuBusy: 0.91,
            pressure: .critical, thermal: .serious,
            topCpu: [swiftProc], topMem: [swiftProc]
        )
        let e2 = evaluator.evaluate(
            rules: pack.rules, sampleMonotonicNs: f2.snapshot.monotonicNs,
            wallUnixSeconds: f2.snapshot.wallUnixSeconds, isPostPauseResume: false
        ) { f2.resolveMetric($0) }
        let memProv2 = try #require(e2.provenance(for: "memDisk").first { $0.metric == .memoryPressure })
        #expect(memProv2.consecutiveSamples == 2)
        let emitted2 = journal.fold(frame: f2, evaluated: e2)
        #expect(emitted2.isEmpty)

        // 3. Recovery + VPN route change -> logs resolved + route change + enforces bounded ring capacity (<= 4)
        let f3 = makeFrame(
            ns: 20_000_000_000, wall: baseWall + 20, cpuBusy: 0.25,
            pressure: .normal, thermal: .nominal,
            linkState: .online, tunnelMode: .tunnel, vpnIface: "utun4"
        )
        // Advance past memDisk holdTicks=2 so critical memory clears cleanly
        _ = evaluator.evaluate(rules: pack.rules, sampleMonotonicNs: 14_000_000_000, wallUnixSeconds: baseWall + 14) { f3.resolveMetric($0) }
        _ = evaluator.evaluate(rules: pack.rules, sampleMonotonicNs: 16_000_000_000, wallUnixSeconds: baseWall + 16) { f3.resolveMetric($0) }
        let e3 = evaluator.evaluate(rules: pack.rules, sampleMonotonicNs: f3.snapshot.monotonicNs, wallUnixSeconds: f3.snapshot.wallUnixSeconds) { f3.resolveMetric($0) }
        #expect(e3.maxAttention == .nominal)
        let emitted3 = journal.fold(frame: f3, evaluated: e3, sentinelSource: "route")
        #expect(emitted3.contains { $0.kind == .attentionCleared })
        #expect(emitted3.contains { $0.kind == .sentinelTrigger && $0.summary.contains("utun4") })
        #expect(journal.events.count <= 4)

        // 4. Opposite VPN connect/disconnect within 60s stay distinct; repeating the same route target coalesces.
        var coalJournal = EventJournal(capacity: 16, coalesceWindowSeconds: 60)
        let fRouteA = makeFrame(ns: 1_000_000_000, wall: baseWall + 1, tunnelMode: .direct)
        let fRouteB = makeFrame(ns: 5_000_000_000, wall: baseWall + 5, tunnelMode: .tunnel, vpnIface: "utun4")
        let fRouteC = makeFrame(ns: 10_000_000_000, wall: baseWall + 10, tunnelMode: .direct)
        let fRouteD = makeFrame(ns: 15_000_000_000, wall: baseWall + 15, tunnelMode: .tunnel, vpnIface: "utun4")
        _ = coalJournal.fold(frame: fRouteA, evaluated: EvaluatedRules())
        _ = coalJournal.fold(frame: fRouteB, evaluated: EvaluatedRules())
        _ = coalJournal.fold(frame: fRouteC, evaluated: EvaluatedRules())
        #expect(coalJournal.events.count == 2)
        #expect(coalJournal.events[0].summary.contains("utun4"))
        #expect(coalJournal.events[0].repeatCount == 1)
        #expect(coalJournal.events[1].summary.contains("Direct"))
        #expect(coalJournal.events[1].repeatCount == 1)
        _ = coalJournal.fold(frame: fRouteD, evaluated: EvaluatedRules())
        #expect(coalJournal.events.count == 2)
        // Coalesced reconnect moves to the tail so newest-first views display it at the top.
        #expect(coalJournal.events[0].summary.contains("Direct"))
        #expect(coalJournal.events[0].repeatCount == 1)
        #expect(coalJournal.events[1].summary.contains("utun4"))
        #expect(coalJournal.events[1].repeatCount == 2)

        // 5. Duplicate sourceKey across two packs (workstation + overview) and overlapping rules never traps.
        let overviewPack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "overview")!.json5.utf8)).get()
        let fHotCpu = makeFrame(ns: 30_000_000_000, wall: baseWall + 30, cpuBusy: 0.92, topCpu: [swiftProc])
        let evalWork = RuleEvaluator().evaluate(rules: pack.rules, sampleMonotonicNs: fHotCpu.snapshot.monotonicNs, wallUnixSeconds: fHotCpu.snapshot.wallUnixSeconds) { fHotCpu.resolveMetric($0) }
        let evalOver = RuleEvaluator().evaluate(rules: overviewPack.rules, sampleMonotonicNs: fHotCpu.snapshot.monotonicNs, wallUnixSeconds: fHotCpu.snapshot.wallUnixSeconds) { fHotCpu.resolveMetric($0) }
        let mergedTwoPacks = EvaluatedRules(
            global: evalWork.global,
            perPanel: evalWork.perPanel,
            provenance: evalWork.provenance + evalOver.provenance,
            panelAttention: evalWork.panelAttention,
            maxAttention: max(evalWork.maxAttention, evalOver.maxAttention)
        )
        var multiPackJournal = EventJournal(capacity: 16)
        let multiEmitted = multiPackJournal.fold(frame: fHotCpu, evaluated: mergedTwoPacks)
        #expect(multiEmitted.contains { $0.sourceKey == "rule:cpu:cpu.total" })
        #expect(multiPackJournal.currentActiveSignals.filter { $0.sourceKey == "rule:cpu:cpu.total" }.count == 1)

        // 6. Huge finite rule threshold (`cpu.total < 1e20`) never traps Int conversion.
        let hugeRule = CompiledRule(
            scope: "cpu", metric: .cpuTotal, op: .lt,
            numericValue: 1e20, clearNumericValue: nil, stateValue: nil,
            holdTicks: 0, set: RuleOverride(border: RGBA8(r: 255, g: 0, b: 0))
        )
        let hugeEval = RuleEvaluator().evaluate(rules: [hugeRule], sampleMonotonicNs: 1_000_000_000, wallUnixSeconds: baseWall) { _ in .number(0.25) }
        #expect(hugeEval.provenance.count == 1)
        #expect(hugeEval.provenance[0].thresholdSummary == "< --")

        // 7. Baseline process sample still resolves memory culprit (topMem needs no delta) and omits bogus 0% CPU bookmark.
        let baselineMemProc = ProcessRow(key: ProcessKey(pid: 1, startAbstime: 1), name: "Xcode", cpuPercent: 0, footprintBytes: 12 * 1_073_741_824)
        let baselineProcs = ProcessSnapshot(
            topCpu: [baselineMemProc], topMem: [baselineMemProc], deniedCount: 0, otherCpuPercent: nil, isBaseline: true,
            observedCount: 1, status: DomainStatus(freshness: .baseline, updatedMonotonicNs: 40_000_000_000)
        )
        let baseSnap = TelemetrySnapshot(
            monotonicNs: 40_000_000_000, wallUnixSeconds: baseWall + 40,
            cpu: f1.snapshot.cpu, memory: f1.snapshot.memory, network: f1.snapshot.network,
            quantized: f1.snapshot.quantized, processes: baselineProcs
        )
        let baselineFrame = TelemetryFrame(snapshot: baseSnap, cpuHistory: [0.2], memoryHistory: [0.56], netRxHistory: [0], netTxHistory: [0], packError: nil)
        #expect(AttentionAssessment.topMemoryCulprit(frame: baselineFrame) == "Xcode 12.0G")
        let bm = JournalSnapshotBookmark.from(frame: baselineFrame)
        #expect(bm.topCulpritName == nil)

        // 8. Partial occluded Sentinel probe (`observedGroups`) preserves unsampled AI quota alerts without false "Resolved".
        var sentinelJournal = EventJournal(capacity: 16)
        let aiCrit = AIQuotaSnapshot(
            providers: [AIQuotaProviderRow(id: "c", name: "Claude", window: "5h", usedFraction: 1.0, elapsedFraction: 0.5, paceDelta: 0.5, paceLevel: .critical, resetInSeconds: 600, status: .exhausted)],
            burnState: .critical, maxUsedFraction: 1.0,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 50_000_000_000)
        )
        var snapWithAI = f3.snapshot
        snapWithAI.monotonicNs = 50_000_000_000
        snapWithAI.aiQuotas = aiCrit
        let frameWithAI = TelemetryFrame(snapshot: snapWithAI, cpuHistory: [0.2], memoryHistory: [0.5], netRxHistory: [0], netTxHistory: [0], packError: nil)
        _ = sentinelJournal.fold(frame: frameWithAI, evaluated: EvaluatedRules())
        #expect(sentinelJournal.currentActiveSignals.contains { $0.sourceKey == "sys:ai-quota" })
        // Now fold an occluded Sentinel probe that did NOT sample `.aiQuotas` (`aiQuotas == nil`).
        var partialSnap = f3.snapshot
        partialSnap.monotonicNs = 55_000_000_000
        partialSnap.aiQuotas = nil
        let partialFrame = TelemetryFrame(snapshot: partialSnap, cpuHistory: [0.2], memoryHistory: [0.5], netRxHistory: [0], netTxHistory: [0], packError: nil)
        let partialEmitted = sentinelJournal.fold(
            frame: partialFrame,
            evaluated: EvaluatedRules(),
            sentinelSource: "route",
            observedGroups: [.coreFast, .processes, .power, .networkRoute]
        )
        #expect(!partialEmitted.contains { $0.kind == .attentionCleared })
        #expect(sentinelJournal.currentActiveSignals.contains { $0.sourceKey == "sys:ai-quota" })

        // 9. clearHistory() preserves active signal state so steady-state alerts do not re-log on the next tick.
        sentinelJournal.clearHistory()
        #expect(sentinelJournal.events.isEmpty)
        let afterClear = sentinelJournal.fold(frame: frameWithAI, evaluated: EvaluatedRules())
        #expect(afterClear.isEmpty)

        // 10. VisualState remains stable across held ticks so unchanged-frame skip stays active,
        // and RuleEvaluator preserves unsampled rules during partial Sentinel probes + expires stale holds on resume.
        let persistentEval = RuleEvaluator()
        let evA = persistentEval.evaluate(rules: pack.rules, sampleMonotonicNs: 60_000_000_000, wallUnixSeconds: baseWall + 60) { f1.resolveMetric($0) }
        let evB = persistentEval.evaluate(rules: pack.rules, sampleMonotonicNs: 62_000_000_000, wallUnixSeconds: baseWall + 62) { f1.resolveMetric($0) }
        #expect(evA.provenance != evB.provenance)
        #expect(evA.visualState == evB.visualState)
        // Post-pause resume into nominal expires pre-pause holdRemaining immediately.
        let evResume = persistentEval.evaluate(
            rules: pack.rules, sampleMonotonicNs: 90_000_000_000,
            wallUnixSeconds: baseWall + 90, isPostPauseResume: true
        ) { f3.resolveMetric($0) }
        #expect(evResume.maxAttention == .nominal)

        // 11. De-escalating needsYou -> notice -> nominal still emits Resolved.
        var stepJournal = EventJournal(capacity: 16)
        let fCritMem = makeFrame(ns: 1_000_000_000, wall: baseWall + 1, pressure: .critical)
        let fWarnMem = makeFrame(ns: 3_000_000_000, wall: baseWall + 3, pressure: .warning)
        let fNormMem = makeFrame(ns: 5_000_000_000, wall: baseWall + 5, pressure: .normal)
        _ = stepJournal.fold(frame: fCritMem, evaluated: EvaluatedRules())
        _ = stepJournal.fold(frame: fWarnMem, evaluated: EvaluatedRules())
        let stepCleared = stepJournal.fold(frame: fNormMem, evaluated: EvaluatedRules())
        #expect(stepCleared.contains { $0.kind == .attentionCleared })
    }

    @Test func quietLeafPalettesPreserveContrastAndScrimAcrossAllThemes() throws {
        let darkWall = RGBA8(r: 12, g: 14, b: 18)
        let midWall = RGBA8(r: 96, g: 102, b: 112)
        for theme in PackTheme.all {
            let pal = theme.style.palette
            let quiet = pal.quieted()
            // Never alter scrim or alert severity colors
            #expect(quiet.bg == pal.bg)
            #expect(quiet.stripBg == pal.stripBg)
            #expect(quiet.warn == pal.warn)
            #expect(quiet.crit == pal.crit)
            // Soften nominal hairline alpha
            #expect(quiet.hairline.a <= pal.hairline.a)
            // Strictly meet WCAG legibility on both dark and mid-tone wallpapers
            let darkBg = quiet.bg.composited(over: darkWall)
            let midBg = quiet.bg.composited(over: midWall)
            #expect(quiet.ink.composited(over: darkBg).contrastRatio(against: darkBg) >= 7.0)
            #expect(quiet.ink.composited(over: midBg).contrastRatio(against: midBg) >= 7.0)
            #expect(quiet.muted.composited(over: darkBg).contrastRatio(against: darkBg) >= 4.5)
            #expect(quiet.muted.composited(over: midBg).contrastRatio(against: midBg) >= 4.5)

            // quietedPanel keeps scrim & geometry intact while softening border alpha
            let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8), theme: theme).get()
            let samplePanel = try #require(pack.panels["cpu"])
            let qPanel = pack.themeStyle.quietedPanel(samplePanel)
            #expect(qPanel.scrim == samplePanel.scrim)
            #expect(qPanel.chrome == samplePanel.chrome)
            #expect(qPanel.border.a <= samplePanel.border.a)
        }
    }

    @Test func ruleEvaluatorObservedGroupsPreservesUnsampledDomains() throws {
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.25, user: 0.2, system: 0.05, idle: 0.75, perCoreBusy: Array(repeating: 0.25, count: 8), perfLevels: [])
        let memWarn = MemorySnapshot(pressure: .critical, totalBytes: 16 * giB, usedBytes: 14 * giB, appBytes: 10 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: giB, swapTotalBytes: 2 * giB, pageSize: 16_384, usedFraction: 0.88)
        let memNorm = MemorySnapshot(pressure: .normal, totalBytes: 16 * giB, usedBytes: 6 * giB, appBytes: 4 * giB, wiredBytes: 1 * giB, compressedBytes: 1 * giB, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16_384, usedFraction: 0.375)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false)
        let aiCrit = AIQuotaSnapshot(
            providers: [AIQuotaProviderRow(id: "c", name: "Claude", window: "5h", usedFraction: 1.0, elapsedFraction: 0.5, paceDelta: 0.5, paceLevel: .critical, resetInSeconds: 600, status: .exhausted)],
            burnState: .critical, maxUsedFraction: 1.0,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 1_000_000_000)
        )
        let frame1 = TelemetryFrame(
            snapshot: TelemetrySnapshot(
                monotonicNs: 1_000_000_000, wallUnixSeconds: 1_750_000_000,
                cpu: cpu, memory: memWarn, network: net,
                quantized: QuantizedTelemetry(cpuPercent: 25, memoryPercent: 75, memoryPressure: .warning, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0),
                aiQuotas: aiCrit
            ),
            cpuHistory: [0.25], memoryHistory: [0.75], netRxHistory: [0], netTxHistory: [0], packError: nil
        )
        let eval = RuleEvaluator()
        let fullRes = eval.evaluate(rules: pack.rules, sampleMonotonicNs: 1_000_000_000, wallUnixSeconds: 1_750_000_000) { frame1.resolveMetric($0) }
        #expect(fullRes.provenance.contains { $0.metric == .aiQuotaState })
        #expect(fullRes.provenance.contains { $0.metric == .memoryPressure })

        // Partial occluded Sentinel probe: memory returns to normal while `.aiQuotas` is NOT observed (`aiQuotas == nil`).
        let frame2 = TelemetryFrame(
            snapshot: TelemetrySnapshot(
                monotonicNs: 5_000_000_000, wallUnixSeconds: 1_750_000_005,
                cpu: cpu, memory: memNorm, network: net,
                quantized: QuantizedTelemetry(cpuPercent: 25, memoryPercent: 38, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0),
                aiQuotas: nil
            ),
            cpuHistory: [0.25], memoryHistory: [0.38], netRxHistory: [0], netTxHistory: [0], packError: nil
        )
        // Advance enough ticks for memory rule hold to clear while keeping `.aiQuotas` untouched.
        var partialRes = EvaluatedRules()
        for step in 1...6 {
            let t = UInt64(step) * 2_000_000_000 + 5_000_000_000
            partialRes = eval.evaluate(
                rules: pack.rules,
                sampleMonotonicNs: t,
                wallUnixSeconds: 1_750_000_000 + Double(step * 2 + 5),
                observedGroups: [.coreFast, .processes, .power, .networkRoute]
            ) { frame2.resolveMetric($0) }
        }
        #expect(!partialRes.provenance.contains { $0.metric == .memoryPressure })
        #expect(partialRes.provenance.contains { $0.metric == .aiQuotaState })
    }

    @Test func peekHotkeyParseSerializeAndConfigRoundTrip() {
        #expect(PeekHotkeySpec.defaultHotkey.serialized == "ctrl+opt+u")
        #expect(PeekHotkeySpec.defaultHotkey.displayString == "⌃⌥U")

        guard case .hotkey(let parsed) = PeekHotkeySpec.parse("OPTION + Shift + Space") else {
            Issue.record("Expected valid hotkey")
            return
        }
        #expect(parsed.serialized == "opt+shift+space")
        #expect(parsed.displayString == "⌥⇧Space")
        #expect(parsed.keyCode == 0x31)

        #expect(PeekHotkeySpec.parse("off") == .disabled)
        #expect(PeekHotkeySpec.parse("none") == .disabled)
        // Bare key without modifiers must be rejected so typing is never hijacked.
        #expect(PeekHotkeySpec.parse("u") == nil)
        #expect(PeekHotkeySpec.parse("space") == nil)
        #expect(PeekHotkeySpec.parse("ctrl+opt") == nil)
        #expect(PeekHotkeySpec.parse("ctrl+a+b") == nil)
        #expect(PeekHotkeySpec.parse("ctrl+boguskey") == nil)

        var cfg = UnderlayConfig.parse("peek_hotkey = cmd+shift+p\n")
        #expect(cfg.peekHotkey?.serialized == "shift+cmd+p")
        let roundTrip = UnderlayConfig.parse(cfg.serialize())
        #expect(roundTrip.peekHotkey == cfg.peekHotkey)

        cfg = UnderlayConfig.parse("peek_hotkey = off\n")
        #expect(cfg.peekHotkey == nil)
        #expect(UnderlayConfig.parse(cfg.serialize()).peekHotkey == nil)
    }

    @Test func peekGestureStateMachineHoldVsTapAndPowerPolicy() {
        var sm = PeekGestureStateMachine(holdThresholdNs: 250_000_000)
        #expect(sm.mode == .closed)

        // Hold >= 250ms: glance on down, dismiss on up.
        #expect(sm.keyDown(nowNs: 1_000_000_000) == .showGlancing)
        #expect(sm.mode == .glancing)
        #expect(sm.keyDown(nowNs: 1_100_000_000) == .none) // key repeat ignored
        #expect(sm.keyUp(nowNs: 1_300_000_000) == .dismiss)
        #expect(sm.mode == .closed)

        // Quick tap < 250ms: glance on down, latch interactive on up.
        #expect(sm.keyDown(nowNs: 2_000_000_000) == .showGlancing)
        #expect(sm.keyUp(nowNs: 2_120_000_000) == .latchInteractive)
        #expect(sm.mode == .latched)

        // Second press while latched dismisses and suppresses paired keyUp.
        #expect(sm.keyDown(nowNs: 3_000_000_000) == .dismiss)
        #expect(sm.mode == .closed)
        #expect(sm.keyUp(nowNs: 3_080_000_000) == .none)
        #expect(sm.mode == .closed)

        // Menu toggle opens directly latched and closes on second toggle.
        #expect(sm.toggleLatched() == .latchInteractive)
        #expect(sm.mode == .latched)
        #expect(sm.toggleLatched() == .dismiss)
        #expect(sm.mode == .closed)

        // PowerPolicy wakes occluded/hidden/LPM desktop while peeking, but still pauses on sleep/lock.
        let cfg = UnderlayConfig()
        var state = RuntimeState(isHidden: true, isLowPowerMode: true, allSurfacesOccluded: true, hasActiveDisplays: false, isPeeking: true)
        #expect(PowerPolicy.decide(state: state, config: cfg) == .active(intervalMs: 2_000, leewayMs: 500))
        state.isScreenLocked = true
        #expect(PowerPolicy.decide(state: state, config: cfg) == .paused(.screenLocked))
        state.isSleeping = true
        #expect(PowerPolicy.decide(state: state, config: cfg) == .paused(.sleeping))
    }

    @Test func peekActionClosedVerbValidationAndHitMapNavigation() throws {
        // Strict local URL validation: allow localhost / loopback with explicit port; reject everything else.
        #expect(PeekAction.validatedLocalURL(from: "http://localhost:3000") != nil)
        #expect(PeekAction.validatedLocalURL(from: "http://127.0.0.1:8080/health") != nil)
        #expect(PeekAction.validatedLocalURL(from: "https://[::1]:8443") != nil)
        #expect(PeekAction.validatedLocalURL(from: "https://example.com:443") == nil)
        #expect(PeekAction.validatedLocalURL(from: "http://localhost") == nil)
        #expect(PeekAction.validatedLocalURL(from: "http://user:pass@localhost:3000") == nil)
        #expect(PeekAction.validatedLocalURL(from: "file:///etc/passwd") == nil)
        #expect(PeekAction.validatedLocalURL(from: "javascript:alert(1)") == nil)

        #expect(PeekAction.validatedRevealPath(from: "/usr/bin/swift") == "/usr/bin/swift")
        #expect(PeekAction.validatedRevealPath(from: "relative/path") == nil)
        #expect(PeekAction.validatedRevealPath(from: "/") == nil)

        // Build HitMap on workstation:full with runaway process, dev port, and active rule provenance.
        let pack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "workstation")!.json5.utf8)).get()
        let fixture = PackCompiler.standardDisplayFixtures[0]
        let plan = try PackCompiler.resolveLayout(
            pack: pack, mode: .full,
            displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale
        )
        let giB: UInt64 = 1_073_741_824
        let cpu = CPUSnapshot(totalBusy: 0.92, user: 0.80, system: 0.12, idle: 0.08, perCoreBusy: Array(repeating: 0.92, count: 8), perfLevels: [])
        let mem = MemorySnapshot(pressure: .warning, totalBytes: 16 * giB, usedBytes: 13 * giB, appBytes: 9 * giB, wiredBytes: 2 * giB, compressedBytes: 2 * giB, cachedFilesBytes: 0, swapUsedBytes: giB, swapTotalBytes: 2 * giB, pageSize: 16_384, usedFraction: 0.81)
        let net = NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 12_000, txBytesPerSec: 4_000, isBaseline: false)
        let runaway = ProcessRow(
            key: ProcessKey(pid: 4242, startAbstime: 999),
            name: "swift-frontend",
            cpuPercent: 520.0,
            footprintBytes: 2 * giB,
            flag: .highCpu,
            executablePath: "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend"
        )
        let procs = ProcessSnapshot(
            topCpu: [runaway], topMem: [runaway], deniedCount: 0, otherCpuPercent: nil, isBaseline: false,
            runaways: [runaway], topWakeups: [runaway], observedCount: 1,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let ports = DevPortsSnapshot(
            listeners: [DevPortRow(pid: 5151, processName: "next-dev", port: 3000, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 2, footprintBytes: 256 * 1_048_576)],
            totalListenerCount: 1, lanExposedCount: 0, totalClientCount: 2, state: .local,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let snap = TelemetrySnapshot(
            monotonicNs: 10_000_000_000, wallUnixSeconds: 1_750_000_000,
            cpu: cpu, memory: mem, network: net,
            quantized: QuantizedTelemetry(cpuPercent: 92, memoryPercent: 81, memoryPressure: .warning, networkInterface: "en0", rxKBPerSec: 12, txKBPerSec: 4),
            processes: procs, devPorts: ports
        )
        let frame = TelemetryFrame(snapshot: snap, cpuHistory: [0.92], memoryHistory: [0.81], netRxHistory: [12_000], netTxHistory: [4_000], packError: nil)
        let eval = RuleEvaluator().evaluate(rules: pack.rules, sampleMonotonicNs: 10_000_000_000, wallUnixSeconds: 1_750_000_000) { frame.resolveMetric($0) }
        let hitMap = PeekHitMap.build(plan: plan, frame: frame, evaluated: eval)

        #expect(!hitMap.targets.isEmpty)
        let runawayTarget = try #require(hitMap.targets.first { $0.kind == .row && $0.title.contains("swift-frontend") })
        #expect(runawayTarget.attentionLevel == .needsYou)
        #expect(runawayTarget.actions.contains { if case .copy(_, let text) = $0 { return text == "kill 4242" }; return false })
        #expect(runawayTarget.actions.contains { if case .revealPath = $0 { return true }; return false })
        #expect(runawayTarget.actions.contains { if case .terminateProcess(let k, _) = $0 { return k == runaway.key }; return false })
        #expect(runawayTarget.actions.contains { if case .ignoreRunaway(let k, _) = $0 { return k == runaway.key }; return false })

        // Hit-test inside row rect prefers the row over its enclosing panel.
        let midRow = PeekPoint(x: runawayTarget.rect.x + runawayTarget.rect.width * 0.5, y: runawayTarget.rect.y + runawayTarget.rect.height * 0.5)
        let hit = hitMap.hitTest(point: midRow)
        #expect(hit?.id == runawayTarget.id)

        // Default selection prioritizes the highest-attention target (`needsYou`).
        let defIdx = try #require(hitMap.defaultSelectionIndex())
        #expect(hitMap.targets[defIdx].attentionLevel == .needsYou)

        // Wrap-around keyboard traversal.
        #expect(hitMap.indexAfter(0, delta: -1) == hitMap.targets.count - 1)
        #expect(hitMap.indexAfter(hitMap.targets.count - 1, delta: 1) == 0)

        // Netwatch pack produces localhost openLocalURL actions for Dev Ports.
        let netPack = try PackCompiler.compile(data: Data(BuiltInPacks.source(id: "netwatch")!.json5.utf8)).get()
        let netPlan = try PackCompiler.resolveLayout(pack: netPack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
        let netHitMap = PeekHitMap.build(plan: netPlan, frame: frame, evaluated: EvaluatedRules())
        let portTarget = try #require(netHitMap.targets.first { $0.kind == .row && $0.title.contains(":3000") })
        #expect(portTarget.actions.contains(.openLocalURL(label: "Open :3000", urlString: "http://localhost:3000")))

        // Rewind cursor preserves stable JournalEvent.id across coalescing and eviction.
        let ev1 = JournalEvent(id: 10, monotonicNs: 1_000, wallUnixSeconds: 1_750_000_001, kind: .attentionEntered, level: .notice, sourceKey: "a", summary: "First")
        let ev2 = JournalEvent(id: 20, monotonicNs: 2_000, wallUnixSeconds: 1_750_000_002, kind: .attentionEntered, level: .needsYou, sourceKey: "b", summary: "Second")
        let ev3 = JournalEvent(id: 30, monotonicNs: 3_000, wallUnixSeconds: 1_750_000_003, kind: .routeChanged, level: .nominal, sourceKey: "c", summary: "Third")
        let events = [ev1, ev2, ev3]

        var cursor: PeekRewindCursor = .live
        cursor = cursor.stepBackward(in: events)
        #expect(cursor == .event(id: 30))
        cursor = cursor.stepBackward(in: events)
        #expect(cursor == .event(id: 20))
        cursor = cursor.stepBackward(in: events)
        #expect(cursor == .event(id: 10))
        cursor = cursor.stepBackward(in: events)
        #expect(cursor == .event(id: 10))
        #expect(cursor.selectedPosition(in: events)?.position == 1)

        // When event 10 coalesces and moves to the tail, the cursor stays pinned to id=10!
        let reordered = [ev2, ev3, ev1]
        #expect(cursor.reconciled(with: reordered) == .event(id: 10))
        #expect(cursor.selectedEvent(in: reordered)?.summary == "First")
        #expect(cursor.selectedPosition(in: reordered)?.position == 3)

        // When event 10 is evicted from the ring, reconcile returns cleanly to .live (never silently switching events).
        let evicted = [ev2, ev3]
        #expect(cursor.reconciled(with: evicted) == .live)

        cursor = .event(id: 20)
        cursor = cursor.stepForward(in: events)
        #expect(cursor == .event(id: 30))
        cursor = cursor.stepForward(in: events)
        #expect(cursor == .live)

        // Shared table row geometry matches clamped tableSurfaceMetrics + computeRowLayout at 1x and 2x on tall flex cells.
        let sampleTableWidget = try #require(netPack.panels["devPorts"]?.widgets.first { $0.kind == .table })
        let tallRect = PackRect(x: 10, y: 40, width: 520, height: 600)
        for scale in [1.0, 2.0] {
            let tm = PackCompiler.tableSurfaceMetrics(
                widthPt: tallRect.width, heightPt: tallRect.height,
                rows: sampleTableWidget.rows, fontSize: sampleTableWidget.fontSize, backingScale: scale
            )
            let hdrPx = Int((max(9.5, sampleTableWidget.fontSize - 1.5) * 1.32 * tm.scale).rounded(.up))
            let bodyPx = Int((sampleTableWidget.fontSize * 1.32 * tm.scale).rounded(.up))
            let layout = TableProjector.computeRowLayout(
                slotPixelHeight: tm.pixelHeight, scale: tm.scale,
                rows: sampleTableWidget.rows, hdrCellHeightPx: hdrPx, bodyCellHeightPx: bodyPx
            )
            let rects = PeekHitMap.tableRowRects(
                widget: sampleTableWidget, widgetRect: tallRect, rowCount: 4, backingScale: scale,
                tableGlyphHeightsPx: { _, _ in (hdrPx: hdrPx, bodyPx: bodyPx) }
            )
            #expect(rects.count == 4)
            for (idx, r) in rects.enumerated() {
                let expectedTop = tallRect.y + Double(layout.bodyTop + idx * layout.rowHeightPx) / tm.scale
                #expect(abs(r.y - expectedTop) < 0.001)
                #expect(r.y + r.height <= tallRect.y + tm.ptHeight + 0.001)
            }
        }

        // Footer-reserved row budgets and sampling/baseline guards produce zero phantom row targets.
        let threePorts = [
            DevPortRow(pid: 1, processName: "a", port: 3001, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 1, footprintBytes: 1_048_576),
            DevPortRow(pid: 2, processName: "b", port: 3002, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 1, footprintBytes: 1_048_576),
            DevPortRow(pid: 3, processName: "c", port: 3003, bindLabel: "127.0.0.1", isLanExposed: false, clientCount: 1, footprintBytes: 1_048_576),
        ]
        var threeRowPortsWidget = sampleTableWidget
        threeRowPortsWidget.rows = 3
        let truncPortsSnap = DevPortsSnapshot(
            listeners: threePorts, totalListenerCount: 3, lanExposedCount: 0, totalClientCount: 3,
            state: .partial, truncated: true, status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let baselineProcSnap = ProcessSnapshot(
            topCpu: [runaway], topMem: [runaway], deniedCount: 0, otherCpuPercent: nil, isBaseline: true,
            runaways: [runaway], topWakeups: [runaway], observedCount: 1,
            status: DomainStatus(freshness: .baseline, updatedMonotonicNs: 10_000_000_000)
        )
        let samplingAgents = CodingAgentSnapshot(
            agents: [CodingAgentRow(key: ProcessKey(pid: 77, startAbstime: 7), agent: .claude, worktree: "underlay", state: .active, cpuPercent: 160, footprintBytes: 128 * 1_048_576)],
            totalAgentCount: 1, fleetState: .sampling, activeCount: 1,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let liveAgents = CodingAgentSnapshot(
            agents: [CodingAgentRow(key: ProcessKey(pid: 77, startAbstime: 7), agent: .claude, worktree: "underlay", state: .active, cpuPercent: 160, footprintBytes: 128 * 1_048_576)],
            totalAgentCount: 1, fleetState: .active, activeCount: 1,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let aiSnap = AIQuotaSnapshot(
            providers: [AIQuotaProviderRow(id: "c", name: "Claude", window: "5h", usedFraction: 0.80, elapsedFraction: 0.5, paceDelta: 0.3, paceLevel: .hot, resetInSeconds: 600, status: .ok)],
            burnState: .hot, maxUsedFraction: 0.80, todayCostUsd: 1.5,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let guardedSnap = TelemetrySnapshot(
            monotonicNs: 10_000_000_000, wallUnixSeconds: 1_750_000_000,
            cpu: cpu, memory: mem, network: net, quantized: snap.quantized,
            processes: baselineProcSnap, aiQuotas: aiSnap, codingAgents: samplingAgents, devPorts: truncPortsSnap
        )
        let guardedFrame = TelemetryFrame(
            snapshot: guardedSnap, cpuHistory: [0.92], memoryHistory: [0.81], netRxHistory: [0], netTxHistory: [0],
            packError: nil, aiQuotasDisplay: .remaining
        )
        // Truncated 3-row DevPorts reserves row 3 for footer -> only 2 visible rows!
        #expect(TableProjector.visibleDevPortRows(widget: threeRowPortsWidget, frame: guardedFrame).count == 2)
        // Baseline processes & sampling agents produce 0 visible rows (zero phantom HitMap targets).
        let sentinelWidget = try #require(pack.panels["sentinel"]?.widgets.first { $0.kind == .table })
        let agentsWidget = try #require(pack.panels["agents"]?.widgets.first { $0.kind == .table })
        #expect(TableProjector.visibleProcessRows(widget: sentinelWidget, collection: .procSentinel, frame: guardedFrame).isEmpty)
        #expect(TableProjector.visibleCodingAgentRows(widget: agentsWidget, frame: guardedFrame).isEmpty)

        // Live agents subtitle uses machine-wide CPU% (160% / 8 cores = 20.0% Mac) and aiQuotas respects .remaining ("20% left").
        var liveRemSnap = guardedSnap
        liveRemSnap.codingAgents = liveAgents
        let liveRemFrame = TelemetryFrame(
            snapshot: liveRemSnap, cpuHistory: [0.92], memoryHistory: [0.81], netRxHistory: [0], netTxHistory: [0],
            packError: nil, aiQuotasDisplay: .remaining
        )
        let remHitMap = PeekHitMap.build(plan: plan, frame: liveRemFrame, evaluated: EvaluatedRules())
        let agentTarget = try #require(remHitMap.targets.first { $0.kind == .row && $0.title.contains("claude") })
        #expect(agentTarget.subtitle?.contains("20.0% Mac") == true)
        let aiTarget = try #require(remHitMap.targets.first { $0.kind == .row && $0.title.contains("Claude") })
        #expect(aiTarget.subtitle?.contains("20% left") == true)

        // Row IDs are derived from ProcessKey (not row index), so selection survives rank swaps.
        let pA = ProcessRow(key: ProcessKey(pid: 101, startAbstime: 5001), name: "alpha", cpuPercent: 90, footprintBytes: 128 * 1_048_576, pkgWakeupsPerSec: 120)
        let pB = ProcessRow(key: ProcessKey(pid: 202, startAbstime: 6002), name: "beta", cpuPercent: 40, footprintBytes: 128 * 1_048_576, pkgWakeupsPerSec: 60)
        let procsRank1 = ProcessSnapshot(
            topCpu: [pA, pB], topMem: [pA, pB], deniedCount: 0, otherCpuPercent: nil, isBaseline: false,
            topWakeups: [pA, pB], observedCount: 2, status: DomainStatus(freshness: .live, updatedMonotonicNs: 11_000_000_000)
        )
        let procsRank2 = ProcessSnapshot(
            topCpu: [pB, pA], topMem: [pB, pA], deniedCount: 0, otherCpuPercent: nil, isBaseline: false,
            topWakeups: [pB, pA], observedCount: 2, status: DomainStatus(freshness: .live, updatedMonotonicNs: 13_000_000_000)
        )
        var sRank1 = snap; sRank1.processes = procsRank1
        var sRank2 = snap; sRank2.processes = procsRank2
        let hm1 = PeekHitMap.build(plan: plan, frame: TelemetryFrame(snapshot: sRank1, cpuHistory: [0.5], memoryHistory: [0.5], netRxHistory: [0], netTxHistory: [0], packError: nil))
        let hm2 = PeekHitMap.build(plan: plan, frame: TelemetryFrame(snapshot: sRank2, cpuHistory: [0.5], memoryHistory: [0.5], netRxHistory: [0], netTxHistory: [0], packError: nil))
        let alpha1 = try #require(hm1.targets.first { $0.kind == .row && $0.title.contains("alpha") })
        let alpha2Idx = try #require(hm2.indexOf(targetID: alpha1.id))
        #expect(hm2.targets[alpha2Idx].title.contains("alpha"))
    }

    @Test func agentEventStoreHooksAttentionDemandAndDistinctDevBuildIDs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("underlay-phase4-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let feedsDir = root.appendingPathComponent("feeds", isDirectory: true)
        let now = 1_796_845_100.0

        // 1. AgentEventStore writes 0700 dir + 0600 file, upserts sessions, prunes expired & removes done
        let s1 = RawAgentEventEntry(
            sessionId: "claude-1", agent: .claude, pid: 5100, startAbstime: 7001,
            worktree: "/Users/dev/repo-a", state: .waitingApproval, toolName: "Bash",
            summary: "Approve Bash", updatedAtUnixSeconds: now, ttlSeconds: 600
        )
        let sExpired = RawAgentEventEntry(
            sessionId: "old-1", agent: .codex, worktree: "/Users/dev/old",
            state: .thinking, updatedAtUnixSeconds: now - 300, ttlSeconds: 60
        )
        _ = try AgentEventStore.record(entry: sExpired, feedsDirectory: feedsDir, nowUnixSeconds: now - 300)
        let afterUpsert = try AgentEventStore.record(entry: s1, feedsDirectory: feedsDir, nowUnixSeconds: now)
        #expect(afterUpsert.sessions.count == 1)
        #expect(afterUpsert.sessions[0].sessionId == "claude-1")

        // Verify HardenedFeedReader accepts the written file cleanly
        let readRes = HardenedFeedReader.read(directoryPath: feedsDir.path, filename: AgentEventStore.feedFilename)
        guard case .data(let data, _) = readRes,
              case .success(let parsedFeed) = CodingAgentProbeLogic.parseAgentEventFeed(data: data) else {
            Issue.record("Expected HardenedFeedReader to accept AgentEventStore output")
            return
        }
        #expect(parsedFeed.sessions.count == 1 && parsedFeed.sessions[0].toolName == "Bash")

        // Recording state=done deletes the session
        let doneEntry = RawAgentEventEntry(sessionId: "claude-1", agent: .claude, state: .done, updatedAtUnixSeconds: now + 5)
        let afterDone = try AgentEventStore.record(entry: doneEntry, feedsDirectory: feedsDir, nowUnixSeconds: now + 5)
        #expect(afterDone.sessions.isEmpty)

        // 2. Claude Code & Codex hook parsers
        let claudePerm = Data(#"{"session_id":"c-99","cwd":"/tmp/wt-a","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#.utf8)
        let parsedClaude = try AgentHookParser.parseClaudeHook(data: claudePerm, nowUnixSeconds: now, fallbackPid: 42)
        #expect(parsedClaude.agent == .claude && parsedClaude.state == .waitingApproval && parsedClaude.toolName == "Bash" && parsedClaude.pid == 42)

        let claudeNotif = Data(#"{"session_id":"c-99","cwd":"/tmp/wt-a","hook_event_name":"Notification","notification_type":"idle_prompt"}"#.utf8)
        let parsedNotif = try AgentHookParser.parseClaudeHook(data: claudeNotif, nowUnixSeconds: now)
        #expect(parsedNotif.state == .waitingInput)

        let claudeFail = Data(#"{"session_id":"c-99","hook_event_name":"PostToolUseFailure","tool_name":"Edit"}"#.utf8)
        let parsedFail = try AgentHookParser.parseClaudeHook(data: claudeFail, nowUnixSeconds: now)
        #expect(parsedFail.state == .thinking && parsedFail.toolName == "Edit" && parsedFail.summary == "Edit failed")

        let codexComplete = Data(#"{"type":"agent-turn-complete","thread-id":"t-7","cwd":"/tmp/wt-b"}"#.utf8)
        let parsedCodex = try AgentHookParser.parseCodexHook(data: codexComplete, nowUnixSeconds: now)
        #expect(parsedCodex.agent == .codex && parsedCodex.state == .waitingInput && parsedCodex.sessionId == "t-7")

        // Large (>64 KiB) Claude PostToolUse tool_response payloads must parse cleanly without failing the hook
        let bigOutput = String(repeating: "x", count: 80_000)
        let bigPayload = Data(#"{"session_id":"c-big","cwd":"/tmp/wt-a","hook_event_name":"PostToolUse","tool_name":"Bash","tool_response":"\#(bigOutput)"}"#.utf8)
        let parsedBig = try AgentHookParser.parseClaudeHook(data: bigPayload, nowUnixSeconds: now)
        #expect(parsedBig.state == .thinking && parsedBig.toolName == "Bash")

        // 3. Claude hook installer merges non-destructively and idempotently, preserving sibling commands
        // and user-authored compound commands, while dry-run preview omits unrelated settings like `env` secrets.
        let secretSentinel = "sk-ant-secret-sentinel-999"
        let compoundCommand = "underlay-cli agent-event --from-claude-hook && ./record-event"
        let existingSettings = Data(#"{"model":"claude-opus","env":{"ANTHROPIC_API_KEY":"\#(secretSentinel)"},"hooks":{"PreToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"echo user-edit"}]},{"matcher":"*","hooks":[{"type":"command","command":"echo sibling-hook"},{"type":"command","command":"\#(compoundCommand)"},{"type":"command","command":"/old/underlay-cli agent-event --from-claude-hook"}]}]}}"#.utf8)
        let dryRunPreview = try AgentHookInstaller.claudeDryRunPreview(existingData: existingSettings, cliPath: "/Applications/Underlay.app/Contents/MacOS/underlay-cli")
        let dryRunText = String(decoding: dryRunPreview, as: UTF8.self)
        #expect(!dryRunText.contains(secretSentinel))
        #expect(!dryRunText.contains("ANTHROPIC_API_KEY"))
        #expect(!dryRunText.contains("claude-opus"))
        #expect(dryRunText.contains("/Applications/Underlay.app/Contents/MacOS/underlay-cli agent-event --from-claude-hook"))

        #expect(AgentHookInstaller.isStandaloneUnderlayClaudeCommand("/old/underlay-cli agent-event --from-claude-hook"))
        #expect(AgentHookInstaller.isStandaloneUnderlayClaudeCommand("'/Applications/My App/underlay-cli' agent-event --from-claude-hook"))
        #expect(AgentHookInstaller.isStandaloneUnderlayClaudeCommand("'/tmp/it'\\''s/underlay-cli' agent-event --from-claude-hook"))
        #expect(!AgentHookInstaller.isStandaloneUnderlayClaudeCommand(compoundCommand))
        #expect(!AgentHookInstaller.isStandaloneUnderlayClaudeCommand("./pre.sh && underlay-cli agent-event --from-claude-hook"))
        #expect(!AgentHookInstaller.isStandaloneUnderlayClaudeCommand("FOO=1 underlay-cli agent-event --from-claude-hook"))
        #expect(!AgentHookInstaller.isStandaloneUnderlayClaudeCommand("logger agent-event --from-claude-hook"))
        #expect(!AgentHookInstaller.isStandaloneUnderlayClaudeCommand("/usr/bin/env agent-event --from-claude-hook"))
        #expect(AgentHookInstaller.isStandaloneUnderlayClaudeCommand("/custom/bin/my-underlay agent-event --from-claude-hook", cliPath: "/custom/bin/my-underlay"))
        #expect(MetricID.procAgentState.summary.contains("approval") && MetricID.procAgentState.summary.contains("error"))

        let merged1 = try AgentHookInstaller.mergeClaudeSettings(existingData: existingSettings, cliPath: "/Applications/Underlay.app/Contents/MacOS/underlay-cli")
        let merged2 = try AgentHookInstaller.mergeClaudeSettings(existingData: merged1, cliPath: "/Applications/Underlay.app/Contents/MacOS/underlay-cli")
        let rootObj = try #require(try JSONSerialization.jsonObject(with: merged2) as? [String: Any])
        #expect((rootObj["model"] as? String) == "claude-opus")
        #expect((rootObj["env"] as? [String: String])?["ANTHROPIC_API_KEY"] == secretSentinel)
        let hooksObj = try #require(rootObj["hooks"] as? [String: Any])
        let preTool = try #require(hooksObj["PreToolUse"] as? [[String: Any]])
        #expect(preTool.count == 3) // Edit group + preserved sibling/compound group + 1 idempotent Underlay group
        let allPreCommands = preTool.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        #expect(allPreCommands.contains("echo user-edit"))
        #expect(allPreCommands.contains("echo sibling-hook"))
        #expect(allPreCommands.contains(compoundCommand))
        #expect(allPreCommands.filter { AgentHookInstaller.isStandaloneUnderlayClaudeCommand($0) }.count == 1)

        // RuleEvaluator maps approval and error agent states to .needsYou even without chrome: .hazard
        let customApprovalRule = CompiledRule(scope: "agents", metric: .procAgentState, op: .eq, numericValue: nil, clearNumericValue: nil, stateValue: "approval", holdTicks: 0, set: RuleOverride())
        let customErrorRule = CompiledRule(scope: "agents", metric: .procAgentState, op: .eq, numericValue: nil, clearNumericValue: nil, stateValue: "error", holdTicks: 0, set: RuleOverride())
        #expect(RuleEvaluator.attentionLevel(for: customApprovalRule) == .needsYou)
        #expect(RuleEvaluator.attentionLevel(for: customErrorRule) == .needsYou)

        // 4. FeedDemand mapping and atomic 0600 write
        let demandFeeds = FeedDemand.activeFeeds(for: [.coreFast, .codingAgents, .aiQuotas, .devPulse, .networkRoute])
        #expect(demandFeeds == ["agent-events", "ai-quotas", "dev-pulse", "net-rtt"])
        let demandURL = root.appendingPathComponent("demand.json")
        let demand = FeedDemand(updatedAtUnixSeconds: now, activeFeeds: demandFeeds, activeDisplayCount: 1, isPeeking: false, isPaused: false)
        try FeedDemandStore.writeAtomically(demand, to: demandURL)
        let readDemandData = try Data(contentsOf: demandURL)
        let parsedDemand = try #require(FeedDemandStore.parseJSON(readDemandData))
        #expect(parsedDemand.activeFeeds == demandFeeds && parsedDemand.activeDisplayCount == 1 && !parsedDemand.isPaused)

        // 5. Calm Attention Spine, TableProjector, PeekHitMap & distinct DevBuildRow IDs
        let approvalRow = CodingAgentRow(
            key: ProcessKey(pid: 6100, startAbstime: 8001),
            agent: .claude, worktree: "underlay", state: .approval,
            cpuPercent: 16.0, footprintBytes: 200 * 1_048_576,
            source: .hook, hookToolName: "Bash", hookSummary: "Approve Bash",
            sessionId: "claude-1", worktreePath: "/Users/dev/underlay"
        )
        let remoteInputRow = CodingAgentRow(
            key: ProcessKey(pid: 0, startAbstime: 0),
            agent: .codex, worktree: "remote-api", state: .input,
            cpuPercent: 0, footprintBytes: 0,
            source: .hook, hookSummary: "Waiting for reply",
            sessionId: "codex-remote", worktreePath: nil
        )
        let agentSnap = CodingAgentSnapshot(
            agents: [approvalRow, remoteInputRow], totalAgentCount: 2, fleetState: .approval,
            activeCount: 0, waitingCount: 1, stalledCount: 0, approvalCount: 1, errorCount: 0, hookVerifiedCount: 2,
            totalBusyCores: 0.16, totalFootprintBytes: 200 * 1_048_576, feedFreshness: .live,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let buildA = DevBuildRow(toolchain: "cargo", repo: "service", workerCount: 2, state: .running, cpuPercent: 120, footprintBytes: 512 * 1_048_576, elapsedSeconds: 30, groupKey: "/a/service")
        let buildB = DevBuildRow(toolchain: "cargo", repo: "service", workerCount: 1, state: .hot, cpuPercent: 210, footprintBytes: 768 * 1_048_576, elapsedSeconds: 45, groupKey: "/b/service")
        let devPulseSnap = DevPulseSnapshot(
            builds: [buildB, buildA], totalBuildJobs: 3, buildState: .hot, totalBuildBusyCores: 3.3,
            status: DomainStatus(freshness: .live, updatedMonotonicNs: 10_000_000_000)
        )
        let snap = TelemetrySnapshot(
            monotonicNs: 10_000_000_000, wallUnixSeconds: now,
            cpu: CPUSnapshot(totalBusy: 0.2, user: 0.15, system: 0.05, idle: 0.8, perCoreBusy: Array(repeating: 0.2, count: 8), perfLevels: []),
            memory: MemorySnapshot(pressure: .normal, totalBytes: 16 * 1_073_741_824, usedBytes: 8 * 1_073_741_824, appBytes: 4 * 1_073_741_824, wiredBytes: 2 * 1_073_741_824, compressedBytes: 2 * 1_073_741_824, cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 16384, usedFraction: 0.5),
            network: NetworkSnapshot(interfaceName: "en0", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: false),
            quantized: QuantizedTelemetry(cpuPercent: 20, memoryPercent: 50, memoryPressure: .normal, networkInterface: "en0", rxKBPerSec: 0, txKBPerSec: 0),
            codingAgents: agentSnap,
            devPulse: devPulseSnap
        )
        let frame = TelemetryFrame(snapshot: snap, cpuHistory: [0.2], memoryHistory: [0.5], netRxHistory: [0], netTxHistory: [0], packError: nil)

        // Pack rule & system attention both fire .needsYou for approval
        let pack = try PackCompiler.compileTarget("builtin:workstation", theme: .default)
        let eval = RuleEvaluator().evaluate(rules: pack.rules, sampleMonotonicNs: snap.monotonicNs, wallUnixSeconds: now) { frame.resolveMetric($0) }
        #expect(eval.attention(for: "agents") == .needsYou)
        let sysAssess = AttentionAssessment.assess(frame: frame, evaluated: EvaluatedRules())
        #expect(sysAssess.level == .needsYou)
        #expect(sysAssess.signals.first?.title.contains("Agent needs approval") == true)
        #expect(sysAssess.signals.first?.title.contains("Bash") == true)

        // A request to approve a tool must not offer to kill the agent.
        let fixture = PackCompiler.standardDisplayFixtures[0]
        let plan = try PackCompiler.resolveLayout(pack: pack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
        let hitMap = PeekHitMap.build(plan: plan, frame: frame, evaluated: eval)
        let claudeTarget = try #require(hitMap.targets.first { $0.kind == .row && $0.title.contains("claude") })
        #expect(claudeTarget.attentionLevel == .needsYou)
        #expect(claudeTarget.subtitle?.contains("[HOOK] APPROVAL") == true)
        #expect(claudeTarget.actions.first?.label == "Copy Details")
        #expect(!claudeTarget.actions.contains { $0.isDestructive })
        #expect(!claudeTarget.actions.contains { if case .copy(_, let text) = $0 { return text.hasPrefix("kill ") }; return false })
        #expect(claudeTarget.actions.contains { if case .revealPath(_, let p) = $0 { return p == "/Users/dev/underlay" }; return false })
        let remoteTarget = try #require(hitMap.targets.first { $0.kind == .row && $0.title.contains("remote-api") })
        #expect(remoteTarget.attentionLevel == .notice)
        #expect(remoteTarget.actions.contains { if case .terminateProcess = $0 { return true }; return false } == false)

        // Distinct DevBuildRow groupKey produces distinct PeekHitMap IDs even with identical toolchain + repo basename
        let devBuildsPack = try PackCompiler.compile(data: Data("""
        {
          schemaVersion: 1, id: 'builds-only', name: 'Builds', description: 'Test',
          tokens: { bg: '#0b0d12cc', ink: '#f2f4f8ff', muted: '#9aa4b5ff', ok: '#4ade80ff', warn: '#f59e0bff', crit: '#fb7185ff', sky: '#38bdf8ff', violet: '#a78bfaff', hairline: '#ffffff20' },
          panels: { pulse: { module: 'devPulse', rows: 4, accent: '$sky' } },
          layouts: { full: { regions: [{ anchor: 'fill', inset: 12, gap: 8, cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'pulse', cell: [0, 0, 1, 1] }] }] }, compact: { regions: [{ anchor: 'bottomLeft', inset: 12, gap: 0, width: 400, height: 140, cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'pulse', cell: [0, 0, 1, 1] }] }] } },
          rules: []
        }
        """.utf8)).get()
        let buildPlan = try PackCompiler.resolveLayout(pack: devBuildsPack, mode: .full, displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale)
        let buildHitMap = PeekHitMap.build(plan: buildPlan, frame: frame)
        let buildRowIDs = buildHitMap.targets.filter { $0.kind == .row }.map(\.id)
        #expect(buildRowIDs.count == 2)
        #expect(Set(buildRowIDs).count == 2)

        // TableProjector reserves footer row when agent-events.json has permissionDenied
        var deniedAgents = agentSnap
        deniedAgents.feedFreshness = .permissionDenied
        var deniedSnap = snap; deniedSnap.codingAgents = deniedAgents
        let deniedFrame = TelemetryFrame(snapshot: deniedSnap, cpuHistory: [0.2], memoryHistory: [0.5], netRxHistory: [0], netTxHistory: [0], packError: nil)
        let twoRowWidget = CompiledWidget(
            kind: .table, bind: [.procAgents], template: nil, color: RGBA8(r: 255, g: 255, b: 255, a: 255),
            secondaryColor: nil, fontSize: 11, align: .leading, style: nil, columns: 12, tableColumns: nil,
            rows: 2, size: .fr(1), aspect: nil, prefix: nil, sweep: nil, lineWidth: 5, dash: nil, radiusScale: 0.9
        )
        #expect(TableProjector.visibleCodingAgentRows(widget: twoRowWidget, frame: deniedFrame).count == 1)
    }

    @Test func declarativeThemesContrastLinterAdaptiveConfigAndAreasLayout() throws {
        // 1. All 8 built-in themes pass WCAG contrast linting with 0 errors.
        for builtIn in PackTheme.all {
            let report = ThemeCompiler.lint(theme: builtIn)
            #expect(report.passed, "Built-in theme \(builtIn.themeKey) failed lint: \(report.issues.map(\.message))")
            #expect(report.minInkContrast >= 7.0)
            #expect(report.minMutedContrast >= 4.5)
            #expect(report.minSemanticContrast >= 3.0)
        }

        // 2. Custom JSON5 theme compilation: inherits from base theme, applies overrides, passes lint.
        let validThemeJSON = """
        {
          schemaVersion: 1,
          id: 'gruvbox-warm',
          name: 'Gruvbox Warm',
          description: 'Warm earth slate with high-contrast cream ink',
          extends: 'quake',
          chrome: 'box',
          cornerRadius: 4,
          style: {
            frameStyle: 'terminalBox',
            headerFont: 'sfMono',
            scanlines: false,
          },
          tokens: {
            bg: '#1d2021e0',
            stripBg: '#1d2021ee',
            ink: '#fbf1c7ff',
            muted: '#d5c4a1ff',
            ok: '#b8bb26ff',
            warn: '#fabd2fff',
            crit: '#fb4934ff',
            sky: '#83a598ff',
            hairline: '#ebdbb228',
          },
        }
        """
        let customTheme = try ThemeCompiler.compile(data: Data(validThemeJSON.utf8)).get()
        #expect(customTheme.themeKey == "gruvbox-warm")
        #expect(customTheme.id == .quake)
        #expect(customTheme.isUserTheme)
        #expect(customTheme.chrome == .box)
        #expect(customTheme.style.defaultChrome == .box)
        #expect(customTheme.style.frameStyle == .terminalBox)
        #expect(customTheme.style.meterStyle == .cartridgePips) // inherited from quake
        #expect(ThemeCompiler.lint(theme: customTheme).passed)

        // Built-in shadowing and low contrast rejection.
        let shadowJSON = #"{ schemaVersion: 1, id: 'terminal', name: 'Shadow' }"#
        if case .success = ThemeCompiler.compile(data: Data(shadowJSON.utf8)) {
            Issue.record("Expected built-in theme shadowing to fail compilation")
        }
        let lowContrastJSON = """
        {
          schemaVersion: 1,
          id: 'low-contrast',
          name: 'Low Contrast',
          tokens: {
            bg: '#1a1a1a40',
            ink: '#444444ff',
            muted: '#333333ff',
            ok: '#222222ff',
          },
        }
        """
        let lowTheme = try ThemeCompiler.compile(data: Data(lowContrastJSON.utf8)).get()
        let lowReport = ThemeCompiler.lint(theme: lowTheme)
        #expect(!lowReport.passed)
        #expect(lowReport.errorCount >= 4)

        // stripBg matching `ok` color (1:1 contrast on compact strip) must fail lint.
        let badStripJSON = """
        {
          schemaVersion: 1,
          id: 'bad-strip',
          name: 'Bad Strip',
          extends: 'terminal',
          tokens: {
            stripBg: '#4ade80ff',
          },
        }
        """
        let badStripTheme = try ThemeCompiler.compile(data: Data(badStripJSON.utf8)).get()
        let badStripReport = ThemeCompiler.lint(theme: badStripTheme)
        #expect(!badStripReport.passed)
        #expect(badStripReport.issues.contains { $0.severity == .error && $0.backdrop.hasPrefix("strip-") })

        // 3. ThemeStore discovers user themes, detects duplicate IDs, retains last-known-good on invalid edits,
        // rejects symlink escape, and hot-reloads both in-place edits and nested <dir>/theme.json5 saves.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("underlay-phase5-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let themesDir = root.appendingPathComponent("themes", isDirectory: true)
        let packsDir = root.appendingPathComponent("packs", isDirectory: true)
        try FileManager.default.createDirectory(at: themesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: packsDir, withIntermediateDirectories: true)
        let themeFile = themesDir.appendingPathComponent("gruvbox-warm.json5")
        try Data(validThemeJSON.utf8).write(to: themeFile)
        let dupThemeFile = themesDir.appendingPathComponent("zz-dup.json5")
        try Data(validThemeJSON.utf8).write(to: dupThemeFile)

        let outsideFile = root.appendingPathComponent("escape.json5")
        try Data(validThemeJSON.replacingOccurrences(of: "gruvbox-warm", with: "escaped-theme").utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: themesDir.appendingPathComponent("escape.json5"), withDestinationURL: outsideFile)

        let themeStore = ThemeStore(themesDirectory: themesDir)
        #expect(themeStore.theme(forKey: "gruvbox-warm")?.name == "Gruvbox Warm")
        #expect(themeStore.theme(forKey: "escaped-theme") == nil)
        #expect(themeStore.errorsByFile()["escape.json5"] != nil)
        #expect(themeStore.errorsByFile()["zz-dup.json5"]?.contains("Duplicate theme id") == true)
        try? FileManager.default.removeItem(at: dupThemeFile)
        try? FileManager.default.removeItem(at: themesDir.appendingPathComponent("escape.json5"))

        // Nested theme file + real watcher test (both in-place write and nested atomic save)
        let nestedDir = themesDir.appendingPathComponent("solar", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("theme.json5")
        let solarV1 = validThemeJSON
            .replacingOccurrences(of: "gruvbox-warm", with: "solar-desk")
            .replacingOccurrences(of: "Gruvbox Warm", with: "Solar V1")
        try Data(solarV1.utf8).write(to: nestedFile)
        themeStore.reloadUserThemes()
        #expect(themeStore.theme(forKey: "solar-desk")?.name == "Solar V1")

        let inPlaceSem = DispatchSemaphore(value: 0)
        let nestedSem = DispatchSemaphore(value: 0)
        themeStore.startWatching {
            if themeStore.theme(forKey: "gruvbox-warm")?.name == "Gruvbox InPlace" {
                inPlaceSem.signal()
            }
            if themeStore.theme(forKey: "solar-desk")?.name == "Solar V2" {
                nestedSem.signal()
            }
        }
        defer { themeStore.stopWatching() }

        // In-place overwrite (without atomic rename) on existing top-level theme file.
        let gruvboxV2 = validThemeJSON.replacingOccurrences(of: "Gruvbox Warm", with: "Gruvbox InPlace")
        let fh = try FileHandle(forWritingTo: themeFile)
        try fh.truncate(atOffset: 0)
        try fh.write(contentsOf: Data(gruvboxV2.utf8))
        try fh.close()
        #expect(inPlaceSem.wait(timeout: .now() + 2.0) == .success)

        // Atomic rename inside nested `solar/` subdirectory.
        let solarV2 = solarV1.replacingOccurrences(of: "Solar V1", with: "Solar V2")
        let tmpNested = nestedDir.appendingPathComponent(".solar-tmp.json5")
        try Data(solarV2.utf8).write(to: tmpNested)
        #expect(rename(tmpNested.path, nestedFile.path) == 0)
        #expect(nestedSem.wait(timeout: .now() + 2.0) == .success)

        // Break gruvbox-warm.json5 -> last-known-good must remain active.
        try Data("{ invalid".utf8).write(to: themeFile)
        themeStore.reloadUserThemes()
        #expect(themeStore.theme(forKey: "gruvbox-warm")?.name == "Gruvbox InPlace")
        #expect(themeStore.lastErrorSummary() != nil)

        // 4. ThemeSpec adaptive + per-display config parsing & serialization round-trip.
        #expect(ThemeSpec.parse("terminal") == .fixed("terminal"))
        #expect(ThemeSpec.parse("gruvbox-warm") == .fixed("gruvbox-warm"))
        #expect(ThemeSpec.parse("light:flight,dark:noir") == .adaptive(light: "flight", dark: "noir"))
        #expect(ThemeSpec.parse("dark:noir, light:flight") == .adaptive(light: "flight", dark: "noir"))
        #expect(ThemeSpec.parse("light:flight,light:noir") == nil)
        #expect(ThemeSpec.parse("light:flight") == nil)
        #expect(ThemeSpec.parse("bad theme!") == nil)

        let cfg = UnderlayConfig.parse("""
            theme = light:flight,dark:gruvbox-warm
            theme.built-in = bladerunner
            theme.external = light:terminal,dark:noir
            theme.aa-bb = quake
            """)
        #expect(cfg.hasAnyAdaptiveTheme)
        #expect(cfg.resolveThemeKey(displayUUID: nil, isBuiltIn: true, isDarkAppearance: true) == "bladerunner")
        #expect(cfg.resolveThemeKey(displayUUID: nil, isBuiltIn: false, isDarkAppearance: false) == "terminal")
        #expect(cfg.resolveThemeKey(displayUUID: nil, isBuiltIn: false, isDarkAppearance: true) == "noir")
        #expect(cfg.resolveThemeKey(displayUUID: "aa-bb", isBuiltIn: false, isDarkAppearance: true) == "quake")
        #expect(UnderlayConfig.parse(cfg.serialize()) == cfg)

        // 5. PackStore resolves per-display custom themes without mutating default activeTheme.
        let packStore = PackStore(packsDirectory: packsDir, sentinelDirectory: root, theme: PackTheme.theme(for: .terminal))
        let altPack = packStore.resolvePack(for: "workstation", theme: customTheme).pack
        #expect(altPack.themeStyle.themeKey == "gruvbox-warm")
        #expect(altPack.themeStyle.palette.ink == customTheme.style.palette.ink)
        #expect(packStore.activeTheme.themeKey == "terminal")

        // 6. CSS Grid-style ASCII `areas` layout compilation + strict rectangle validation + per-panel rasterBytes.
        let areasPackJSON = """
        {
          schemaVersion: 1,
          id: 'areas-demo',
          name: 'Areas Demo',
          panels: {
            agents: { module: 'agents', rows: 4 },
            cpu: { module: 'cpu' },
            mem: { module: 'memoryDisk' },
            route: { module: 'route' },
          },
          layouts: {
            full: {
              regions: [{
                anchor: 'fill',
                inset: 12,
                gap: 8,
                cols: ['1.2fr', '1fr', '1fr'],
                rows: ['1fr', '1fr'],
                areas: [
                  'agents  cpu   route',
                  'agents  mem   .',
                ],
              }],
            },
            compact: {
              regions: [{
                anchor: 'top',
                inset: 10,
                gap: 6,
                width: '100%',
                height: 60,
                areas: ['cpu mem'],
              }],
            },
          },
        }
        """
        let areasPack = try PackCompiler.compile(data: Data(areasPackJSON.utf8), theme: customTheme).get()
        let fullCells = try #require(areasPack.layouts["full"]?.regions.first?.cells)
        #expect(fullCells.count == 4)
        #expect(fullCells.contains(CompiledCell(panel: "agents", col: 0, row: 0, colSpan: 1, rowSpan: 2)))
        #expect(fullCells.contains(CompiledCell(panel: "cpu", col: 1, row: 0, colSpan: 1, rowSpan: 1)))
        #expect(fullCells.contains(CompiledCell(panel: "route", col: 2, row: 0, colSpan: 1, rowSpan: 1)))
        #expect(fullCells.contains(CompiledCell(panel: "mem", col: 1, row: 1, colSpan: 1, rowSpan: 1)))
        let compactRegion = try #require(areasPack.layouts["compact"]?.regions.first)
        #expect(compactRegion.cols == [.fr(1), .fr(1)])
        #expect(compactRegion.rows == [.fr(1)])

        let fixture = PackCompiler.standardDisplayFixtures[0]
        let areasPlan = try PackCompiler.resolveLayout(
            pack: areasPack, mode: .full,
            displaySize: fixture.size, visibleRect: fixture.visibleRect, backingScale: fixture.backingScale
        )
        #expect(areasPlan.panels.count == 4)
        #expect(areasPlan.panels.allSatisfy { $0.rasterBytes > 0 })
        #expect(areasPlan.panels.reduce(0) { $0 + $1.rasterBytes } == areasPlan.resources.ownedRasterBytes)

        // Non-rectangular (L-shaped) area must fail validation.
        let lShapeJSON = areasPackJSON.replacingOccurrences(
            of: "'agents  mem   .'",
            with: "'agents  agents .'"
        ).replacingOccurrences(
            of: "'agents  cpu   route'",
            with: "'agents  cpu   mem'"
        )
        switch PackCompiler.compile(data: Data(lShapeJSON.utf8)) {
        case .success:
            Issue.record("Expected L-shaped area to fail compilation")
        case .failure(let err):
            #expect(err.message.contains("single rectangle"))
        }

        // Specifying both `areas` and `cells` must fail validation.
        let bothAreasAndCells = """
        {
          schemaVersion: 1, id: 'both-test', name: 'Both',
          panels: { p: { module: 'cpu' } },
          layouts: {
            full: { regions: [{ cols: ['1fr'], rows: ['1fr'], areas: ['p'], cells: [{ panel: 'p', cell: [0,0,1,1] }] }] },
            compact: { regions: [{ areas: ['p'] }] },
          },
        }
        """
        if case .success = PackCompiler.compile(data: Data(bothAreasAndCells.utf8)) {
            Issue.record("Expected region specifying both areas and cells to fail")
        }
    }

    @Test func menuBarFormatFixedWidthZeroJitterAndConfigRoundTrip() throws {
        // 1. All presets parse cleanly and compute deterministic fixed width.
        for preset in MenuBarFormatSpec.presets {
            let spec = try #require(MenuBarFormatSpec.parse(preset.template))
            #expect(spec.rawTemplate == preset.template)
            #expect(spec.fixedCharacterCount > 0)
        }

        // 2. Rejects off/none/empty, literal-only, `#` comment char, control chars, unknown metrics, and >6 placeholders.
        #expect(MenuBarFormatSpec.parse("off") == nil)
        #expect(MenuBarFormatSpec.parse("none") == nil)
        #expect(MenuBarFormatSpec.parse("") == nil)
        #expect(MenuBarFormatSpec.parse("CPU ONLY") == nil)
        #expect(MenuBarFormatSpec.parse("CPU #{cpu.total:pct0}") == nil)
        #expect(MenuBarFormatSpec.parse("CPU {cpu.total:pct0}\nNEXT") == nil)
        #expect(MenuBarFormatSpec.parse("{does.not.exist:pct0}") == nil)
        #expect(MenuBarFormatSpec.parse("{cpu.total:pct0}{cpu.total:pct0}{cpu.total:pct0}{cpu.total:pct0}{cpu.total:pct0}{cpu.total:pct0}{cpu.total:pct0}") == nil)

        // 3. Fixed-width invariant holds across unavailable, 0%, 7%, 100%, compact counts, and full multi-day uptimes without clipping.
        let spec = try #require(MenuBarFormatSpec.parse("CPU {cpu.total:pct0} · {power.systemWatts:watts} · {proc.agentCount:count} · {host.uptimeSec:uptime}"))
        #expect(spec.requiredGroups.contains(.coreFast))
        #expect(spec.requiredGroups.contains(.power))
        #expect(spec.requiredGroups.contains(.codingAgents))
        #expect(spec.sampleWidthString().count == spec.fixedCharacterCount)

        let renderedUnavailable = spec.renderFixedWidth { _ in .unavailable }
        let renderedLow = spec.renderFixedWidth { m in
            switch m {
            case .cpuTotal: return .number(0.04)
            case .powerSystemWatts: return .number(6.2)
            case .procAgentCount: return .number(1)
            case .hostUptimeSec: return .number(0)
            default: return .unavailable
            }
        }
        let renderedHigh = spec.renderFixedWidth { m in
            switch m {
            case .cpuTotal: return .number(1.0)
            case .powerSystemWatts: return .number(142.8)
            case .procAgentCount: return .number(99999)
            case .hostUptimeSec: return .number(14 * 86400 + 18 * 3600 + 12 * 60)
            default: return .unavailable
            }
        }
        #expect(renderedUnavailable.count == spec.fixedCharacterCount)
        #expect(renderedLow.count == spec.fixedCharacterCount)
        #expect(renderedHigh.count == spec.fixedCharacterCount)
        #expect(!renderedLow.contains("~"))
        #expect(!renderedHigh.contains("~"))
        #expect(renderedLow.contains("  4%"))
        #expect(renderedLow.contains("0d 0h 0m"))
        #expect(renderedHigh.contains("100%"))
        #expect(renderedHigh.contains("142.8W"))
        #expect(renderedHigh.contains("100K"))
        #expect(renderedHigh.contains("14d 18h 12m"))

        // 4. Config parsing preserves template case and round-trips cleanly.
        let parsed = UnderlayConfig.parse("""
            theme = terminal
            menubar_format = CPU {cpu.total:pct0} MEM {memory.usedFraction:pct0}
            """)
        #expect(parsed.menubarFormat?.rawTemplate == "CPU {cpu.total:pct0} MEM {memory.usedFraction:pct0}")
        #expect(UnderlayConfig.parse(parsed.serialize()) == parsed)

        let parsedOff = UnderlayConfig.parse("menubar_format = off\n")
        #expect(parsedOff.menubarFormat == nil)

        // 5. Large compact counts (100.0M) and multi-day durations (152h 23m) fit without `~` truncation.
        let wideSpec = try #require(MenuBarFormatSpec.parse("{ai.todayTokens:count} · {ai.feedAgeSec:duration}"))
        let wideRendered = wideSpec.renderFixedWidth { m in
            switch m {
            case .aiTodayTokens: return .number(100_000_000)
            case .aiFeedAgeSec: return .number(152 * 3600 + 23 * 60)
            default: return .unavailable
            }
        }
        #expect(wideRendered.count == wideSpec.fixedCharacterCount)
        #expect(!wideRendered.contains("~"))
        #expect(wideRendered.contains("100.0M"))
        #expect(wideRendered.contains("152h 23m"))
    }

    @Test func localFeedStatusDistinguishesPermissionsMissingAndStaleData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("feeds")
        let file = dir.appendingPathComponent(LocalFeed.agents.filename)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(LocalFeed.directoryStatus(at: dir) == .missing)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #expect(LocalFeed.directoryStatus(at: dir) == .ok)
        #expect(LocalFeed.agents.inspect(in: dir).status == .missing)
        try Data("{}".utf8).write(to: file)
        #expect(LocalFeed.agents.inspect(in: dir).status == .invalid)
        let entry = RawAgentEventEntry(sessionId: "desk", agent: .claude, state: .waitingApproval, updatedAtUnixSeconds: 100, ttlSeconds: 60)
        try AgentEventStore.record(entry: entry, feedsDirectory: dir, nowUnixSeconds: 100)
        #expect(LocalFeed.agents.inspect(in: dir, now: 110).status == .live)
        #expect(LocalFeed.agents.inspect(in: dir, now: 200).status == .stale)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        #expect(LocalFeed.directoryStatus(at: link) == .symlinkRejected)
        #expect(LocalFeed.agents.inspect(in: link).status == .permissionDenied)
        if geteuid() != 0 {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            #expect(LocalFeed.directoryStatus(at: dir) == .permissionDenied)
        }
    }

    @Test func menuBarPreservesExistingFullWidthTemplateOnSave() throws {
        let template = "Agents {proc.agentCount:count} | Tokens {ai.todayTokens:count} | Age {ai.feedAgeSec:duration} | {cpu.total:pct0}"
        let config = UnderlayConfig.parse("menubar_format = \(template)\n")
        #expect(UnderlayConfig.parse(config.serialize()).menubarFormat?.rawTemplate == template)
    }

    @Test func watchedFolderCanBeRemovedAndRestoredAfterAReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let themes = root.appendingPathComponent("themes")
        let removed = root.appendingPathComponent("removed")
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = "{ schemaVersion: 1, id: 'desk', name: 'Desk', extends: 'terminal' }"
        try Data(source.utf8).write(to: themes.appendingPathComponent("desk.json5"))
        let store = ThemeStore(themesDirectory: themes)
        try #require(store.theme(forKey: "desk") != nil)
        let gone = DispatchSemaphore(value: 0)
        let restored = DispatchSemaphore(value: 0)
        store.startWatching {
            if store.theme(forKey: "desk") == nil { gone.signal() }
            else { restored.signal() }
        }
        defer { store.stopWatching() }
        try FileManager.default.moveItem(at: themes, to: removed)
        try #require(gone.wait(timeout: .now() + 2) == .success)
        try FileManager.default.moveItem(at: removed, to: themes)
        #expect(restored.wait(timeout: .now() + 2) == .success)
        #expect(store.theme(forKey: "desk")?.name == "Desk")
    }

    @Test func nestedViewReloadsInPlaceAndAfterReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("desk")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("pack.json5")
        let source = try #require(BuiltInPacks.source(id: "overview")?.json5)
        func version(_ id: String) -> Data {
            Data(source.replacingOccurrences(of: "id: 'overview'", with: "id: '\(id)'").utf8)
        }
        try version("one").write(to: file)
        let store = PackStore(packsDirectory: root)
        try #require(store.pack(id: "one") != nil)
        let edited = DispatchSemaphore(value: 0)
        let replaced = DispatchSemaphore(value: 0)
        let reedited = DispatchSemaphore(value: 0)
        store.startWatching {
            if store.pack(id: "two") != nil { edited.signal() }
            if store.pack(id: "six") != nil { replaced.signal() }
            if store.pack(id: "ten") != nil { reedited.signal() }
        }
        defer { store.stopWatching() }
        func edit(_ id: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: version(id))
            try handle.close()
        }
        try edit("two")
        try #require(edited.wait(timeout: .now() + 2) == .success)
        try version("six").write(to: file, options: .atomic)
        try #require(replaced.wait(timeout: .now() + 2) == .success)
        try edit("ten")
        #expect(reedited.wait(timeout: .now() + 2) == .success)
        #expect(store.pack(id: "six") == nil)
    }

    @Test func themeWatcherFollowsOnlyAnInDirectoryTarget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let themes = root.appendingPathComponent("themes")
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = themes.appendingPathComponent(".colors")
        let theme = "{ schemaVersion: 1, id: 'desk', name: 'One', extends: 'terminal' }"
        try Data(theme.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: themes.appendingPathComponent("desk.json5"), withDestinationURL: target)
        let store = ThemeStore(themesDirectory: themes)
        #expect(store.theme(forKey: "desk")?.name == "One")
        let changed = DispatchSemaphore(value: 0)
        store.startWatching {
            if store.theme(forKey: "desk")?.name == "Two" { changed.signal() }
        }
        defer { store.stopWatching() }
        let file = try FileHandle(forWritingTo: target)
        try file.write(contentsOf: Data(theme.replacingOccurrences(of: "One", with: "Two").utf8))
        try file.close()
        #expect(changed.wait(timeout: .now() + 2) == .success)
    }

    @Test func packStorePerDisplayCustomTokensAndThemeStoreInvalidDirErrors() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("underlay-p5-hardening-\(UUID().uuidString)", isDirectory: true)
        let packsDir = root.appendingPathComponent("packs", isDirectory: true)
        try FileManager.default.createDirectory(at: packsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // User theme defining a custom token `$brand` not present in default `terminal` theme.
        let brandThemeJSON = """
        {
          schemaVersion: 1,
          id: 'brand-desk',
          name: 'Brand Desk',
          extends: 'terminal',
          tokens: {
            brand: '#7cd4f5ff',
          },
        }
        """
        let brandTheme = try ThemeCompiler.compile(data: Data(brandThemeJSON.utf8)).get()

        // User pack referencing `$brand` fails compilation against default `terminal` theme,
        // but must still compile and resolve cleanly when requested for a display using `brand-desk`.
        let brandPackJSON = """
        {
          schemaVersion: 1,
          id: 'brand-pack',
          name: 'Brand Pack',
          panels: {
            cpu: {
              module: 'cpu',
              accent: '$brand',
            },
          },
          layouts: {
            full: { regions: [{ anchor: 'fill', inset: 12, areas: ['cpu'] }] },
            compact: { regions: [{ anchor: 'top', inset: 10, width: '100%', height: 60, areas: ['cpu'] }] },
          },
        }
        """
        try Data(brandPackJSON.utf8).write(to: packsDir.appendingPathComponent("brand-pack.json5"))

        let packStore = PackStore(packsDirectory: packsDir, sentinelDirectory: root, theme: PackTheme.theme(for: .terminal))
        // Default theme cannot compile `$brand`, so resolving against `brand-desk` must succeed.
        let resolvedBrand = packStore.resolvePack(for: "brand-pack", theme: brandTheme)
        #expect(resolvedBrand.isUserPack)
        #expect(resolvedBrand.pack.id == "brand-pack")
        #expect(resolvedBrand.pack.themeStyle.themeKey == "brand-desk")
        #expect(packStore.lastErrorSummary() == nil)
        #expect(packStore.pack(id: "brand-pack", theme: brandTheme)?.name == "Brand Pack")
        #expect(packStore.allDescriptors(theme: brandTheme).contains { $0.id == "brand-pack" })
        #expect(packStore.resolveDescriptor(for: "brand-pack", theme: brandTheme).pack == resolvedBrand.pack)
        #expect(packStore.validationError(for: "brand-pack", theme: brandTheme) == nil)
        let copy = try packStore.duplicatePack(id: "brand-pack", theme: brandTheme)
        #expect(packStore.pack(id: copy.id, theme: brandTheme)?.isUserPack == true)
        #expect(packStore.pack(id: copy.id) == nil)
        try FileManager.default.removeItem(at: copy.url)
        packStore.reloadUserPacks()

        // Resolving `brand-pack` against an alternate theme that ALSO lacks `$brand` (e.g. `quake`)
        // must fall back to Workstation compiled with `quake` (NOT default `terminal`).
        let quakeTheme = PackTheme.theme(for: .quake)
        let resolvedFallback = packStore.resolvePack(for: "brand-pack", theme: quakeTheme)
        #expect(!resolvedFallback.isUserPack)
        #expect(resolvedFallback.pack.id == BuiltInPacks.defaultID)
        #expect(resolvedFallback.pack.themeStyle.themeKey == "quake")
        #expect(packStore.validationError(for: "brand-pack", theme: quakeTheme)?.contains("$brand") == true)
        #expect(packStore.validationError(for: "not-here", theme: quakeTheme) == nil)

        let file = packsDir.appendingPathComponent("brand-pack.json5")
        func save(_ source: String) throws -> CompiledPack {
            try Data(source.utf8).write(to: file, options: .atomic)
            packStore.reloadUserPacks()
            return packStore.resolvePack(for: "brand-pack", theme: brandTheme).pack
        }
        let plain = brandPackJSON.replacingOccurrences(of: "$brand", with: "$ink")
            .replacingOccurrences(of: "Brand Pack", with: "Plain")
        #expect(try save(plain).name == "Plain")
        #expect(try save(brandPackJSON).name == "Brand Pack")
        #expect(try save("{").name == "Brand Pack")
        #expect(packStore.lastErrorSummary() != nil)
        let tooSmall = brandPackJSON.replacingOccurrences(of: "height: 60", with: "height: 5")
            .replacingOccurrences(of: "Brand Pack", with: "Invalid")
        #expect(try save(tooSmall).name == "Brand Pack")
        #expect(packStore.lastErrorSummary() != nil)
        let renamed = brandPackJSON.replacingOccurrences(of: "brand-pack", with: "renamed")
        #expect(try save(renamed).id == BuiltInPacks.defaultID)
        #expect(packStore.resolvePack(for: "renamed", theme: brandTheme).isUserPack)
        try FileManager.default.removeItem(at: file)
        packStore.reloadUserPacks()
        #expect(!packStore.resolvePack(for: "renamed", theme: brandTheme).isUserPack)
        #expect(try save(tooSmall).id == BuiltInPacks.defaultID)
        #expect(packStore.lastErrorSummary(excludingPackIDs: ["brand-pack"]) == nil)
        try Data("{invalid".utf8).write(to: packsDir.appendingPathComponent("zzz-other.json5"))
        packStore.reloadUserPacks()
        #expect(packStore.lastErrorSummary(excludingPackIDs: ["brand-pack"])?.contains("zzz-other.json5") == true)

        // ThemeStore must surface directory enumeration errors (e.g. regular file passed as themes dir),
        // while keeping an absent directory error-free.
        let missingStore = ThemeStore(themesDirectory: root.appendingPathComponent("does-not-exist", isDirectory: true))
        #expect(missingStore.errorsByFile().isEmpty)

        let regularFile = root.appendingPathComponent("not-a-dir.txt")
        try Data("hello".utf8).write(to: regularFile)
        let badDirStore = ThemeStore(themesDirectory: regularFile)
        #expect(!badDirStore.errorsByFile().isEmpty)
    }
}
