import AppKit
import ApplicationServices
import SwiftUI

// MARK: - Accessibility (AX) helpers

/// Private but widely used function that maps an AX window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
@discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: inout CGWindowID) -> AXError

enum AX {
    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    @discardableResult
    static func set(_ el: AXUIElement, _ name: String, _ value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(el, name as CFString, value)
    }

    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(el, &id) == .success && id != 0 ? id : nil
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt asking for Accessibility permission (only if not yet granted).
    static func promptForTrust() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}

// MARK: - Native Cmd+Tab switcher toggle (private SkyLight API)

/// Disables / re-enables the system Cmd+Tab and Cmd+Shift+Tab hotkeys so our switcher can own them.
/// Uses a private API looked up at runtime; if it is missing, calls are silently ignored.
enum NativeSwitcher {
    private typealias SetFn = @convention(c) (Int32, Bool) -> Int32
    private static let fn: SetFn? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let sym = dlsym(handle, "CGSSetSymbolicHotKeyEnabled") else { return nil }
        return unsafeBitCast(sym, to: SetFn.self)
    }()

    static var isAvailable: Bool { fn != nil }

    /// Symbolic hotkey IDs: 1 = Cmd+Tab, 2 = Cmd+Shift+Tab.
    static func setEnabled(_ enabled: Bool) {
        guard let fn else { return }
        _ = fn(1, enabled)
        _ = fn(2, enabled)
    }
}

// MARK: - Shared UI state

final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var startOpen = false
    @Published var focusToken = 0
}

// MARK: - Panels

final class FloatingPanel: NSPanel {
    private let allowKey: Bool
    var onEscape: (() -> Void)?

    init(canBecomeKey: Bool, level: NSWindow.Level, overFullScreen: Bool) {
        allowKey = canBecomeKey
        let style: NSWindow.StyleMask = canBecomeKey ? [.borderless] : [.borderless, .nonactivatingPanel]
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: style, backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if overFullScreen { behavior.insert(.fullScreenAuxiliary) }
        collectionBehavior = behavior
    }

    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Hosting view that reacts to the first click even when its window is not key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Wraps a SwiftUI view in a dark, translucent background with optional rounded corners.
func makeDarkContainer<V: View>(_ root: V, cornerRadius: CGFloat) -> NSView {
    let fx = NSVisualEffectView()
    fx.material = .hudWindow
    fx.blendingMode = .behindWindow
    fx.state = .active
    fx.appearance = NSAppearance(named: .darkAqua)
    if cornerRadius > 0 { fx.maskImage = roundedMask(cornerRadius) }
    let host = FirstMouseHostingView(rootView: root)
    host.sizingOptions = []   // we size the window ourselves; don't let SwiftUI shrink it to fit content
    host.translatesAutoresizingMaskIntoConstraints = false
    fx.addSubview(host)
    NSLayoutConstraint.activate([
        host.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
        host.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
        host.topAnchor.constraint(equalTo: fx.topAnchor),
        host.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
    ])
    return fx
}

private func roundedMask(_ r: CGFloat) -> NSImage {
    let size = NSSize(width: r * 2 + 1, height: r * 2 + 1)
    let image = NSImage(size: size, flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        return true
    }
    image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
    image.resizingMode = .stretch
    return image
}

/// The screen that holds the menu bar.
var primaryScreen: NSScreen? { NSScreen.screens.first }

let accentBlue = Color(red: 0.38, green: 0.68, blue: 1.0)
