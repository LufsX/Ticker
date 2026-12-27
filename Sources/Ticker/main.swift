import AppKit
import Darwin

if MainActor.assumeIsolated({ CLI.runIfRequested() || CLI.forwardToExistingInstanceIfNeeded() }) {
    exit(0)
}

// Keep the GUI app detached from any caller working directory or custom TMPDIR (such as ~/Documents)
// so neither Foundation/URLSession nor child tools inherit TCC-protected folder paths.
if Bundle.main.bundleURL.pathExtension == "app" {
    _ = chdir("/")
    unsetenv("PWD")
    unsetenv("OLDPWD")
    setenv("TMPDIR", AppUpdater.systemTemporaryDirectory.path, 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
