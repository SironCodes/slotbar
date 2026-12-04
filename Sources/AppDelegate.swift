import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Pref {
        static let showTaskbar = "showTaskbar"
        static let windowsCmdTab = "windowsCmdTab"
    }

    private let wm = WindowManager.shared
    private let ui = UIState.shared
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var taskbar: TaskbarController!
    private var switcher: SwitcherController!
    private var startMenu: StartMenuController!
    private var hook: KeyboardHook!
    private var permissionTimer: Timer?

    private var showTaskbar: Bool { defaults.bool(forKey: Pref.showTaskbar) }
    private var windowsCmdTab: Bool { defaults.bool(forKey: Pref.windowsCmdTab) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [Pref.showTaskbar: true, Pref.windowsCmdTab: true])
        installSafetyHandlers()

        startMenu = StartMenuController(ui: ui)
        taskbar = TaskbarController(wm: wm, ui: ui) { [weak self] in self?.toggleStart() }
        switcher = SwitcherController(wm: wm)
        hook = KeyboardHook(switcher: switcher) { [weak self] in self?.toggleStart() }

        setupStatusItem()
        wm.start()
        if showTaskbar { taskbar.show() }

        if AX.promptForTrust() {
            startKeyboardHook()
        } else {
            // Poll until the user grants Accessibility permission in System Settings.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard AX.isTrusted else { return }
                timer.invalidate()
                self?.startKeyboardHook()
                self?.wm.refresh()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NativeSwitcher.setEnabled(true)
    }

    // MARK: Keyboard

    private func startKeyboardHook() {
        hook.switcherEnabled = windowsCmdTab
        let running = hook.start()
        // Only take Cmd+Tab away from macOS if our replacement is actually working.
        NativeSwitcher.setEnabled(!(running && windowsCmdTab))
    }

    /// Makes sure the native Cmd+Tab comes back if the app is killed or crashes.
    private func installSafetyHandlers() {
        NativeSwitcher.setEnabled(true) // also forces the lazy symbol lookup before any signal arrives
        for sig in [SIGTERM, SIGINT, SIGHUP, SIGQUIT] {
            signal(sig) { _ in
                NativeSwitcher.setEnabled(true)
                exit(0)
            }
        }
        for sig in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            signal(sig) { s in
                NativeSwitcher.setEnabled(true)
                signal(s, SIG_DFL)
                raise(s)
            }
        }
        NSSetUncaughtExceptionHandler { _ in NativeSwitcher.setEnabled(true) }
    }

    // MARK: Start menu

    private func toggleStart() {
        startMenu.toggle(anchor: taskbar.isVisible ? taskbar.panel.frame : nil)
    }

    // MARK: Menu bar item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "Slotbar")
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if !AX.isTrusted {
            let warn = NSMenuItem(title: "⚠︎ Grant Accessibility Permission…",
                                  action: #selector(openAccessibilitySettings), keyEquivalent: "")
            warn.target = self
            menu.addItem(warn)
            menu.addItem(.separator())
        }

        menu.addItem(item("Open Start Menu (⌃Esc)", #selector(openStartFromMenu)))
        menu.addItem(.separator())
        menu.addItem(item("Show Taskbar", #selector(toggleTaskbar), checked: showTaskbar))
        menu.addItem(item("Windows-style ⌘Tab", #selector(toggleCmdTab), checked: windowsCmdTab))
        menu.addItem(item("Hide macOS Dock", #selector(toggleDock), checked: DockSettings.isHidden))
        menu.addItem(item("Launch at Login", #selector(toggleLoginItem),
                          checked: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        menu.addItem(item("Quit Slotbar", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, checked: Bool = false, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        it.state = checked ? .on : .off
        return it
    }

    @objc private func openStartFromMenu() {
        // Wait for the status menu to close, otherwise it steals focus back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.startMenu.open(anchor: self.taskbar.isVisible ? self.taskbar.panel.frame : nil)
        }
    }

    @objc private func toggleTaskbar() {
        defaults.set(!showTaskbar, forKey: Pref.showTaskbar)
        showTaskbar ? taskbar.show() : taskbar.hide()
    }

    @objc private func toggleCmdTab() {
        defaults.set(!windowsCmdTab, forKey: Pref.windowsCmdTab)
        hook.switcherEnabled = windowsCmdTab
        NativeSwitcher.setEnabled(!(hook.isRunning && windowsCmdTab))
    }

    @objc private func toggleDock() {
        DockSettings.setHidden(!DockSettings.isHidden)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.taskbar.layout() }
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change the login item"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func openAccessibilitySettings() {
        _ = AX.promptForTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

/// Hides the macOS Dock by turning on auto-hide with a very long reveal delay.
/// Turning it off restores normal (always visible) behaviour.
enum DockSettings {
    static var isHidden: Bool {
        let autohide = CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool ?? false
        let delay = CFPreferencesCopyAppValue("autohide-delay" as CFString, "com.apple.dock" as CFString) as? Double ?? 0
        return autohide && delay >= 100
    }

    static func setHidden(_ hidden: Bool) {
        if hidden {
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "true"])
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
        } else {
            run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "false"])
            run("/usr/bin/defaults", ["delete", "com.apple.dock", "autohide-delay"])
        }
        run("/usr/bin/killall", ["Dock"])
    }

    private static func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}
