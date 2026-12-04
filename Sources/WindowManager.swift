import AppKit
import ApplicationServices
import Combine

/// One slot on the taskbar / in the switcher: either a single window, or an app that has no windows.
struct TaskItem: Identifiable, Equatable {
    let id: String              // "w<windowID>" or "a<pid>"
    let pid: pid_t
    let windowID: CGWindowID?
    let title: String
    let appName: String
    let isMinimized: Bool
    let appHidden: Bool
    let element: AXUIElement?

    var isWindow: Bool { windowID != nil }
    var displayTitle: String { title.isEmpty ? appName : title }

    static func == (l: TaskItem, r: TaskItem) -> Bool {
        l.id == r.id && l.title == r.title && l.isMinimized == r.isMinimized
            && l.appHidden == r.appHidden && l.appName == r.appName
    }
}

struct AppSnapshot {
    let pid: pid_t
    let name: String
    let hidden: Bool
}

final class WindowManager: ObservableObject {
    static let shared = WindowManager()

    /// Taskbar order: apps in the order first seen, each app's windows in the order first seen.
    @Published private(set) var items: [TaskItem] = []
    @Published private(set) var focusedID: String?

    private let queue = DispatchQueue(label: "slotbar.ax", qos: .userInitiated)
    private var appOrder: [pid_t: Int] = [:]
    private var itemOrder: [String: Int] = [:]
    private var counter = 0
    private var mru: [String] = []
    private var refreshInFlight = false
    private var refreshQueued = false
    private var timer: Timer?
    private var iconCache: [pid_t: NSImage] = [:]

    func start() {
        // Global AX timeout so a frozen app can't stall us for long.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)

        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for name in names {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func icon(for pid: pid_t) -> NSImage {
        if let cached = iconCache[pid] { return cached }
        let image = NSRunningApplication(processIdentifier: pid)?.icon
            ?? NSWorkspace.shared.icon(for: .application)
        iconCache[pid] = image
        return image
    }

    // MARK: Refresh

    static func currentApps() -> [AppSnapshot] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .map { AppSnapshot(pid: $0.processIdentifier, name: $0.localizedName ?? "App", hidden: $0.isHidden) }
    }

    func refresh() {
        if refreshInFlight { refreshQueued = true; return }
        refreshInFlight = true
        let apps = Self.currentApps()
        let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        queue.async { [weak self] in
            let (found, focused) = Self.scan(apps, frontPid: frontPid)
            DispatchQueue.main.async {
                guard let self else { return }
                self.apply(found, focused: focused, livePids: Set(apps.map(\.pid)))
                self.refreshInFlight = false
                if self.refreshQueued { self.refreshQueued = false; self.refresh() }
            }
        }
    }

    /// Reads windows via the Accessibility API. Safe to call off the main thread.
    static func scan(_ apps: [AppSnapshot], frontPid: pid_t?) -> ([TaskItem], String?) {
        var found: [TaskItem] = []
        var focused: String?
        for app in apps {
            let appEl = AXUIElementCreateApplication(app.pid)
            let windows: [AXUIElement] = AX.attr(appEl, kAXWindowsAttribute) ?? []
            var hasWindow = false
            for w in windows {
                guard (AX.attr(w, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole,
                      let wid = AX.windowID(w) else { continue }
                hasWindow = true
                found.append(TaskItem(
                    id: "w\(wid)", pid: app.pid, windowID: wid,
                    title: AX.attr(w, kAXTitleAttribute) ?? "",
                    appName: app.name,
                    isMinimized: AX.attr(w, kAXMinimizedAttribute) ?? false,
                    appHidden: app.hidden, element: w))
            }
            if !hasWindow {
                found.append(TaskItem(id: "a\(app.pid)", pid: app.pid, windowID: nil, title: "",
                                      appName: app.name, isMinimized: false, appHidden: app.hidden, element: nil))
            }
            if app.pid == frontPid {
                if let fw: AXUIElement = AX.attr(appEl, kAXFocusedWindowAttribute),
                   let wid = AX.windowID(fw), found.contains(where: { $0.id == "w\(wid)" }) {
                    focused = "w\(wid)"
                } else if !hasWindow {
                    focused = "a\(app.pid)"
                }
            }
        }
        return (found, focused)
    }

    private func apply(_ found: [TaskItem], focused: String?, livePids: Set<pid_t>) {
        // Forget apps that quit, so a relaunch goes to the end like on Windows.
        appOrder = appOrder.filter { livePids.contains($0.key) }

        for item in found {
            if appOrder[item.pid] == nil { counter += 1; appOrder[item.pid] = counter }
            if itemOrder[item.id] == nil { counter += 1; itemOrder[item.id] = counter }
        }
        let sorted = found.sorted { a, b in
            let pa = appOrder[a.pid] ?? 0, pb = appOrder[b.pid] ?? 0
            if pa != pb { return pa < pb }
            // Windowless app placeholder sorts before its (future) windows.
            return (itemOrder[a.id] ?? 0) < (itemOrder[b.id] ?? 0)
        }
        if sorted != items { items = sorted }
        if focused != focusedID {
            focusedID = focused
            if let focused { touchMRU(focused) }
        }
        let liveIDs = Set(found.map(\.id))
        mru.removeAll { !liveIDs.contains($0) && !$0.hasPrefix("w") }
    }

    private func touchMRU(_ id: String) {
        mru.removeAll { $0 == id }
        mru.insert(id, at: 0)
        if mru.count > 500 { mru.removeLast(mru.count - 500) }
    }

    /// Most-recently-used order for the Cmd+Tab switcher: visible windows front-to-back,
    /// then minimized/hidden windows and windowless apps by last use.
    func switcherOrder() -> [TaskItem] {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]]) ?? []
        var z: [String: Int] = [:]
        for (i, info) in list.enumerated() where (info[kCGWindowLayer as String] as? Int) == 0 {
            if let n = info[kCGWindowNumber as String] as? Int { z["w\(n)"] = i }
        }
        var mruIndex: [String: Int] = [:]
        for (i, id) in mru.enumerated() where mruIndex[id] == nil { mruIndex[id] = i }

        func key(_ item: TaskItem) -> Int {
            if let f = focusedID, item.id == f { return -1 }
            if !item.isMinimized && !item.appHidden, let zi = z[item.id] { return zi }
            return 100_000 + (mruIndex[item.id] ?? 50_000)
        }
        return items.enumerated()
            .sorted { (key($0.element), $0.offset) < (key($1.element), $1.offset) }
            .map(\.element)
    }

