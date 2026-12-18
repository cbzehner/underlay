import AppKit
import Testing
import TelemetryCore
import UnderlayRuntime
@testable import UnderlayApp

@MainActor
struct UnderlayAppTests {
    private func withApp(_ check: (AppController) throws -> Void) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config")
        let app = AppController(options: CLIOptions(arguments: ["Underlay", "--config", config.path]))
        defer {
            app.peekController.teardown()
            app.tickQueue.sync {}
        }
        try check(app)
    }

    @Test func peekMenuUsesAppKitKeyEquivalents() {
        for (key, expected) in [("u", "u"), ("space", " "), ("tab", "\t"), ("grave", "`"),
                                ("minus", "-"), ("equal", "="), ("f1", "\u{f704}"), ("f12", "\u{f70f}")] {
            guard case let .hotkey(spec) = PeekHotkeySpec.parse("ctrl+opt+" + key) else {
                Issue.record("Unsupported key \(key)")
                continue
            }
            #expect(spec.menuKeyEquivalent == expected)
        }
    }

    @Test func narrowHeadersDropWholeSecondaryFieldsBeforeClippingTheState() throws {
        let frame = DemoScreenshot.makeSyntheticFrame(aiQuotasDisplay: .used)
        let pack = try PackCompiler.compileTarget("builtin:workstation")
        let header = try #require(pack.panels["route"]?.widgets.first?.template?.render(resolve: frame.resolveMetric))
        let vpn = try #require(header.split(separator: "\t").last.map(String.init))
        let details = "20 FLOW · 5 IP · 5 REG"
        for style in ThemeFontStyle.allCases {
            let atlas = GlyphAtlasCache.shared.atlas(size: 10, scale: 2, fontStyle: style)
            for expected in ["", "20 FLOW", "20 FLOW · 5 IP", details] {
                let width = atlas.measureWidth(expected)
                #expect(atlas.headerDetails(details, maxPixelWidth: width) == expected)
            }
            #expect(atlas.headerDetails(details, maxPixelWidth: atlas.measureWidth("20 FLO")) == "")
            #expect(atlas.headerDetails(vpn, maxPixelWidth: atlas.measureWidth("VPN TUNNEL")) == "VPN TUNNEL")
        }
    }

    @Test func compactDashboardShowsWhyAnAgentNeedsAttention() throws {
        let frame = DemoScreenshot.makeSyntheticFrame(aiQuotasDisplay: .used)
        let pack = try PackCompiler.compileTarget("builtin:workstation")
        let strip = try #require(pack.panels["strip"])
        let fields = strip.widgets.compactMap { $0.template?.render(resolve: frame.resolveMetric) }
        #expect(fields.contains { $0.contains("AGENTS") && $0.contains("APPROVAL") })
    }

    @Test func menuStartsWithStatusAndKeepsSetupInSettings() throws {
        try withApp { app in
            let frame = DemoScreenshot.makeSyntheticFrame(aiQuotasDisplay: .used)
            app.lastFrame = frame
            app.menuWillOpen(app.menu)
            let top = app.menu.items.filter { !$0.isSeparatorItem }
            #expect(top.first?.title == "CPU 22%    Memory 64%")
            #expect(top.dropFirst().prefix(2).map(\.title) == ["Peek", "Recent Activity"])
            #expect(top.suffix(3).map(\.title) == ["Settings", "Hide Underlay", "Quit Underlay"])
            #expect(top.count <= 8)
            let settings = try #require(app.menu.item(withTitle: "Settings")?.submenu)
            let integrations = try #require(settings.item(withTitle: "Integrations")?.submenu)
            settings.update()
            #expect(settings.item(withTitle: "Integrations")?.isEnabled == true)
            #expect(integrations.items.isEmpty)
            guard ProcessInfo.processInfo.environment["UNDERLAY_FEEDS_DIR"] == nil else { return }
            app.menuWillOpen(integrations)
            #expect(integrations.items.count == 4)
            #expect(integrations.items.allSatisfy { $0.title.contains("No Data") })
            #expect(!FileManager.default.fileExists(atPath: app.configURL.path))
        }
    }

    @Test func menuShowsTheQuotaPanelOnlyWhenTheFeedHasData() throws {
        guard ProcessInfo.processInfo.environment["UNDERLAY_FEEDS_DIR"] == nil, NSScreen.main != nil else { return }
        try withApp { app in
            app.menuWillOpen(app.menu)
            #expect(app.menu.items.allSatisfy { $0.view == nil })

            let feeds = app.configURL.deletingLastPathComponent().appendingPathComponent("feeds")
            try FileManager.default.createDirectory(at: feeds, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let feed = """
            {"schemaVersion": 1, "generatedAt": \(Date().timeIntervalSince1970), "providers": [
              {"name": "Claude work", "window": "5h", "usedFraction": 0.28},
              {"name": "Codex team", "window": "7d", "usedFraction": 0.41}
            ]}
            """
            let file = feeds.appendingPathComponent("ai-quotas.json")
            try Data(feed.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

            app.menuWillOpen(app.menu)
            #expect(app.menu.items.filter { $0.view != nil }.count == 1)
        }
    }

    @Test func quotaPanelRendersInEveryThemeAndGrowsWithItsRows() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { return }
        let themes = ThemeStore(themesDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        func height(providers: Int, theme: PackTheme) throws -> CGFloat {
            let rows = (0..<providers).map { AIQuotaProviderRow(id: "p\($0)", name: "Provider \($0)", window: "7d", usedFraction: 0.4, paceLevel: .onPace) }
            let quotas = AIQuotaSnapshot(providers: rows, burnState: .nominal, status: DomainStatus(freshness: .live))
            let panel = try #require(QuotaMenuPanel(quotas: quotas, theme: theme, display: .used, screen: screen))
            defer { panel.teardown() }
            return panel.view.frame.height
        }
        for theme in themes.allThemes() {
            #expect(try height(providers: 6, theme: theme) > height(providers: 1, theme: theme))
        }
    }

    @Test func menuDoesNotOfferToHideAnAlreadyDisabledDashboard() throws {
        try withApp { app in
            guard !NSScreen.screens.isEmpty else { return }
            app.config.builtInAssignment = .off
            app.config.externalAssignment = .off
            app.menuWillOpen(app.menu)
            #expect(app.menu.item(withTitle: "Hide Underlay") == nil)
            #expect(app.menu.items.first?.title.contains("Choose a view") == true)
            #expect(app.menu.items.contains { $0.title.hasPrefix("View") && $0.submenu != nil })
        }
    }

    @Test func alertAndHistoryOpenTheSelectedItemAndNeverRetarget() throws {
        try withApp { app in
            guard !NSScreen.screens.isEmpty else { return }
            let frame = DemoScreenshot.makeSyntheticFrame(aiQuotasDisplay: .used)
            let pack = app.packStore.fallbackPack
            let peek = app.peekController
            peek.resolvePackForScreen = { _ in (pack, .full, pack) }
            app.lastFrame = frame
            app.recordAttention(frame: frame, hookStates: ["demo": .waitingApproval])
            app.menuWillOpen(app.menu)
            let alert = try #require(app.menu.items.first { $0.title.contains("Claude needs approval") })
            let recent = try #require(app.menu.item(withTitle: "Recent Activity")?.submenu)
            let item = try #require(recent.items.first { $0.representedObject is PeekInspection })
            let selected = try #require((item.representedObject as? PeekInspection)?.event)
            var newer = selected
            newer.id += 1
            newer.summary = "A different event"
            peek.update(frame: frame, evaluated: EvaluatedRules(), journalEvents: [selected, newer], quietMode: true)
            peek.handleHotkeyDown(nowNs: 100)
            app.inspectItem(alert)
            peek.handleHotkeyUp(nowNs: 400_000_100)
            #expect(peek.presentationMode == .latched)
            #expect(peek.selectedTargetID == "row:agents:procAgents:5510:1")
            #expect(peek.rewindCursor.isLive)
            let panel = try #require(NSApp.windows.first { $0.delegate === peek })
            let view = try #require(panel.contentView)
            var invoked: [PeekAction] = []
            peek.onExecuteAction = { invoked.append($0); return nil }
            func press(_ keyCode: UInt16, _ character: String) throws {
                let key = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                    windowNumber: panel.windowNumber, context: nil, characters: character,
                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode
                ))
                view.keyDown(with: key)
            }
            try press(36, "\r")
            #expect(invoked.first?.label == "Copy Details")
            if case .copy(_, let message) = invoked.first { #expect(message.contains("Review changes")) }
            try press(5, "g")
            try press(36, "\r")
            #expect(invoked.count == 1)
            try press(5, "g")
            try press(33, "[")
            #expect(peek.rewindCursor == .event(id: newer.id))
            try press(33, "[")
            #expect(peek.rewindCursor == .event(id: selected.id))
            try press(30, "]")
            #expect(peek.rewindCursor == .event(id: newer.id))
            try press(37, "l")
            #expect(peek.rewindCursor.isLive)
            app.inspectItem(alert)

            // The same session can ask for another approval while the menu is open.
            var changed = frame.snapshot
            changed.codingAgents?.agents[0].hookSummary = "A different request"
            let anotherRequest = TelemetryFrame(snapshot: changed, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
            peek.update(frame: anotherRequest, evaluated: EvaluatedRules(), journalEvents: [selected, newer], quietMode: true)
            #expect(peek.rewindCursor.selectedEvent(in: [])?.detail?.contains("Review changes") == true)
            peek.update(frame: frame, evaluated: EvaluatedRules(), journalEvents: [selected, newer], quietMode: true)
            app.inspectItem(alert)

            // A new hook session in the same process is a different subject.
            var snap = frame.snapshot
            snap.codingAgents?.agents[0].sessionId = "replacement"
            let nextFrame = TelemetryFrame(snapshot: snap, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
            peek.update(frame: nextFrame, evaluated: EvaluatedRules(), journalEvents: [selected, newer], quietMode: true)
            #expect(peek.rewindCursor.selectedEvent(in: [])?.summary == "Claude needs approval · underlay")
            #expect(peek.selectedTargetID == nil)
            invoked.removeAll()
            try press(36, "\r")
            try press(19, "2")
            #expect(invoked.map(\.label) == ["Copy Event"])
            app.inspectItem(item)
            #expect(peek.rewindCursor == .event(id: selected.id))
            peek.update(frame: nextFrame, evaluated: EvaluatedRules(), journalEvents: [newer], quietMode: true)
            #expect(peek.rewindCursor.selectedEvent(in: [newer]) == selected)
            app.inspectItem(item)
            #expect(peek.rewindCursor.selectedEvent(in: [newer]) == selected)
            try press(53, "\u{1b}")
            #expect(!peek.isVisible)

            peek.resolvePackForScreen = { _ in (pack, .compact, pack) }
            peek.invalidateCanvas()
            peek.update(frame: frame, evaluated: EvaluatedRules(), journalEvents: [], quietMode: true)
            app.inspectItem(alert)
            #expect(peek.rewindCursor.selectedEvent(in: [])?.detail?.contains("Review changes") == true)
            #expect(app.config.builtInAssignment == .pack(id: "workstation", mode: .full))
            peek.dismiss()
        }
    }

    @Test func coveredAlertsWaitForLiveRowsAndRejectReplacementRequests() throws {
        try withApp { app in
            guard !NSScreen.screens.isEmpty else { return }
            let peek = app.peekController
            let pack = app.packStore.fallbackPack
            peek.resolvePackForScreen = { _ in (pack, .full, pack) }
            var live = DemoScreenshot.makeSyntheticFrame(aiQuotasDisplay: .used).snapshot
            var process = try #require(live.processes?.topCpu.first)
            process.flag = .highCpu
            live.processes?.runaways = [process]
            func frame(_ sample: TelemetrySnapshot) -> TelemetryFrame {
                TelemetryFrame(snapshot: sample, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
            }
            func update(_ sample: TelemetrySnapshot) {
                peek.update(frame: frame(sample), evaluated: EvaluatedRules(), journalEvents: [], quietMode: true)
            }
            var covered = live
            covered.codingAgents = nil
            covered.processes = nil
            var baseline = live
            baseline.codingAgents?.status.freshness = .baseline
            baseline.processes?.status.freshness = .baseline
            baseline.processes?.isBaseline = true
            let signal = AttentionSignal(sourceKey: "sys:agents", panelID: nil, level: .needsYou, title: "Approval", detail: "Edit")
            let approval = PeekInspection(signal: signal, frame: frame(live), metric: .procAgentState)
            let runaway = PeekInspection(signal: signal, frame: frame(live), metric: nil, process: process.key)

            for (alert, suffix) in [(approval, ":5510:1"), (runaway, ":4120:1")] {
                update(covered)
                peek.inspect(alert)
                #expect(peek.rewindCursor == .snapshot(alert.event))
                update(baseline)
                #expect(peek.rewindCursor == .snapshot(alert.event))
                #expect(peek.selectedTargetID == nil)
                update(live)
                #expect(peek.rewindCursor.isLive)
                #expect(peek.selectedTargetID?.hasSuffix(suffix) == true)
                peek.dismiss()
            }

            update(covered)
            peek.inspect(approval)
            var replacement = live
            replacement.codingAgents?.agents[0].hookSummary = "Different request"
            update(replacement)
            update(live)
            #expect(peek.rewindCursor == .snapshot(approval.event))
        }
    }

    @Test func coveredDashboardRetainsHookStateUntilTheClearingSample() throws {
        try withApp { app in
            let frame = DemoScreenshot.makeSyntheticFrame(aiQuotasDisplay: .used)
            app.lastFrame = frame
            app.recordAttention(frame: frame, hookStates: ["demo": .waitingApproval])
            #expect(app.lastStatusAttention == .needsYou)
            app.state.allSurfacesOccluded = true
            app.reschedule()
            #expect(app.lastFrame?.snapshot.codingAgents == nil)
            #expect(app.lastHookStates == ["demo": .waitingApproval])
            app.menuWillOpen(app.menu)
            let alert = app.menu.items.first { $0.title.contains("Claude needs approval") }
            #expect(alert?.toolTip?.contains("Review changes") == true)
            var snap = frame.snapshot
            snap.codingAgents = CodingAgentSnapshot(fleetState: .clear, status: DomainStatus(freshness: .live))
            let cleared = TelemetryFrame(snapshot: snap, cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [], packError: nil)
            app.recordAttention(frame: cleared, hookStates: nil, sentinelSource: "thermal", observedGroups: [.power])
            #expect(app.lastHookStates == ["demo": .waitingApproval])
            #expect(app.lastStatusAttention == .needsYou)
            app.menuWillOpen(app.menu)
            #expect(app.menu.items.first { $0.title.contains("Claude needs approval") }?.toolTip?.contains("Review changes") == true)
            app.recordAttention(frame: cleared, hookStates: [:], sentinelSource: "agent-events", observedGroups: [.codingAgents])
            #expect(app.lastStatusAttention != .needsYou)
            #expect(app.lastHookStates.isEmpty)
            app.menuWillOpen(app.menu)
            #expect(!app.menu.items.contains { $0.title.contains("needs approval") })
            #expect(app.timer == nil)
        }
    }

    @Test func powerChangeWhileCoveredKeepsPendingProbes() throws {
        try withApp { app in
            app.state.allSurfacesOccluded = true
            app.reschedule()
            let generation = app.generation
            app.state.isOnBattery.toggle()
            app.reschedule()
            #expect(app.decision == .paused(.occluded))
            #expect(app.timer == nil)
            #expect(app.generation == generation)
        }
    }

    @Test func duplicateCopiesTheDisplayedFallbackDuringRecoveryAndAfterDeletion() throws {
        guard let display = NSScreen.screens.compactMap(DisplayIdentity.init).first else { return }
        for recovery in [true, false] {
            try withApp { app in
                app.state.isHidden = true
                app.bootFallbackTriggered = recovery
                app.config.builtInAssignment = .pack(id: recovery ? "vitals" : "deleted", mode: .compact)
                app.config.externalAssignment = app.config.builtInAssignment
                let url = try #require(try app.duplicateCurrentView(on: display))
                #expect(url.lastPathComponent == "my-workstation.json5")
                let saved = UnderlayConfig.load(from: app.configURL)
                #expect(saved.resolveAssignment(displayUUID: display.uuid, isBuiltIn: display.isBuiltIn) == .pack(id: "my-workstation", mode: .compact))
            }
        }
    }

    @Test func sameNameProcessAlertsRemainDistinctInMenuAndOverflow() throws {
        try withApp { app in
            let culprits = (1...4).map { index in
                ProcessRow(key: ProcessKey(pid: Int32(index + 1200), startAbstime: UInt64(index)), name: "swift-frontend",
                           cpuPercent: 220, footprintBytes: 1_024, flag: .highCpu, observedHotSeconds: 45)
            }
            app.addAlerts(to: app.menu, culprits: culprits)
            let overflow = app.menu.item(withTitle: "More Alerts")?.submenu
            #expect(overflow?.items.count == 1)
            let items = app.menu.items + (overflow?.items ?? [])
            let processes = items.compactMap { item -> ProcessKey? in
                guard let alert = item.representedObject as? PeekInspection,
                      case let .process(key) = alert.destination else { return nil }
                #expect(item.title.contains("PID \(key.pid)"))
                return key
            }
            #expect(Set(processes) == Set(culprits.map(\.key)))
        }
    }

    @Test func menuUsesEachDisplaysThemeAndPreservesOtherOverrides() throws {
        try withApp { app in
            guard let display = NSScreen.screens.compactMap(DisplayIdentity.init).first else { return }
            let other = UUID().uuidString
            app.state.isHidden = true
            app.config.setTheme(.fixed("deck"), forDisplayUUID: other)
            if display.isBuiltIn { app.config.builtInTheme = .fixed("brand") }
            else { app.config.externalTheme = .fixed("brand") }
            let theme = "{schemaVersion:1,id:'brand',name:'Brand',extends:'terminal',tokens:{brand:'#7cd4f5ff'}}"
            let pack = """
            { schemaVersion:1, id:'brand-view', name:'Brand View',
              panels:{cpu:{module:'cpu',accent:'$brand'}},
              layouts:{
                full:{regions:[{anchor:'fill',inset:12,areas:['cpu']}]},
                compact:{regions:[{anchor:'top',inset:10,width:'100%',height:60,areas:['cpu']}]}
              } }
            """
            for (folder, source) in [(app.themeStore.themesDirectory, theme), (app.packStore.packsDirectory, pack)] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(source.utf8).write(to: folder.appendingPathComponent("desk.json5"))
            }
            app.themeStore.reloadUserThemes()
            app.packStore.reloadUserPacks()
            #expect(app.packStore.pack(id: "brand-view") == nil)
            app.menuWillOpen(app.menu)
            func firstMenu(_ name: String) throws -> NSMenu {
                let root = try #require(app.menu.items.first { $0.title.hasPrefix(name) }?.submenu)
                return root.items.first?.submenu ?? root
            }
            let views = try firstMenu("View")
            let selected = try #require(views.item(withTitle: "Brand View"))
            app.selectAssignment(selected)
            let saved = UnderlayConfig.load(from: app.configURL)
            #expect(saved.resolveAssignment(displayUUID: display.uuid, isBuiltIn: display.isBuiltIn) == .pack(id: "brand-view", mode: .full))
            app.menuWillOpen(app.menu)
            let themes = try firstMenu("Theme")
            #expect(themes.item(withTitle: "Brand")?.state == .on)
            let candidate = try #require(themes.item(withTitle: "Quake"))
            app.selectTheme(candidate)
            let updated = UnderlayConfig.load(from: app.configURL)
            #expect(updated.resolveThemeSpec(displayUUID: display.uuid, isBuiltIn: display.isBuiltIn) == .fixed("quake"))
            #expect(updated.displayThemes[other] == .fixed("deck"))
            #expect(updated.themeSpec == .fixed("terminal"))
            #expect(updated.resolveAssignment(displayUUID: display.uuid, isBuiltIn: display.isBuiltIn) == .pack(id: "brand-view", mode: .full))
        }
    }

    @Test func menuPreservesViewWhenChangingSize() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config")
        try Data("""
        display.built-in = custom-view:full
        display.external = custom-view:full
        peek_hotkey = off
        """.utf8).write(to: config)
        let app = AppController(options: CLIOptions(arguments: ["Underlay", "--config", config.path]))
        app.state.isHidden = true
        app.menuWillOpen(app.menu)
        defer { app.tickQueue.sync {} }
        let titles = app.menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.contains("Peek"))
        #expect(titles.contains("Recent Activity"))
        #expect(titles.contains { $0.hasPrefix("View") })
        #expect(!titles.contains("Customize"))
        #expect(!titles.contains(PackMode.compact.label))
        func compactItem(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == PackMode.compact.label { return item }
                if let submenu = item.submenu, let result = compactItem(submenu) { return result }
            }
            return nil
        }
        guard !NSScreen.screens.isEmpty else { return }
        let item = try #require(compactItem(app.menu))
        app.selectAssignment(item)
        let saved = UnderlayConfig.load(from: config)
        let first = try #require(NSScreen.screens.compactMap(DisplayIdentity.init).first)
        #expect(saved.resolveAssignment(displayUUID: first.uuid, isBuiltIn: first.isBuiltIn) == .pack(id: "custom-view", mode: .compact))
    }
}
