import AppKit
import TelemetryCore
import UnderlayRuntime

/// The AI Quotas panel shown in the status menu. It mounts the same `aiQuotas` module and
/// renderer as the desktop, so it follows the active theme and `ai_quotas_display`.
final class QuotaMenuPanel {
    private static let width = 480.0
    private static let sideInset = 6.0

    let view: NSView
    private let surface: DisplaySurfaceController

    init?(quotas: AIQuotaSnapshot, theme: PackTheme, display: AIQuotasDisplayMode, screen: NSScreen) {
        // One row per provider and one for the footer. Rows draw taller than the compiler budgets for,
        // so a long table also needs a spare row per six providers or its last lines are cut.
        let count = quotas.providers.count
        let rows = count + 1 + count / 6
        // A pack needs both layouts; the menu only ever shows this one.
        let layout = "{ regions: [{ anchor: 'fill', inset: 0, gap: 0, cols: ['1fr'], rows: ['1fr'], cells: [{ panel: 'aiQuotas', cell: [0, 0, 1, 1] }] }] }"
        let source = """
        {
          schemaVersion: 1, id: 'menu-ai-quotas', name: 'AI Quotas',
          panels: { aiQuotas: { module: 'aiQuotas', rows: \(rows), accent: '$violet' } },
          layouts: { full: \(layout), compact: \(layout) },
          rules: [
            { scope: 'aiQuotas', metric: 'ai.quotaState', op: 'eq', value: 'hot', holdTicks: 0, set: { border: '$warn', accent: '$warn' } },
            { scope: 'aiQuotas', metric: 'ai.quotaState', op: 'eq', value: 'critical', holdTicks: 0, set: { border: '$crit', accent: '$crit' } },
          ],
        }
        """
        guard let pack = try? PackCompiler.compile(data: Data(source.utf8), theme: theme).get() else { return nil }
        let scale = Double(screen.backingScaleFactor)
        func resolve(height: Double) -> ResolvedDisplayPlan? {
            let bounds = PackRect(x: 0, y: 0, width: Self.width, height: height)
            return try? PackCompiler.resolveLayout(
                pack: pack, mode: .full, displaySize: PackSize(width: Self.width, height: height),
                visibleRect: bounds, backingScale: scale
            )
        }
        // Chrome height differs per theme: lay out tall once, then keep only what the table's rows need.
        let trialHeight = 800.0
        guard let table = resolve(height: trialHeight)?.panels.first?.widgets.last else { return nil }
        let tableHeight = PackCompiler.tableSurfaceMetrics(
            widthPt: table.rect.width, heightPt: trialHeight,
            rows: rows, fontSize: table.widget.fontSize, backingScale: scale
        ).ptHeight
        let height = (trialHeight - table.rect.height + tableHeight).rounded(.up)
        guard let plan = resolve(height: height) else { return nil }

        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: Self.width + Self.sideInset * 2, height: height)
        let card = CALayer()
        card.frame = CGRect(x: Self.sideInset, y: 0, width: Self.width, height: height)
        // The desktop scrim is translucent for wallpaper; a menu needs it opaque in light and dark mode.
        let bg = pack.themeStyle.palette.bg
        card.backgroundColor = CGColor(srgbRed: CGFloat(bg.r) / 255, green: CGFloat(bg.g) / 255, blue: CGFloat(bg.b) / 255, alpha: 1)
        card.cornerRadius = 5
        card.masksToBounds = true
        root.addSublayer(card)
        guard let surface = DisplaySurfaceController(embeddedIn: card, screen: screen, pack: pack, mode: .full, plan: plan) else { return nil }

        let frame = RenderFrame(
            snapshot: TelemetrySnapshot(
                monotonicNs: 0,
                cpu: CPUSnapshot(totalBusy: 0, user: 0, system: 0, idle: 1, perCoreBusy: [], perfLevels: []),
                memory: MemorySnapshot(
                    pressure: .normal, totalBytes: 0, usedBytes: 0, appBytes: 0, wiredBytes: 0, compressedBytes: 0,
                    cachedFilesBytes: 0, swapUsedBytes: 0, swapTotalBytes: 0, pageSize: 0, usedFraction: 0
                ),
                network: NetworkSnapshot(interfaceName: "", rxBytesPerSec: 0, txBytesPerSec: 0, isBaseline: true),
                quantized: QuantizedTelemetry(
                    cpuPercent: 0, memoryPercent: 0, memoryPressure: .normal, networkInterface: "", rxKBPerSec: 0, txKBPerSec: 0
                ),
                aiQuotas: quotas
            ),
            cpuHistory: [], memoryHistory: [], netRxHistory: [], netTxHistory: [],
            packError: nil, aiQuotasDisplay: display
        )
        _ = surface.render(frame: frame, force: true)

        let view = NSView(frame: root.frame)
        view.layer = root
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .never
        self.view = view
        self.surface = surface
    }

    func teardown() {
        surface.teardown()
    }
}
