import AppKit

// Diagnostics: `Slotbar --dump` prints the detected windows and apps, then exits.
if CommandLine.arguments.contains("--dump") {
    print("Accessibility trusted:", AX.isTrusted)
    print("Native switcher API found:", NativeSwitcher.isAvailable)
    let (items, focused) = WindowManager.scan(WindowManager.currentApps(),
                                              frontPid: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    print("Taskbar items (\(items.count)), focused: \(focused ?? "none")")
    for item in items {
        print("  [\(item.id)] \(item.appName) — \(item.displayTitle)\(item.isMinimized ? " (minimized)" : "")")
    }
    let apps = AppCatalog.scan()
    print("Start menu apps: \(apps.count)")
    for section in AppCatalog.sections(apps) {
        print("  \(section.id): \(section.apps.prefix(4).map(\.name).joined(separator: ", "))\(section.apps.count > 4 ? ", …" : "")")
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
