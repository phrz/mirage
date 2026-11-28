import Foundation
import AppKit
import ApplicationServices
import MirageCore

/// Native chrome on the host side (DESIGN §3.8): an app's menus read through Accessibility (the menu bar's titles,
/// then one menu's items at a time, on request), menu items pressed with AXPress, the Dock's apps in its order as a list
/// (on change), their icons as 128-px PNGs, and app activation for the remote dock. Accessibility calls are IPC to
/// the app and may block for a while on a busy one, so everything runs on one serial queue of its own.
final class NativeChrome {
    private let queue = DispatchQueue(label: "mirage.host.chrome", qos: .userInitiated)
    private let log: (String) -> Void
    private let send: (ControlMessage) -> Void
    private var observers: [NSObjectProtocol] = []
    private var lastApps: [ControlMessage.AppInfo] = []
    private var appsWork: DispatchWorkItem?
    private(set) var menuRequests = 0, menuPresses = 0, menuFailures = 0
    /// Input-sink mode (loopback measurements): menus are read, presses and activations are recorded, never performed.
    var sink: ((ControlMessage) -> Void)?

    /// Global points → display-layer pixels (nil when off the streamed display).
    var toPixels: ((CGRect) -> PixelRect?)?
    private var lastStatus: [ControlMessage.StatusItem] = []
    private var statusTimer: DispatchSourceTimer?

