import AppKit
import SwiftUI

struct AppEntry: Identifiable, Hashable {
    let id: String      // bundle path
    let name: String
    let url: URL
}

struct AppSection: Identifiable {
    let id: String      // "#" or "A"…"Z"
    var apps: [AppEntry]
}

final class AppCatalog: ObservableObject {
    @Published private(set) var apps: [AppEntry] = []

    func reload() {
        DispatchQueue.global(qos: .userInitiated).async {
            let list = Self.scan()
            DispatchQueue.main.async { if list != self.apps { self.apps = list } }
        }
    }

    static func scan() -> [AppEntry] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var seen = Set<String>()
        var out: [AppEntry] = []

        func add(_ path: String) {
            let resolved = (path as NSString).resolvingSymlinksInPath
            guard fm.fileExists(atPath: resolved), seen.insert(resolved).inserted else { return }
            var name = fm.displayName(atPath: path)
            if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
            out.append(AppEntry(id: resolved, name: name, url: URL(fileURLWithPath: path)))
        }

        func scanDir(_ path: String, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: path) else { return }
            for n in names where !n.hasPrefix(".") {
                let full = (path as NSString).appendingPathComponent(n)
                if n.hasSuffix(".app") {
                    add(full)
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                        scanDir(full, depth: depth - 1)
                    }
                }
            }
        }

        for root in ["/Applications", "/System/Applications", "\(home)/Applications"] {
            scanDir(root, depth: 2)
        }
        add("/System/Library/CoreServices/Finder.app")
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func sections(_ apps: [AppEntry]) -> [AppSection] {
        var groups: [String: [AppEntry]] = [:]
        for app in apps {
            let first = app.name.first.map(String.init)?
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .uppercased() ?? "#"
            let letter = (first.count == 1 && ("A"..."Z").contains(first)) ? first : "#"
            groups[letter, default: []].append(app)
        }
        return groups.keys.sorted { a, b in
            if a == "#" { return b != "#" }
            if b == "#" { return false }
            return a < b
        }.map { AppSection(id: $0, apps: groups[$0]!) }
    }
}

enum IconCache {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ path: String) -> NSImage {
        if let image = cache[path] { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}

final class StartMenuController: NSObject, NSWindowDelegate {
    let catalog = AppCatalog()
    private let ui: UIState
    private let panel: FloatingPanel
    private var lastClose = Date.distantPast

    init(ui: UIState) {
        self.ui = ui
        panel = FloatingPanel(canBecomeKey: true, level: .popUpMenu, overFullScreen: true)
        super.init()
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.close() }
        let view = StartMenuView(catalog: catalog, ui: ui) { [weak self] app in self?.launch(app) }
        panel.contentView = makeDarkContainer(view, cornerRadius: 8)
        catalog.reload()
    }

    var isOpen: Bool { panel.isVisible }

    /// `anchor` is the taskbar frame (or nil to use the bottom-left of the screen).
    func toggle(anchor: NSRect?) {
        if panel.isVisible { close(); return }
        // The click that closed the menu (by taking focus away) must not immediately reopen it.
        guard Date().timeIntervalSince(lastClose) > 0.3 else { return }
        open(anchor: anchor)
    }

    func open(anchor: NSRect?) {
        guard let screen = primaryScreen else { return }
        catalog.reload()
        let width: CGFloat = 360
        let baseY = anchor?.maxY ?? screen.visibleFrame.minY
        let height = min(620, screen.visibleFrame.maxY - baseY - 8)
        let x = (anchor?.minX ?? screen.visibleFrame.minX) + 4
        panel.setFrame(NSRect(x: x, y: baseY + 4, width: width, height: height), display: true)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        ui.startOpen = true
        ui.focusToken += 1
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        lastClose = Date()
        ui.startOpen = false
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func launch(_ app: AppEntry) {
        close()
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct StartMenuView: View {
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var ui: UIState
    let onLaunch: (AppEntry) -> Void

    @State private var query = ""
    @State private var selected = 0
    @State private var keyboardUsed = false
    @FocusState private var searchFocused: Bool

    private var sections: [AppSection] {
        if query.isEmpty { return AppCatalog.sections(catalog.apps) }
        let matches = catalog.apps.filter { $0.name.localizedStandardContains(query) }
        let q = query.lowercased()
        let ranked = matches.filter { $0.name.lowercased().hasPrefix(q) }
            + matches.filter { !$0.name.lowercased().hasPrefix(q) }
        return ranked.isEmpty ? [] : [AppSection(id: "Results", apps: ranked)]
    }

    var body: some View {
        let sections = self.sections
        let flat = sections.flatMap(\.apps)
        let highlight = (keyboardUsed || !query.isEmpty) && flat.indices.contains(selected) ? flat[selected].id : nil

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.6))
                TextField("Search apps", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                    .focused($searchFocused)
                    .onSubmit { if flat.indices.contains(selected) { onLaunch(flat[selected]) } }
                    .onKeyPress(.downArrow) { move(1, count: flat.count); return .handled }
                    .onKeyPress(.upArrow) { move(-1, count: flat.count); return .handled }
            }
            .padding(12)
            .background(Color.white.opacity(0.07))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections) { section in
                            Section(header: sectionHeader(section.id)) {
                                ForEach(section.apps) { app in
                                    AppRow(app: app, selected: app.id == highlight)
                                        .id(app.id)
                                        .onTapGesture { onLaunch(app) }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .onChange(of: selected) { _, newValue in
                    if flat.indices.contains(newValue) { proxy.scrollTo(flat[newValue].id) }
                }
                .onChange(of: ui.focusToken) { _, _ in
                    if let first = flat.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }

            if flat.isEmpty {
                Text(catalog.apps.isEmpty ? "Loading…" : "No apps match “\(query)”")
                    .foregroundColor(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 20)
            }
        }
        .onChange(of: query) { _, _ in selected = 0 }
        .onChange(of: ui.focusToken) { _, _ in
            query = ""
            selected = 0
            keyboardUsed = false
            searchFocused = true
        }
        .onAppear { searchFocused = true }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        if !keyboardUsed && query.isEmpty { keyboardUsed = true; selected = 0; return }
        keyboardUsed = true
        selected = min(max(selected + delta, 0), count - 1)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(accentBlue)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.13).opacity(0.97))
    }
}

struct AppRow: View {
    let app: AppEntry
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.icon(app.url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
            Text(app.name)
                .font(.system(size: 13))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color.white.opacity(selected ? 0.2 : (hover ? 0.1 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
