import SwiftUI
import UIKit
import MirageCore

/// The menus of the app whose window is shown (Unified mode on a phone or tablet, DESIGN §3.11): read from the host's
/// Accessibility tree as the Mac viewer reads them (NativeChromeController), the bar's titles once per app and each menu
/// when it opens, a choice sent back as an AXPress. They show as native pull-down menus in a row under the window strip,
/// and on an iPad also in the system menu bar (iPadOS 26). Native layout throughout: separators as sections, disabled
/// items, submenus, check and mixed marks, keyboard shortcuts. The host's Apple menu is left out (it acts on the host as
/// a whole: sleep, restart, log out).
@MainActor
final class MobileMenus: ObservableObject {
    let session: ViewerSession
    /// The app whose menus are shown, and its bar's titles (its own app menu first).
    @Published private(set) var pid: Int32?
    @Published private(set) var titles: [String] = []

    struct Key: Hashable { var pid: Int32; var path: [Int] }
    private var cache: [Key: (items: [ControlMessage.MenuItem], at: UInt64)] = [:]
    private var requested: [Key: UInt64] = [:]
    private var waiting: [Key: [([UIMenuElement]) -> Void]] = [:]
    private var barAt: [Int32: UInt64] = [:]

    /// The instance a chosen menu item reports to (UIKeyCommand actions travel the responder chain to UIApplication).
    static weak var current: MobileMenus?

    init(session: ViewerSession) {
        self.session = session
        session.onChrome = { [weak self] m in self?.handle(m) }
        Self.current = self
    }

    /// The window shown changed (or none is): its app's menus.
    func show(pid p: Int32?) {
        let now = Clock.nowNanos()
        if let p, barAt[p].map({ Clock.elapsed(since: $0, now: now) > 30_000_000_000 }) ?? true {
            barAt[p] = now
            request(Key(pid: p, path: []))
        }
        guard p != pid else { return }
        pid = p
        titles = p.flatMap { cache[Key(pid: $0, path: [])]?.items.map(\.title) } ?? []
        rebuildMainMenu()
    }

    private func handle(_ m: ControlMessage) {
        guard case .menu(let c) = m else { return }
        let k = Key(pid: c.pid, path: c.path)
        requested[k] = nil
        cache[k] = (c.error == nil ? c.items : [], Clock.nowNanos())
        if c.path.isEmpty, c.pid == pid {
            let t = c.error == nil ? c.items.map(\.title) : []
            if t != titles { titles = t; rebuildMainMenu() }
        }
        deliver(k)
    }

    private func request(_ k: Key) {
        let now = Clock.nowNanos()
        if let t = requested[k], Clock.elapsed(since: t, now: now) < 2_000_000_000 { return }
        requested[k] = now
        session.sendControl(.menuRequest(.init(pid: k.pid, path: k.path)))
    }

    // MARK: Menus