    init(log: @escaping (String) -> Void, send: @escaping (ControlMessage) -> Void) {
        self.log = log; self.send = send
    }

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.scheduleApps(); self?.queue.asyncAfter(deadline: .now() + 1) { self?.publishStatusItems() } })
        }
        scheduleApps(force: true)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 3)
        // The Dock too: an app kept in it or taken out sends no notification.
        t.setEventHandler { [weak self] in self?.publishStatusItems(); self?.publishApps(force: false) }
        t.resume(); statusTimer = t
    }
    func stop() {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        statusTimer?.cancel(); statusTimer = nil
    }
    /// A resumed connection: everything again.
    func resend() { queue.async { self.lastApps = []; self.lastStatus = [] }; scheduleApps(force: true) }

    // MARK: Status items

    /// Every app's menu extras (macOS 26+ draws them all in the one menu-bar window, so Accessibility is where their
    /// rects and owners are), every 3 s and on app changes, sent when they change.
    private func publishStatusItems() {
        guard let toPixels else { return }
        var items: [ControlMessage.StatusItem] = []
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            let e = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 0.25)
            guard let bar: AXUIElement = attribute(e, "AXExtrasMenuBar") else { continue }
            for item in children(bar) {
                var posRef: CFTypeRef?, sizeRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &posRef) == .success,
                      AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &sizeRef) == .success else { continue }
                var pos = CGPoint.zero, size = CGSize.zero
                guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos), AXValueGetValue(sizeRef as! AXValue, .cgSize, &size), size.width > 1,
                      let px = toPixels(CGRect(origin: pos, size: size)) else { continue }
                let title = string(item, kAXTitleAttribute).flatMap { $0.isEmpty ? nil : $0 } ?? string(item, kAXDescriptionAttribute) ?? ""
                items.append(.init(pid: app.processIdentifier, app: app.localizedName ?? "?", bundleID: app.bundleIdentifier ?? "", frame: px, title: title))
            }
        }
        items.sort { $0.frame.x < $1.frame.x }
        guard items != lastStatus else { return }
        lastStatus = items
        send(.statusItems(.init(items: items)))
    }

    // MARK: Apps

    private func scheduleApps(force: Bool = false) {
        appsWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.publishApps(force: force) }
        appsWork = w
        queue.asyncAfter(deadline: .now() + .milliseconds(force ? 0 : 150), execute: w)
    }
    private func publishApps(force: Bool) {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        let apps = dockItems(running) ?? running.map {
            ControlMessage.AppInfo(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier ?? "pid.\($0.processIdentifier)", name: $0.localizedName ?? "?", active: $0.isActive, hidden: $0.isHidden)
        }
        guard force || apps != lastApps else { return }
        lastApps = apps
        send(.apps(.init(apps: apps)))
    }

    /// The host's Dock as it shows: its apps in order (kept ones that are not open too), the divider before the recent
    /// ones, read from the Dock's Accessibility list. Folders, the Trash and minimized windows are left out. Nil when the
    /// Dock cannot be read (no Accessibility), and the running apps are sent instead.
    private func dockItems(_ running: [NSRunningApplication]) -> [ControlMessage.AppInfo]? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        guard let list = children(root).first(where: { string($0, kAXRoleAttribute) == "AXList" }) else { return nil }
        var out: [ControlMessage.AppInfo] = []
        var listed = Set<Int32>()
        for item in children(list) {
            switch string(item, kAXSubroleAttribute) {
            case "AXSeparatorDockItem":
                if !out.isEmpty, out.last?.divider != true { out.append(.init(pid: 0, bundleID: "", name: "", active: false, hidden: false, divider: true)) }
            case "AXApplicationDockItem":
                var urlRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlRef) == .success, let url = urlRef as? URL else { continue }
                let title = string(item, kAXTitleAttribute) ?? url.deletingPathExtension().lastPathComponent
                let bundle = Bundle(url: url)?.bundleIdentifier
                let app = running.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL } ?? bundle.flatMap { b in running.first { $0.bundleIdentifier == b } }
                if let app {
                    listed.insert(app.processIdentifier)
                    out.append(.init(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? bundle ?? "pid.\(app.processIdentifier)", name: app.localizedName ?? title,
                                     active: app.isActive, hidden: app.isHidden, running: true, path: url.path))
                } else {
                    out.append(.init(pid: 0, bundleID: bundle ?? url.path, name: title, active: false, hidden: false, running: false, path: url.path))
                }
            default: continue
            }
        }
        guard !out.isEmpty else { return nil }
        if out.last?.divider == true { out.removeLast() }
        // Open apps the Dock does not show (it lists every regular app, so this is rare): after the rest.
        for app in running where !listed.contains(app.processIdentifier) {
            out.append(.init(pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "pid.\(app.processIdentifier)", name: app.localizedName ?? "?",
                             active: app.isActive, hidden: app.isHidden, running: true, path: app.bundleURL?.path))
        }
        return out
    }

    func icon(_ r: ControlMessage.IconRequest) {
        queue.async { [self] in
            let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == r.bundleID })?.bundleURL
            let kept = r.bundleID.hasPrefix("/") ? URL(fileURLWithPath: r.bundleID) : NSWorkspace.shared.urlForApplication(withBundleIdentifier: r.bundleID)
            guard let url = running ?? kept else { return }
            let img = NSWorkspace.shared.icon(forFile: url.path)
            guard let png = Self.png(img, size: 128) else { return }
            send(.icon(.init(bundleID: r.bundleID, png: png)))
        }
    }
    static func png(_ img: NSImage, size: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    func app(_ c: ControlMessage.AppCommand, locked: Bool) {
        if locked { return }
        if let sink { sink(.appCommand(c)); return }
        queue.async {
            if c.action == .open {
                // Only an app bundle (as the Dock lists them), opened as the Dock would.
                guard let path = c.path, path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path) else { return }
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
                return
            }
            guard let app = NSRunningApplication(processIdentifier: c.pid) else { return }
            switch c.action {
            case .activate: if app.isHidden { app.unhide() }; app.activate()
            case .hide: app.hide()
            case .open: break
            }
        }
    }

    // MARK: Menus

    func menu(_ r: ControlMessage.MenuRequest) {
        queue.async { [self] in
            menuRequests += 1
            let t0 = Clock.nowNanos()
            let content: ControlMessage.MenuContent
            if let items = items(pid: r.pid, path: r.path) { content = .init(pid: r.pid, path: r.path, items: items) }
            else { menuFailures += 1; content = .init(pid: r.pid, path: r.path, items: [], error: "no accessible menu") }
            let ms = Double(Clock.elapsed(since: t0, now: Clock.nowNanos())) / 1e6
            if ms > 200 || content.error != nil { log(String(format: "menus: pid %d path %@: %d items in %.0f ms%@", r.pid, "\(r.path)", content.items.count, ms, content.error.map { " (\($0))" } ?? "")) }
            send(.menu(content))
        }
    }

    func press(_ p: ControlMessage.MenuPress, locked: Bool) {
        if locked { return }
        if let sink { sink(.menuPress(p)); return }
        queue.async { [self] in
            menuPresses += 1
            guard let e = element(pid: p.pid, path: p.path), string(e, kAXTitleAttribute) == p.title else {
                log("menus: '\(p.title.prefix(40))' is no longer at \(p.path) in pid \(p.pid); not pressed"); return
            }
            // The app should be frontmost for its menu actions to target its key window.
            NSRunningApplication(processIdentifier: p.pid)?.activate()
            let r = AXUIElementPerformAction(e, kAXPressAction as CFString)
            if r != .success { log("menus: AXPress '\(p.title.prefix(40))' failed (\(r.rawValue))") }
        }
    }

    /// The bar (path []) or the menu at `path`, as items.
    private func items(pid: Int32, path: [Int]) -> [ControlMessage.MenuItem]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let bar: AXUIElement = attribute(app, kAXMenuBarAttribute) else { return nil }
        if path.isEmpty {
            // The bar's items; the Apple menu (first) stays the client's own.
            return children(bar).dropFirst().map { .init(title: string($0, kAXTitleAttribute) ?? "", hasSubmenu: true) }
        }
        guard let parent = element(in: bar, path: path) else { return nil }
        guard let menu = children(parent).first(where: { string($0, kAXRoleAttribute) == kAXMenuRole }) else { return [] }
        return children(menu).map(item)
    }

    /// The element at `path` (indices into the bar without its Apple menu, then into each menu's items).
    private func element(pid: Int32, path: [Int]) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let bar: AXUIElement = attribute(app, kAXMenuBarAttribute) else { return nil }
        return element(in: bar, path: path)
    }
    private func element(in bar: AXUIElement, path: [Int]) -> AXUIElement? {
        guard let first = path.first else { return nil }
        let top = Array(children(bar).dropFirst())
        guard first >= 0, first < top.count else { return nil }
        var e = top[first]
        for i in path.dropFirst() {
            guard let menu = children(e).first(where: { string($0, kAXRoleAttribute) == kAXMenuRole }) else { return nil }
            let items = children(menu)
            guard i >= 0, i < items.count else { return nil }
            e = items[i]
        }
        return e
    }

    private func item(_ e: AXUIElement) -> ControlMessage.MenuItem {
        let names = [kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemMarkCharAttribute, kAXMenuItemCmdCharAttribute,
                     kAXMenuItemCmdModifiersAttribute, kAXMenuItemCmdVirtualKeyAttribute, kAXChildrenAttribute] as [CFString]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let v = values as? [Any], v.count == names.count else { return .init(title: "", enabled: false, separator: true) }
        func val<T>(_ i: Int) -> T? { (CFGetTypeID(v[i] as CFTypeRef) == AXValueGetTypeID() && AXValueGetType(v[i] as! AXValue) == .axError) ? nil : v[i] as? T }
        let title: String = val(0) ?? ""
        let enabled: Bool = val(1) ?? true
        let mark: String? = val(2)
        let cmdChar: String? = val(3)
        let mods: Int = val(4) ?? 0
        let vkey: Int? = val(5)
        let kids: [AXUIElement] = val(6) ?? []
        let separator = title.isEmpty && !enabled && kids.isEmpty && cmdChar == nil
        var key = cmdChar.map { $0.lowercased() }
        if key == nil || key == "", let vk = vkey { key = Self.functionKey(vk) }
        return .init(title: title, enabled: enabled, separator: separator, hasSubmenu: !kids.isEmpty, mark: mark?.isEmpty == false ? mark : nil,
                     key: key?.isEmpty == false ? key : nil, modifiers: key == nil ? nil : Self.modifierFlags(mods))
    }

    /// kAXMenuItemCmdModifiers (bit 0 shift, 1 option, 2 control, 3 no-command) → NSEvent.ModifierFlags raw value.
    static func modifierFlags(_ m: Int) -> UInt {
        var f: NSEvent.ModifierFlags = []
        if m & 1 != 0 { f.insert(.shift) }
        if m & 2 != 0 { f.insert(.option) }
        if m & 4 != 0 { f.insert(.control) }
        if m & 8 == 0 { f.insert(.command) }
        return f.rawValue
    }
    /// Virtual key codes of keys a menu shows without a character (Delete, arrows, F-keys, Return, Escape, Tab).
    static func functionKey(_ vk: Int) -> String? {
        let map: [Int: Int] = [51: NSBackspaceCharacter, 117: NSDeleteFunctionKey, 36: NSCarriageReturnCharacter, 53: 0x1b, 48: NSTabCharacter,
                               123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey, 125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey,
                               122: NSF1FunctionKey, 120: NSF2FunctionKey, 99: NSF3FunctionKey, 118: NSF4FunctionKey, 96: NSF5FunctionKey, 97: NSF6FunctionKey,
                               98: NSF7FunctionKey, 100: NSF8FunctionKey, 101: NSF9FunctionKey, 109: NSF10FunctionKey, 103: NSF11FunctionKey, 111: NSF12FunctionKey]
        guard let c = map[vk], let u = Unicode.Scalar(c) else { return nil }
        return String(Character(u))
    }

    private func attribute<T>(_ e: AXUIElement, _ name: String) -> T? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &ref) == .success else { return nil }
        return ref as? T
    }
    private func string(_ e: AXUIElement, _ name: String) -> String? { attribute(e, name) }
    private func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute) ?? [] }
}
