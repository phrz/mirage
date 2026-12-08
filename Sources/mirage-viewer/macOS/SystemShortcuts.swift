import AppKit
import Combine

@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetGlobalHotKeyOperatingMode") private func CGSSetGlobalHotKeyOperatingMode(_ connection: Int32, _ mode: Int32) -> Int32

/// This Mac's own system shortcuts (⌘Space for Spotlight, ⌘Tab, Mission Control's keys…) paused while the viewer window
/// is the key window and Send Keyboard Shortcuts to Mac is on: they reach the remote Mac as keys instead. Spotlight's
/// ⌘Space never reached the viewer (phrz, 2026-12-08). The window server's global hot-key mode (what Moonlight and
/// Screen Sharing-style apps use), no permission needed; it is this connection's, so a crash or quit gives the
/// shortcuts back by itself. Unified mode's remote windows live among this Mac's own: its shortcuts stay this Mac's there.
@MainActor
final class SystemShortcuts {
    private let controls: ViewerControls
    private let window: () -> NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var sub: AnyCancellable?
    private var paused = false

    init(controls: ViewerControls, window: @escaping () -> NSWindow?) {
        self.controls = controls; self.window = window
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
        }
        sub = controls.$captureShortcuts.sink { [weak self] _ in DispatchQueue.main.async { self?.update() } }
        update()
    }

    func update() {
        let w = window()
        let on = controls.captureShortcuts && controls.model.map({ !$0.observeOnly }) == true && NSApp.isActive && w != nil && NSApp.keyWindow === w
        guard on != paused else { return }
        paused = on
        _ = CGSSetGlobalHotKeyOperatingMode(CGSMainConnectionID(), on ? 1 : 0)
    }

    /// Gives the shortcuts back (the session ended).
    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver); observers = []; sub = nil
        if paused { paused = false; _ = CGSSetGlobalHotKeyOperatingMode(CGSMainConnectionID(), 0) }
    }
}
