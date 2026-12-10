import AppKit
import Foundation
import UnderlayRuntime

if CommandLine.arguments.contains("--help") {
    print(CLIOptions.help)
} else {
    let options = CLIOptions(arguments: CommandLine.arguments)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if let outPath = options.demoScreenshotPath {
        let loaded = UnderlayConfig.load(from: options.configURL)
        let targetPack: String
        let targetMode: PackMode
        switch options.assignmentOverride ?? loaded.builtInAssignment {
        case .pack(let id, let mode): targetPack = id; targetMode = mode
        case .off: targetPack = BuiltInPacks.defaultID; targetMode = .full
        }
        let themesDir = UnderlayConfig.defaultThemesDirectoryURL(configURL: options.configURL)
        let themeStore = ThemeStore(themesDirectory: themesDir)
        let isDark = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let targetKey = (options.themeOverride ?? loaded.resolveThemeSpec(displayUUID: nil, isBuiltIn: true))
            .resolve(isDarkAppearance: isDark)
        let targetTheme = themeStore.resolveTheme(forKey: targetKey)
        do {
            try DemoScreenshot.render(
                packID: targetPack,
                theme: targetTheme,
                mode: targetMode,
                aiQuotasDisplay: loaded.aiQuotasDisplay,
                replayTraceURL: options.replayTracePath.map { URL(fileURLWithPath: $0) },
                to: URL(fileURLWithPath: outPath)
            )
            exit(0)
        } catch {
            fputs("Screenshot error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    let controller = AppController(options: options)
    app.delegate = controller
    app.run()
}
