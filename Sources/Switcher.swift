import AppKit
import SwiftUI

final class SwitcherModel: ObservableObject {
    @Published var items: [TaskItem] = []
    @Published var selected = 0
    @Published var columns = 1
}

/// Windows-style window switcher: every window is its own entry, ordered by most recent use.
final class SwitcherController {
    static let tileW: CGFloat = 150
    static let tileH: CGFloat = 124
    static let gap: CGFloat = 8
    static let pad: CGFloat = 14

    let model = SwitcherModel()
    private let wm: WindowManager
    private let panel: FloatingPanel
    private var showWork: DispatchWorkItem?
    private(set) var isActive = false

    init(wm: WindowManager) {
        self.wm = wm
        panel = FloatingPanel(canBecomeKey: false, level: .popUpMenu, overFullScreen: true)
        let view = SwitcherView(model: model, wm: wm) { [weak self] index in
            self?.model.selected = index
            self?.commit()
        }
        panel.contentView = makeDarkContainer(view, cornerRadius: 10)
    }

    var columns: Int { model.columns }

    func begin(backwards: Bool) {
        let list = wm.switcherOrder()
        guard !list.isEmpty else { return }
        isActive = true
        model.items = list
        if backwards {
            model.selected = list.count - 1
        } else {
            model.selected = (list.first?.id == wm.focusedID && list.count > 1) ? 1 : 0
        }
        layoutPanel()
        // Like Windows, a quick tap switches without flashing the overlay.
        showWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive else { return }
            self.panel.orderFrontRegardless()
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        wm.refresh()
    }

    func step(_ delta: Int) {
        let n = model.items.count
        guard n > 0 else { return }
        model.selected = ((model.selected + delta) % n + n) % n
    }

    func commit() {
        guard isActive else { return }
        let item = model.items.indices.contains(model.selected) ? model.items[model.selected] : nil
        end()
        if let item { wm.activate(item) }
    }

    func cancel() { end() }

    func closeSelected() {
        guard model.items.indices.contains(model.selected) else { return }
        let item = model.items[model.selected]
        guard item.isWindow else { return }
        wm.close(item)
        model.items.remove(at: model.selected)
        afterRemoval()
    }

    func quitSelected() {
        guard model.items.indices.contains(model.selected) else { return }
        let item = model.items[model.selected]
        wm.quit(item)
        model.items.removeAll { $0.pid == item.pid }
        afterRemoval()
    }

    private func afterRemoval() {
        if model.items.isEmpty { end(); return }
        model.selected = min(model.selected, model.items.count - 1)
        layoutPanel()
    }

    private func end() {
        isActive = false
        showWork?.cancel()
        panel.orderOut(nil)
    }

    private func layoutPanel() {
        guard let screen = NSScreen.main ?? primaryScreen else { return }
        let count = model.items.count
        let area = screen.visibleFrame
        let maxCols = max(1, Int((area.width * 0.85 - Self.pad * 2 + Self.gap) / (Self.tileW + Self.gap)))
        let cols = max(1, min(count, maxCols))
        let rows = Int(ceil(Double(count) / Double(cols)))
        let maxRows = max(1, Int((area.height * 0.75 - Self.pad * 2 + Self.gap) / (Self.tileH + Self.gap)))
        let visibleRows = min(rows, maxRows)
        model.columns = cols
        let w = CGFloat(cols) * (Self.tileW + Self.gap) - Self.gap + Self.pad * 2
        let h = CGFloat(visibleRows) * (Self.tileH + Self.gap) - Self.gap + Self.pad * 2
        panel.setFrame(NSRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h), display: true)
    }
}

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel
    let wm: WindowManager
    let onPick: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(SwitcherController.tileW),
                                                             spacing: SwitcherController.gap),
                                         count: model.columns),
                          spacing: SwitcherController.gap) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        tile(item, selected: index == model.selected)
                            .id(item.id)
                            .onTapGesture { onPick(index) }
                    }
                }
                .padding(SwitcherController.pad)
            }
            .onChange(of: model.selected) { _, newValue in
                if model.items.indices.contains(newValue) { proxy.scrollTo(model.items[newValue].id) }
            }
        }
    }

    private func tile(_ item: TaskItem, selected: Bool) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: wm.icon(for: item.pid))
                .resizable()
                .interpolation(.high)
                .frame(width: 56, height: 56)
                .opacity(item.isMinimized || item.appHidden ? 0.7 : 1)
            Text(item.displayTitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(item.isMinimized ? "\(item.appName) · minimized" : item.appName)
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.6))
                .lineLimit(1)
        }
        .padding(8)
        .frame(width: SwitcherController.tileW, height: SwitcherController.tileH, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(selected ? 0.16 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(selected ? Color.white.opacity(0.9) : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Keyboard hook

/// Intercepts Cmd+Tab (and Ctrl+Esc for the Start menu) with a CGEventTap.
/// Requires Accessibility permission.
final class KeyboardHook {
    private enum Key {
        static let tab: Int64 = 48, escape: Int64 = 53, returnKey: Int64 = 36, enter: Int64 = 76
        static let left: Int64 = 123, right: Int64 = 124, down: Int64 = 125, up: Int64 = 126
        static let q: Int64 = 12, w: Int64 = 13
    }

    private let switcher: SwitcherController
    private let onStartHotkey: () -> Void
    private var tap: CFMachPort?
    var switcherEnabled = true

    init(switcher: SwitcherController, onStartHotkey: @escaping () -> Void) {
        self.switcher = switcher
        self.onStartHotkey = onStartHotkey
    }

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: keyboardTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let cmd = flags.contains(.maskCommand)
        let shift = flags.contains(.maskShift)
        let ctrl = flags.contains(.maskControl)
        let alt = flags.contains(.maskAlternate)

        switch type {
        case .keyDown:
            if switcherEnabled && key == Key.tab && cmd && !ctrl && !alt {
                if switcher.isActive { switcher.step(shift ? -1 : 1) } else { switcher.begin(backwards: shift) }
                return nil
            }
            if switcher.isActive {
                switch key {
                case Key.escape: switcher.cancel()
                case Key.left: switcher.step(-1)
                case Key.right: switcher.step(1)
                case Key.up: switcher.step(-switcher.columns)
                case Key.down: switcher.step(switcher.columns)
                case Key.returnKey, Key.enter: switcher.commit()
                case Key.w: switcher.closeSelected()
                case Key.q: switcher.quitSelected()
                default: break
                }
                return nil
            }
            if key == Key.escape && ctrl && !cmd && !alt && !shift {
                onStartHotkey()
                return nil
            }
        case .keyUp:
            if switcher.isActive { return nil }
        case .flagsChanged:
            if switcher.isActive && !cmd { switcher.commit() }
        default:
            break
        }
        return pass
    }
}

private func keyboardTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyboardHook>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}
