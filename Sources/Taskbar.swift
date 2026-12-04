import AppKit
import SwiftUI

final class TaskbarController {
    static let height: CGFloat = 44
    let panel: FloatingPanel

    init(wm: WindowManager, ui: UIState, onStart: @escaping () -> Void) {
        let dockLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        panel = FloatingPanel(canBecomeKey: false, level: dockLevel, overFullScreen: false)
        panel.hasShadow = false
        panel.contentView = makeDarkContainer(TaskbarView(wm: wm, ui: ui, onStart: onStart), cornerRadius: 0)
        layout()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.layout() }
    }

    var isVisible: Bool { panel.isVisible }

    func layout() {
        guard let screen = primaryScreen else { return }
        // If the macOS Dock is visible at the bottom, sit just above it; otherwise use the screen edge.
        let dockAtBottom = screen.visibleFrame.minY - screen.frame.minY > 10
        let y = dockAtBottom ? screen.visibleFrame.minY : screen.frame.minY
        panel.setFrame(NSRect(x: screen.frame.minX, y: y, width: screen.frame.width, height: Self.height),
                       display: true)
    }

    func show() { layout(); panel.orderFrontRegardless() }
    func hide() { panel.orderOut(nil) }
}

struct TaskbarView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var ui: UIState
    let onStart: () -> Void

    private let startWidth: CGFloat = 48
    private let iconOnlyWidth: CGFloat = 44

    var body: some View {
        GeometryReader { geo in
            let windows = wm.items.filter(\.isWindow).count
            let iconOnly = wm.items.count - windows
            let available = geo.size.width - startWidth - 12 - CGFloat(iconOnly) * (iconOnlyWidth + 2)
            let slot = max(iconOnlyWidth, min(200, available / CGFloat(max(windows, 1)) - 2))

            HStack(spacing: 2) {
                StartButton(isOpen: ui.startOpen, action: onStart)
                    .frame(width: startWidth)
                ForEach(wm.items) { item in
                    TaskButton(item: item,
                               focused: wm.focusedID == item.id,
                               width: item.isWindow ? slot : iconOnlyWidth,
                               wm: wm)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

struct StartButton: View {
    let isOpen: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Image(systemName: "square.grid.2x2.fill")
            .font(.system(size: 17, weight: .medium))
            .foregroundColor(isOpen || hover ? accentBlue : .white)
            .frame(width: 48, height: 40)
            .background(Color.white.opacity(isOpen ? 0.18 : (hover ? 0.1 : 0)))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: action)
            .help("Start")
            .accessibilityElement()
            .accessibilityLabel("Start menu")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

struct TaskButton: View {
    let item: TaskItem
    let focused: Bool
    let width: CGFloat
    let wm: WindowManager
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: wm.icon(for: item.pid))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
                .opacity(item.isMinimized || item.appHidden ? 0.65 : 1)
            if item.isWindow && width > 70 {
                Text(item.displayTitle)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundColor(.white.opacity(item.isMinimized || item.appHidden ? 0.6 : 0.95))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, item.isWindow && width > 70 ? 9 : 0)
        .frame(width: width, height: 40)
        .background(Color.white.opacity(focused ? 0.2 : (hover ? 0.1 : 0)))
        .overlay(alignment: .bottom) {
            if item.isWindow {
                Rectangle()
                    .fill(accentBlue.opacity(focused ? 1 : 0.75))
                    .frame(height: 2)
                    .padding(.horizontal, focused || hover ? 0 : 6)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { wm.taskbarClick(item) }
        .contextMenu {
            if item.isWindow {
                if item.isMinimized {
                    Button("Restore") { wm.activate(item) }
                } else {
                    Button("Minimize") { wm.minimize(item) }
                }
                Button("Close Window") { wm.close(item) }
                Divider()
            }
            Button("Quit \(item.appName)") { wm.quit(item) }
        }
        .help(item.isWindow ? "\(item.appName) — \(item.displayTitle)" : item.appName)
        .accessibilityElement()
        .accessibilityLabel(item.isWindow ? "\(item.appName), \(item.displayTitle)" : item.appName)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { wm.taskbarClick(item) }
    }
}