    /// A menu's items, asked for each time it opens: what was read in the last second shows at once; otherwise the host's
    /// answer, or what was read before if the answer takes longer than 0.7 s (enabled states and marks follow the app).
    func deferred(_ k: Key, shortcuts: Bool) -> UIMenuElement {
        UIDeferredMenuElement.uncached { [weak self] done in
            guard let self else { done([]); return }
            let built: ([UIMenuElement]) -> Void = { _ in done(self.elements(k, shortcuts: shortcuts)) }
            if let c = self.cache[k], Clock.elapsed(since: c.at, now: Clock.nowNanos()) < 1_000_000_000 { built([]); return }
            self.waiting[k, default: []].append(built)
            self.request(k)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { if self.cache[k] != nil { self.deliver(k) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.deliver(k) }
        }
    }

    private func deliver(_ k: Key) {
        guard let w = waiting.removeValue(forKey: k) else { return }
        for f in w { f([]) }
    }

    private func elements(_ k: Key, shortcuts: Bool) -> [UIMenuElement] {
        guard let items = cache[k]?.items, !items.isEmpty else {
            return [UIAction(title: "Not Available", attributes: .disabled) { _ in }]
        }
        var groups: [[UIMenuElement]] = [[]]
        for (j, it) in items.enumerated() {
            if it.separator { if !groups[groups.count - 1].isEmpty { groups.append([]) }; continue }
            guard !it.title.isEmpty else { continue }
            let path = k.path + [j]
            let e: UIMenuElement
            if it.hasSubmenu && it.enabled {
                e = UIMenu(title: it.title, children: [deferred(Key(pid: k.pid, path: path), shortcuts: shortcuts)])
            } else if shortcuts, let key = it.key, let input = Self.input(key) {
                let c = UIKeyCommand(title: it.title, action: #selector(UIApplication.mirageRemoteMenuItem(_:)), input: input,
                                     modifierFlags: UIKeyModifierFlags(rawValue: Int(it.modifiers ?? 0)),
                                     propertyList: ["pid": Int(k.pid), "path": path, "title": it.title])
                c.attributes = it.enabled ? [] : .disabled
                c.state = Self.state(it.mark)
                e = c
            } else {
                let pid = k.pid, title = it.title
                e = UIAction(title: it.title, attributes: it.enabled ? [] : .disabled, state: Self.state(it.mark)) { [weak self] _ in
                    self?.press(pid: pid, path: path, title: title)
                }
            }
            groups[groups.count - 1].append(e)
        }
        let g = groups.filter { !$0.isEmpty }
        return g.count <= 1 ? (g.first ?? []) : g.map { UIMenu(title: "", options: .displayInline, children: $0) }
    }

    func press(pid: Int32, path: [Int], title: String) {
        session.sendControl(.menuPress(.init(pid: pid, path: path, title: title)))
    }

    private static func state(_ mark: String?) -> UIMenuElement.State {
        guard let mark else { return .off }
        return mark == "–" || mark == "-" ? .mixed : .on
    }

    /// The host's key (AppKit's: a lowercase character, or a function-key character) as UIKeyCommand's input.
    static func input(_ key: String) -> String? {
        guard let u = key.unicodeScalars.first else { return nil }
        switch u.value {
        case 0xF700: return UIKeyCommand.inputUpArrow
        case 0xF701: return UIKeyCommand.inputDownArrow
        case 0xF702: return UIKeyCommand.inputLeftArrow
        case 0xF703: return UIKeyCommand.inputRightArrow
        case 0xF704...0xF70F:
            let f = [UIKeyCommand.f1, UIKeyCommand.f2, UIKeyCommand.f3, UIKeyCommand.f4, UIKeyCommand.f5, UIKeyCommand.f6,
                     UIKeyCommand.f7, UIKeyCommand.f8, UIKeyCommand.f9, UIKeyCommand.f10, UIKeyCommand.f11, UIKeyCommand.f12]
            return f[Int(u.value - 0xF704)]
        case 0xF728: return UIKeyCommand.inputDelete
        case 0x1B: return UIKeyCommand.inputEscape
        case 0x08, 0x7F: return "\u{8}"
        case 0x0D, 0x03: return "\r"
        case 0x09: return "\t"
        case 0xF700...0xF8FF: return nil
        default: return key
        }
    }

    // MARK: iPad menu bar

    /// iPadOS 26's menu bar: the app's menus after this app's own menu, in place of the standard File, Edit, Format and
    /// View (they would act on this app, which has no documents or text of its own here). No shortcuts there: the bar's
    /// key commands are live, and the keys belong to the host as keys.
    private func rebuildMainMenu() {
        guard #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad else { return }
        let pid = pid, titles = titles
        UIMainMenuSystem.shared.setBuildConfiguration(UIMainMenuSystem.Configuration()) { [weak self] builder in
            guard let self, let pid, !titles.isEmpty else { return }
            for id in [UIMenu.Identifier.file, .edit, .format, .view] { builder.remove(menu: id) }
            var after = UIMenu.Identifier.application
            for (i, t) in titles.enumerated() {
                let id = UIMenu.Identifier("com.paulherz.mirage.remote.\(i)")
                builder.insertSibling(UIMenu(title: t, identifier: id, children: [self.deferred(Key(pid: pid, path: [i]), shortcuts: false)]), afterMenu: after)
                after = id
            }
        }
    }

    func stop() {
        show(pid: nil)
        waiting.values.forEach { $0.forEach { $0([]) } }; waiting = [:]
    }
}

extension UIApplication {
    /// A remote menu item with a shortcut, chosen (UIKeyCommand actions go up the responder chain, which ends here).
    @objc func mirageRemoteMenuItem(_ sender: UICommand) {
        guard let p = sender.propertyList as? [String: Any], let pid = p["pid"] as? Int, let path = p["path"] as? [Int], let title = p["title"] as? String else { return }
        MobileMenus.current?.press(pid: Int32(pid), path: path, title: title)
    }
}

/// The row under the window strip: the app's name in bold, then its menus, each a native pull-down; it scrolls sideways
/// when they do not fit.
struct MenuRow: UIViewRepresentable {
    @ObservedObject var menus: MobileMenus
    let inset: CGFloat
    static let height: CGFloat = 36

    func makeUIView(context: Context) -> RowView { RowView() }
    func updateUIView(_ v: RowView, context: Context) { v.update(menus: menus, pid: menus.pid, titles: menus.titles, inset: inset) }

    final class RowView: UIScrollView {
        private let stack = UIStackView()
        private var shown: (Int32?, [String]) = (nil, [])
        override init(frame: CGRect) {
            super.init(frame: frame)
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = false
            stack.axis = .horizontal; stack.spacing = 2; stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
                stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
                stack.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
            ])
        }
        required init?(coder: NSCoder) { fatalError() }

        func update(menus: MobileMenus, pid: Int32?, titles: [String], inset: CGFloat) {
            contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
            guard shown.0 != pid || shown.1 != titles else { return }
            shown = (pid, titles)
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            guard let pid else { return }
            for (i, t) in titles.enumerated() {
                var c = UIButton.Configuration.plain()
                c.baseForegroundColor = .white
                c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 9, bottom: 6, trailing: 9)
                c.attributedTitle = AttributedString(t, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: i == 0 ? .bold : .regular)]))
                let b = UIButton(configuration: c)
                b.showsMenuAsPrimaryAction = true
                b.menu = UIMenu(title: "", children: [menus.deferred(.init(pid: pid, path: [i]), shortcuts: true)])
                stack.addArrangedSubview(b)
            }
            setContentOffset(CGPoint(x: -inset, y: 0), animated: false)
        }
    }
}
