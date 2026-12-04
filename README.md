# Slotbar

A lightweight macOS menu bar app that adds a Windows 10–style taskbar, a per-window ⌘Tab switcher, and an alphabetical Start menu.

## Features

- **Taskbar** across the bottom of the main display. Every window has its own slot (windows of the same app sit next to each other). Click a window to bring it forward; click the focused window to minimize it. Right-click for Minimize/Restore, Close Window and Quit. Apps that are running with no windows appear as icon-only slots.
- **⌘Tab / ⌘⇧Tab** shows every window, most recently used first. Hold ⌘ and press Tab to move, release ⌘ to switch. While it is open: arrow keys move, Esc cancels, Return picks, W closes the selected window, Q quits its app. A quick tap switches straight to the previous window without showing the overlay.
- **Start menu** (Start button, ⌃Esc, or the menu bar icon): every app in `/Applications`, `/System/Applications`, `~/Applications` and Finder, grouped A–Z. Type to search, ↑/↓ to select, Return to launch, Esc to close.
- **Menu bar icon**: toggle the taskbar, the Windows-style ⌘Tab, hiding the macOS Dock, and launch at login.

## Build and run

Requires macOS 14 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh
open build/Slotbar.app
```

On first launch, macOS asks for **Accessibility** permission (System Settings → Privacy & Security → Accessibility). Slotbar needs it to list, focus and minimize other apps' windows and to intercept ⌘Tab. Until it is granted, the taskbar stays empty and the native ⌘Tab is left alone.

To install it, copy `build/Slotbar.app` into `/Applications` before you turn on "Launch at Login".

**Rebuilding resets the permission.** The build is signed ad hoc (no certificate), so macOS treats each rebuild as a new app. After a rebuild, remove Slotbar from the Accessibility list and add it again. To avoid that, sign with a stable certificate: `SIGN_ID="Your Certificate" ./build.sh`.

## Known limitations

- **It does not change the real Dock.** macOS does not allow it. Slotbar draws its own taskbar. Use "Hide macOS Dock" in the menu (auto-hide with a 1000-second delay; turning it off restores the Dock) so the two do not overlap.
- **Windows can sit under the taskbar.** macOS has no API to reserve screen space, so zoomed windows extend behind the bottom 44 px.
- **Current Space only.** The Accessibility API only reports windows on the current desktop (Space), plus minimized ones. Full-screen apps are separate Spaces.
- **Main display only** for the taskbar.
- **No window thumbnails** in the switcher. Thumbnails would need the Screen Recording permission.
- **Private APIs.** Two undocumented macOS functions are used: `_AXUIElementGetWindow` (window IDs) and `CGSSetSymbolicHotKeyEnabled` (turning off the native ⌘Tab). A macOS update could break them, and they rule out the Mac App Store. Slotbar turns the native ⌘Tab back on when it quits or crashes. If it is force-killed (`kill -9`), log out and back in to restore it.

## Privacy

Slotbar reads window titles and app names only to display them. It stores nothing except its own on/off settings, and it makes no network connections.

## License

MIT. See [LICENSE](LICENSE).

Slotbar is an independent project and is not affiliated with or endorsed by Microsoft or Apple. "Windows" is a trademark of Microsoft Corporation, and "macOS" is a trademark of Apple Inc.
