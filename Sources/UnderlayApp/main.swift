import AppKit

if CommandLine.arguments.contains("--help") {
    print(CLIOptions.help)
} else {
    let options = CLIOptions(arguments: CommandLine.arguments)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = AppController(options: options)
    app.delegate = controller
    app.run()
}
