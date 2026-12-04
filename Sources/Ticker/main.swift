import AppKit

if CLI.runIfRequested() {
    exit(0)
}

if CommandLine.arguments.contains("--version") {
    print("Ticker " + AppVersion.current.display)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