    // MARK: Actions

    func activate(_ item: TaskItem) {
        guard let app = NSRunningApplication(processIdentifier: item.pid) else { return }
        if app.isHidden { app.unhide() }
        if let w = item.element {
            if item.isMinimized { AX.set(w, kAXMinimizedAttribute, kCFBooleanFalse) }
            let appEl = AXUIElementCreateApplication(item.pid)
            let result = AX.set(appEl, kAXFrontmostAttribute, kCFBooleanTrue)
            AX.set(w, kAXMainAttribute, kCFBooleanTrue)
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            if result != .success { app.activate() }
        } else if let url = app.bundleURL {
            // Same as clicking a Dock icon: activates the app and asks it to reopen a window.
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            app.activate()
        }
        focusedID = item.id
        touchMRU(item.id)
        refreshSoon()
    }

    func minimize(_ item: TaskItem) {
        guard let w = item.element else { return }
        AX.set(w, kAXMinimizedAttribute, kCFBooleanTrue)
        refreshSoon()
    }

    func close(_ item: TaskItem) {
        guard let w = item.element else { return }
        if let button: AXUIElement = AX.attr(w, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
        refreshSoon()
    }

    func quit(_ item: TaskItem) {
        NSRunningApplication(processIdentifier: item.pid)?.terminate()
        refreshSoon()
    }

    /// Windows-style click: clicking the focused window minimizes it, otherwise brings it forward.
    func taskbarClick(_ item: TaskItem) {
        if item.isWindow && item.id == focusedID && !item.isMinimized && !item.appHidden {
            minimize(item)
        } else {
            activate(item)
        }
    }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.refresh() }
    }
}
