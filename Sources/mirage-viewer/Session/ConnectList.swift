import SwiftUI
import MirageCore
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
import UIKit
#endif

/// One paired Mac in the connect list (the Mac's connect window, iOS's connect screen): what known-hosts holds for it.
struct PairedHost: Identifiable, Equatable {
    /// What was typed when pairing: the key into known-hosts, and what connecting dials.
    var alias: String
    /// The host's own name ("mac-daddy").
    var name: String
    var model: String?
    var family: DeviceFamily?
    var lastConnected: Date?
    /// DESIGN §3.10: an update for it (the yellow arrow, U4), or which side to update when one refused the other.
    var update: HostUpdateState = .current
    /// It takes an update trigger from this device (U4): the prompt's Update button, else how to update it instead.
    var canTrigger = false
    /// U7, from the last Welcome (a session's or a status probe's): when it last answered, whether it does not now,
    /// whether it has the remote trigger at all (nil: never learned) and lets this device use it, and whether another
    /// device streams from it.
    var lastSeen: Date?
    var unreachable = false
    /// It answered and refused this device (not for its version), in its words.
    var refusal: String?
    /// It lacks a grant (DESIGN §3.7a): a person has to allow it on that Mac (its Mirage app shows the window).
    var needsPermissions = false
    /// Shown greyed (phrz, 2026-10-27): nothing to do with it until it answers again, or accepts this device.
    var dimmed: Bool { unreachable || refusal != nil || notShared }
    /// It does not share itself (a viewer-only Mac): no connection is offered.
    var notShared = false
    var triggerFeature: Bool?
    var viewerMayTrigger: Bool?
    var streamingElsewhere = false
    /// A pairing under way from this device (phrz, 2026-10-26): no Connect until the Mac allows it.
    var pairing: PairingPhase?
    /// For Get Info (phrz, 2026-10-26: shown on request, never in the row): its build and channel, and its update policy.
    var hostVersion: MirageVersion?
    var policy: UpdatePolicy?
    /// DESIGN §3.12: its Curtain and Lock when finished settings, as of its last Welcome.
    var hostSettings: HostSettings?
    var lockFailedAt: Date?
    /// DESIGN §3.13: its id (the Keychain account of its saved password) and whether it types an `unlock`.
    var hostID: String?
    var unlockFeature = false
    /// The Mac's own icon (PNG, its model and colour), when it sent one.
    var icon: Data?
    var id: String { alias }
    /// Connect is offered (double-click, Return, a tap): not while the Mac has yet to allow this device.
    var canConnect: Bool { !(pairing?.inProgress ?? false) && !notShared }

    var title: String { name.isEmpty ? alias : name }

    /// Whether the address says more than the name.
    private var addressDiffers: Bool {
        let bare = alias.lowercased().replacingOccurrences(of: ".local", with: "")
        return !name.isEmpty && bare != name.lowercased()
    }

    private static func ago(_ t: Date, now: Date, locale: Locale) -> String {
        let f = RelativeDateTimeFormatter(); f.locale = locale; f.unitsStyle = .full; f.dateTimeStyle = .named
        return now.timeIntervalSince(t) < 60 ? "just now" : f.localizedString(for: t, relativeTo: now)
    }

    /// The second line: one short status (phrz, 2026-10-26: no build or policy here, no separators). A pairing or a
    /// version refusal first, then unreachable, in use elsewhere, seen, connected; else the address when it says more.
    func detail(now: Date = Date(), locale: Locale = .current) -> String? {
        if let p = pairing, let line = p.line { return line }
        // A version refusal says which side to update, in place of the rest: connecting cannot work until then.
        switch update {
        case .hostTooOld, .viewerTooOld, .updating: return update.note(hostName: title)
        case .current, .updateAvailable: break
        }
        if notShared { return "Not shared" }
        if unreachable { return "Not reachable" }
        if refusal != nil { return "Not accepting this device" }
        if lastSeen != nil, streamingElsewhere { return "In use by another device" }
        // A healthy row is its icon and name (CLAUDE.md UI rules): when it was seen, connected, its address, in Get Info.
        return nil
    }

    /// One Get Info row: a label and its value.
    struct InfoRow: Equatable, Hashable { var label: String; var value: String }

    /// Get Info (the Mac's info window, iOS's info sheet): what is known about it, as label and value; nothing unknown.
    func info(now: Date = Date(), locale: Locale = .current) -> [InfoRow] {
        var rows: [InfoRow] = []
        if let v = hostVersion {
            rows.append(.init(label: "Version", value: "Mirage \(v.display)"))
            rows.append(.init(label: "Channel", value: v.channel.map { $0.rawValue.capitalized } ?? "Local build"))
        }
        if case .updateAvailable(_, let to) = update { rows.append(.init(label: "Available", value: "Mirage \(to.display)")) }
        switch policy {
        case .automatic?: rows.append(.init(label: "Updates", value: "Automatically"))
        case .ask?: rows.append(.init(label: "Updates", value: "When asked"))
        case nil: break
        }
        if let hs = hostSettings {
            rows.append(.init(label: "Curtain", value: hs.curtain ? "On" : "Off"))
            let failed = lockFailedAt.map { ", but couldn't lock it \(Self.ago($0, now: now, locale: locale))" } ?? ""
            rows.append(.init(label: "Lock when finished", value: hs.lockWhenFinished ? "On\(failed)" : "Off"))
            rows.append(.init(label: "Stay reachable", value: hs.stayReachable ? "On" : "Off"))
        }
        if let m = model, !m.isEmpty { rows.append(.init(label: "Model", value: m)) }
        if let t = lastSeen { rows.append(.init(label: "Last seen", value: Self.ago(t, now: now, locale: locale))) }
        else if let t = lastConnected { rows.append(.init(label: "Last connected", value: Self.ago(t, now: now, locale: locale))) }
        if notShared { rows.append(.init(label: "Status", value: "Not shared")) }
        else if unreachable { rows.append(.init(label: "Status", value: "Not reachable")) }
        else if let r = refusal { rows.append(.init(label: "Status", value: "Refuses this device: \(r)")) }
        else if needsPermissions { rows.append(.init(label: "Status", value: "Needs permissions on that Mac")) }
        else if streamingElsewhere { rows.append(.init(label: "Status", value: "In use by another device")) }
        if addressDiffers || name.isEmpty { rows.append(.init(label: "Address", value: alias)) }
        return rows
    }
}

/// The connect list's state: which Macs it shows, in what order, which one is chosen at first.
enum ConnectList {
    /// Paired Macs: this device's recent list first (most recent at the top), then the others by when they were last
    /// connected to (known-hosts), then by name.
    static func hosts(known: [String: Store.KnownHost], recent: [String]) -> [PairedHost] {
        let recentPaired = recent.filter { known[$0] != nil }
        let rest = known.keys.filter { !recentPaired.contains($0) }.sorted { a, b in
            let (x, y) = (known[a]!, known[b]!)
            let (tx, ty) = (x.lastConnected ?? .distantPast, y.lastConnected ?? .distantPast)
            if tx != ty { return tx > ty }
            return (x.hostName.lowercased(), a) < (y.hostName.lowercased(), b)
        }
        return (recentPaired + rest).map { alias in
            let h = known[alias]!
            return PairedHost(alias: alias, name: h.hostName, model: h.model, family: h.deviceFamily, lastConnected: h.lastConnected, update: h.updateState,
                              canTrigger: h.updateTrigger ?? false, lastSeen: h.lastSeen, unreachable: h.isUnreachable, refusal: h.refusal, needsPermissions: !(h.hostNeedsPermissions ?? []).isEmpty,
                              notShared: h.hostShared == false,
                              triggerFeature: h.triggerFeature, viewerMayTrigger: h.hostPolicy?.viewerMayTrigger, streamingElsewhere: h.hostStreaming ?? false,
                              hostVersion: h.hostVersion, policy: h.hostPolicy?.policy, hostSettings: h.hostSettings, lockFailedAt: h.hostLockFailedAt,
                              hostID: h.hostID, unlockFeature: h.hostUnlock ?? false)
        }
    }

    /// From the store (MIRAGE_TEST_STORE for a throwaway one) and the recent list in `defaults`, with each Mac's own icon,
    /// and the newest build each one is offered (its own report, or this viewer's verified feed check: `ViewerFeed`).
    static func load(store: Store? = try? Store(), defaults: UserDefaults = .standard, now: Date = Date()) -> [PairedHost] {
        let feed = ViewerFeed.verified(store?.viewerFeed() ?? [:], now: now)
        let linux = ViewerFeed.verifiedLinux(store?.viewerFeedLinux(), now: now)
        let known = ((try? store?.knownHosts()) ?? [:]).mapValues { ViewerFeed.applying(feed, linux: linux, to: $0) }
        return hosts(known: known, recent: ViewerSettings.recentHosts(defaults)).map { h in
            var h = h
            if let id = known[h.alias]?.hostID, let icon = store?.hostIcon(hostID: id) { h.icon = icon.png256 ?? icon.png128 }
            return h
        }
    }

    /// The row chosen when the list opens: the Mac connected to last if it is listed, else the first one.
    static func initialSelection(_ hosts: [PairedHost], lastHost: String?) -> String? {
        if let l = lastHost, hosts.contains(where: { $0.alias == l }) { return l }
        return hosts.first?.alias
    }

    /// `HOST`, `HOST:PORT` or `[V6]:PORT`.
    static func parseAddress(_ s: String, defaultPort: UInt16 = Mirage.defaultPort) -> (host: String, port: UInt16) {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("["), let close = t.firstIndex(of: "]") {
            let h = String(t[t.index(after: t.startIndex)..<close])
            let rest = t[t.index(after: close)...]
            return (h, rest.hasPrefix(":") ? UInt16(rest.dropFirst()) ?? defaultPort : defaultPort)
        }
        let parts = t.split(separator: ":")
        if parts.count == 2, let p = UInt16(parts[1]) { return (String(parts[0]), p) }
        return (t, defaultPort)
    }
}

/// The add sheet (the + button): a Mac by name or address, and the 6-digit code its Pair a Device… shows unless this
/// device is already paired with it.
struct AddHostForm: Equatable {
    var address = ""
    var code = ""
    var target: String { address.trimmingCharacters(in: .whitespaces) }
    func isPaired(_ paired: [PairedHost]) -> Bool {
        let host = ConnectList.parseAddress(target).host
        return !host.isEmpty && paired.contains { $0.alias == host || $0.alias == target }
    }
    func needsCode(_ paired: [PairedHost]) -> Bool { !isPaired(paired) }
    /// What Connect does: the address and the code (nil for a paired Mac), or nil while incomplete.
    func request(_ paired: [PairedHost]) -> (address: String, code: String?)? {
        guard !target.isEmpty else { return nil }
        if isPaired(paired) { return (target, nil) }
        guard let c = PairingCode.normalize(code) else { return nil }
        return (target, c)
    }
}

/// A device's icon. macOS: the system's own picture of that model (CoreTypes, through `NSWorkspace.icon(for:)`), else its
/// family's, else a generic Mac's. iOS has no CoreTypes icons: the family's SF Symbol.
struct DeviceIconView: View {
    let model: String?
    let family: DeviceFamily?
    var size: CGFloat = 32
    /// The Mac's own icon (PNG), when it sent one: drawn in place of the system's generic one.
    var png: Data? = nil

    var body: some View {
        #if os(macOS)
        Image(nsImage: png.flatMap(DeviceIcon.decoded) ?? DeviceIcon.image(model: model, family: family))
            .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        #else
        if let img = png.flatMap(DeviceIcon.decoded) {
            Image(uiImage: img)
                .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: DeviceIcon.symbolName(model: model, family: family))
                .font(.system(size: size * 0.62))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
        #endif
    }
}

enum DeviceIcon {
    static func family(model: String?, family: DeviceFamily?) -> DeviceFamily { family ?? DeviceModel.family(of: model) ?? .mac }

    #if os(macOS)
    typealias PlatformImage = NSImage
    #else
    typealias PlatformImage = UIImage
    #endif
    nonisolated(unsafe) private static var decodedCache: [Data: PlatformImage] = [:]
    private static let decodedLock = NSLock()
    /// A host's PNG icon, decoded once.
    static func decoded(_ png: Data) -> PlatformImage? {
        decodedLock.lock(); defer { decodedLock.unlock() }
        if let i = decodedCache[png] { return i }
        guard let i = PlatformImage(data: png) else { return nil }
        if decodedCache.count > 32 { decodedCache.removeAll() }
        decodedCache[png] = i
        return i
    }
    static func symbolName(model: String?, family: DeviceFamily?) -> String { Self.family(model: model, family: family).symbolName }

    #if os(macOS)
    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]
    private static let lock = NSLock()

    /// The system's type for this model (exact: colour and size), else for its family, else for a Mac.
    static func type(model: String?, family: DeviceFamily?) -> UTType? {
        if let m = model, !m.isEmpty, let t = UTType(tag: m, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil), !t.isDynamic {
            return t
        }
        if let f = family ?? DeviceModel.family(of: model), let t = UTType(f.typeIdentifier) { return t }
        return UTType(DeviceFamily.mac.typeIdentifier)
    }

    static func image(model: String?, family: DeviceFamily?) -> NSImage {
        let key = "\(model ?? "")|\(family?.rawValue ?? "")"
        lock.lock(); defer { lock.unlock() }
        if let i = cache[key] { return i }
        let img = type(model: model, family: family).map { NSWorkspace.shared.icon(for: $0) }
            ?? NSImage(systemSymbolName: Self.family(model: model, family: family).symbolName, accessibilityDescription: nil)
            ?? NSImage()
        cache[key] = img
        return img
    }

    /// A copy at `points` for a menu item.
    static func menuImage(model: String?, family: DeviceFamily? = nil, points: CGFloat = 16) -> NSImage {
        let img = (image(model: model, family: family).copy() as? NSImage) ?? NSImage()
        img.size = NSSize(width: points, height: points)
        return img
    }
    #endif
}

// MARK: - Host updates from the lists (DESIGN §3.10, U4)

/// Updates triggered from this device's lists of paired Macs (DESIGN §3.10, U4): one at a time per Mac, each on a
/// connection of its own (a viewer window on that Mac is left alone; it reconnects by itself after the restart).
@MainActor
final class HostUpdateCenter: ObservableObject {
    static let shared = HostUpdateCenter()
    /// The latest step of each update in progress or just ended, by alias.
    @Published private(set) var status: [String: ControlMessage.UpdateStatus] = [:]
    /// Bumped when an update ends: the lists reload known-hosts (the new build and feed state came with the last Welcome).
    @Published private(set) var revision = 0
    /// The Mac whose update prompt is showing.
    @Published var prompt: PairedHost?

    func isRunning(_ alias: String) -> Bool { status[alias].map { !$0.isFinal } ?? false }

    func update(_ h: PairedHost) {
        guard !isRunning(h.alias), case .updateAvailable(_, let to) = h.update else { return }
        let alias = h.alias, name = h.title
        names[alias] = name
        status[alias] = .init(phase: .checking, message: "Updating \(name)…", yours: true)
        let connect = HostConnector.connect(alias: alias, timeout: 10)
        Task.detached {
            let end = await HostUpdateTrigger.run(connect: connect, command: .update(targetBuild: to.build), hostName: name) { st in
                Task { @MainActor in HostUpdateCenter.shared.status[alias] = st }
            }
            await MainActor.run {
                HostUpdateCenter.shared.finish(alias, name: name, end)
            }
        }
    }

    /// How an update from here ended: the row goes back to its own status; a passing note when it worked, an alert when
    /// it failed or rolled back (phrz, 2026-10-26: no result line stays in the list).
    func finish(_ alias: String, name: String, _ end: ControlMessage.UpdateStatus) {
        status[alias] = nil
        revision += 1
        switch UpdateOutcomeNotice.make(end, name: name) {
        case .quiet: break
        case .note(let s): ListNotices.shared.flash(s)
        case .alert(let a): ListNotices.shared.alert(a)
        }
    }

    /// A probe after the restart decides a row's update the trigger's own wait may not have seen end: it runs the target.
    func reconcile(_ alias: String, record: Store.KnownHost?) {
        guard let s = status[alias], !s.isFinal, let t = s.to, let v = record?.hostVersion, v.build >= t.build else { return }
        status[alias] = nil
        revision += 1
    }

    /// The Macs' names while their updates run.
    private var names: [String: String] = [:]
    /// The row's line while an update runs (in place of its detail): one line, the whole way through.
    func line(_ alias: String) -> String? {
        guard let s = status[alias], !s.isFinal else { return nil }
        return "Updating \(names[alias] ?? alias)…"
    }

    /// Opens the prompt for a row; a Mac whose trigger was never learned is probed first (the prompt says "Checking…").
    func ask(_ h: PairedHost) {
        prompt = h
        guard UpdatePrompt.state(h) == .checking else { return }
        let alias = h.alias
        Task {
            await HostProbeCenter.shared.probeNow(alias)
            if prompt?.alias == alias { prompt = ConnectList.load().first { $0.alias == alias } ?? prompt }
        }
    }

    /// The prompt's text: the Mac, its current and new build and channel, and what can be done about it.
    static func promptText(_ h: PairedHost) -> String { UpdatePrompt.text(h) }
}

/// The update prompt's states (U7): never claim a Mac "doesn't take updates" from a missing or stale record.
enum UpdatePrompt: Equatable {
    /// Its trigger was never learned (no probe or session since it had one): ask it now.
    case checking
    case unreachable
    /// It has no remote trigger (a build from before U4).
    case olderHost
    /// It has one, but allows updates only on itself.
    case restricted
    case canUpdate

    static func state(_ h: PairedHost) -> UpdatePrompt {
        if h.unreachable { return .unreachable }
        if h.canTrigger { return .canUpdate }
        guard let feature = h.triggerFeature else { return .checking }
        if !feature { return .olderHost }
        if h.viewerMayTrigger == false { return .restricted }
        return .checking   // the feature, but no permission learned: ask again
    }

    static func text(_ h: PairedHost) -> String {
        guard case .updateAvailable(let from, let to) = h.update else { return "" }
        let base = "\(h.title): \(from.display) → \(to.display), \(to.channelName)"
        switch state(h) {
        case .canUpdate: return base
        case .checking: return base + "\n\nChecking \(h.title)…"
        case .unreachable: return base + "\n\n\(h.title) can't be reached right now. Try again when it is online."
        case .olderHost: return base + "\n\nThis build of Mirage on \(h.title) can't be updated from another device. Update it from its menu bar, or over SSH: miraged update --now"
        case .restricted: return base + "\n\n\(h.title) allows updates only on itself: its menu bar, or over SSH: miraged update --now"
        }
    }
}

/// A fresh authenticated session to a paired host, for the trigger and the status probe: its own connection, never a
/// viewer's.
enum HostConnector {
    static func connect(alias: String, timeout: TimeInterval) -> HostUpdateTrigger.Connect {
        let (host, port) = ConnectList.parseAddress(alias)
        return {
            let store = try Store()
            let identity = try ViewerCredentials.clientIdentity(store: store)
            let client = QUICClient(host: host, port: port)
            do { try await client.connect(timeout: timeout) } catch { client.close(); throw error }
            guard let fp = client.tlsFingerprint else { client.close(); throw MirageError.transport("no TLS fingerprint") }
            let stream: MessageStream
            do { stream = try await client.openStream() } catch { client.close(); throw MirageError.transport("\(error)") }
            return (ClientSession(identity: identity, store: store, alias: alias, tlsFingerprint: fp, stream: stream), { client.close() })
        }
    }
}

/// The device lists' status probes (U7): each paired Mac learns about the others without a screen share. One host at a
/// time, 3 s to connect, never one this device has a session with (that session's own Welcome keeps the record): when a
/// list appears or the app comes to the foreground, then every 60 s while a list shows, and (on the Mac) every 10 min in
/// the background. iOS probes only while its list shows.
@MainActor
final class HostProbeCenter: ObservableObject {
    static let shared = HostProbeCenter()
    /// Bumped after each probe: the lists reload known-hosts.
    @Published private(set) var revision = 0
    private var listsVisible = 0
    private var loop: Task<Void, Never>?
    static let visibleEvery: TimeInterval = 60
    #if os(macOS)
    static let backgroundEvery: TimeInterval? = 600
    #else
    static let backgroundEvery: TimeInterval? = nil
    #endif

    /// A session open to this alias right now (its control channel is the source then). Tests replace it.
    var sessionOpen: (String) -> Bool = { ViewerPreferences.shared.session?.host == $0 }
    /// Where the records live (tests: a throwaway store), and how a host is reached.
    var store: () -> Store? = { try? Store() }
    var connector: (String) -> HostUpdateTrigger.Connect = { HostConnector.connect(alias: $0, timeout: 3) }
    /// Probes actually made (not skipped).
    private(set) var probesRun = 0

    func listAppeared() { listsVisible += 1; restart() }
    func listDisappeared() { listsVisible = max(0, listsVisible - 1) }
    func appBecameActive() { restart() }

    private func restart() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.probeAll()
                guard let self, let every = self.listsVisible > 0 ? Self.visibleEvery : Self.backgroundEvery else { return }
                try? await Task.sleep(for: .seconds(every * Double.random(in: 0.9...1.1)))   // jitter
            }
        }
    }

    private func probeAll() async {
        for h in ConnectList.load(store: store()) where !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(Int.random(in: 0...400)))
            await probeNow(h.alias)
        }
    }

    /// One host now, unless a session to it is open.
    func probeNow(_ alias: String) async {
        guard !sessionOpen(alias), let store = store() else { return }
        let connect = connector(alias)
        probesRun += 1
        _ = await Task.detached { await HostProbe.probe(connect: connect, store: store, alias: alias) }.value
        HostUpdateCenter.shared.reconcile(alias, record: (try? store.knownHosts())?[alias])
        revision += 1
    }
}

/// The yellow circle with an up-arrow beside a Mac with an update (DESIGN §3.10); a spinner while one runs.
struct HostUpdateBadge: View {
    let host: PairedHost
    @ObservedObject var center = HostUpdateCenter.shared
    /// On a selected row (the accent-coloured selection) the badge inverts, as the system's own list badges do: a white
    /// circle with the arrow cut out, so the selection shows through it (phrz, 2026-10-26).
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        if center.isRunning(host.alias) {
            ProgressView().controlSize(.small)
                .accessibilityLabel("Updating \(host.title)")
        } else if case .updating = host.update {
            // The host is installing one already (Automatic, or another device): "updating", no offer.
            ProgressView().controlSize(.small)
                .help("Updating")
                .accessibilityLabel("\(host.title) is updating")
        } else if case .updateAvailable = host.update {
            Button { center.ask(host) } label: { UpdateArrow(selected: prominence == .increased) }
            .buttonStyle(.borderless)
            // Not reachable: the update waits until it answers (greyed, no prompt).
            .disabled(host.dimmed)
            .opacity(host.dimmed ? 0.35 : 1)
            .help(host.dimmed ? "Update available when \(host.title) is reachable" : "Update available")
            .accessibilityLabel("Update \(host.title)")
        }
    }
}

/// The update arrow: black on a yellow circle; on a selected row, a white circle with the arrow cut out (monochrome
/// rendering knocks the arrow out of the fill), so the selection's colour shows through it.
struct UpdateArrow: View {
    var selected: Bool
    var body: some View {
        if selected {
            Image(systemName: "arrow.up.circle.fill")
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white)
                .font(.system(size: 20))
        } else {
            Image(systemName: "arrow.up.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, .yellow)
                .font(.system(size: 20))
        }
    }
}

extension View {
    /// The update prompt for the rows' arrows (Update / Cancel), on the list.
    func hostUpdatePrompt(_ center: HostUpdateCenter) -> some View {
        alert(center.prompt.map { "Update \($0.title)?" } ?? "",
              isPresented: Binding(get: { center.prompt != nil }, set: { if !$0 { center.prompt = nil } }),
              presenting: center.prompt) { h in
            switch UpdatePrompt.state(h) {
            case .canUpdate:
                Button("Update") { center.update(h) }
                Button("Cancel", role: .cancel) {}
            case .checking:
                Button("Cancel", role: .cancel) {}
            case .unreachable, .olderHost, .restricted:
                Button("OK", role: .cancel) {}
            }
        } message: { h in
            Text(HostUpdateCenter.promptText(h))
        }
    }
}

// MARK: - Removing a paired Mac (phrz, 2026-10-26)

/// The device lists' Remove (iOS: swipe to delete; Mac: right-click or Delete, with a confirmation): an open session to
/// that Mac ends first; the Mac is asked to forget this device (best effort, a control-only connection); then this
/// device forgets it: its record and pinned key, its resume token, and its place in the recent list.
@MainActor
final class HostRemovalCenter: ObservableObject {
    static let shared = HostRemovalCenter()
    /// Bumped after a removal: the lists reload.
    @Published private(set) var revision = 0
    /// Ends this app's session to an alias, if one is open (set by the app shells).
    var endSession: (String) -> Void = { _ in }
    var store: () -> Store? = { try? Store() }
    var connector: (String) -> HostUpdateTrigger.Connect = { HostConnector.connect(alias: $0, timeout: 3) }
    var defaults: UserDefaults = .standard

    func remove(_ h: PairedHost) async {
        let alias = h.alias, name = h.title
        endSession(alias)   // never forget a Mac with a session still open to it
        let connect = connector(alias)
        let outcome = await Task.detached { await HostUnpair.unpair(connect: connect) }.value
        Self.forgetLocally(alias: alias, store: store(), defaults: defaults)
        // phrz, 2026-10-26: no footer text. The row going is the success; a Mac that still lists this device is an alert.
        if let a = Self.alert(outcome, name: name) { ListNotices.shared.alert(a) }
        revision += 1
    }

    /// This device's side, whatever the host said.
    nonisolated static func forgetLocally(alias: String, store: Store?, defaults: UserDefaults) {
        _ = try? store?.forget(host: alias)
        let (host, port) = ConnectList.parseAddress(alias)
        Keychain.delete("resume-\(host):\(port)")
        defaults.set(ViewerSettings.recentHosts(defaults).filter { $0 != alias }, forKey: ViewerSettings.recentHostsKey)
        if defaults.string(forKey: "lastHost") == alias { defaults.removeObject(forKey: "lastHost") }
    }

    /// What needs acknowledging: nothing when the Mac forgot this device too.
    nonisolated static func alert(_ o: HostUnpair.Outcome, name: String) -> ListAlert? {
        switch o {
        case .unpaired: return nil
        case .notSupported:
            return ListAlert(title: "Removed \(name) from this device.",
                             message: "Its Mirage is too old to forget this device, so it still lists this device until you revoke it in its menu bar.")
        case .unreachable:
            return ListAlert(title: "Removed \(name) from this device.",
                             message: "It couldn't be reached, so it still lists this device until you revoke it in its menu bar.")
        }
    }

    /// The Mac's confirmation text.
    nonisolated static func confirmation(_ name: String) -> (title: String, message: String) {
        ("Remove \(name)?", "This device will need to pair again to connect.")
    }
}

// MARK: - Pairing without connecting (phrz, 2026-10-26)

/// One pairing from this device, as its row shows it. Adding a Mac pairs and returns to the list; it never opens a
/// session (the window stayed black until the Mac's Allow). The Mac's Allow comes as the end of the pairing exchange;
/// a status probe then checks that it takes this device, every few seconds for the first minute.
enum PairingPhase: Equatable {
    /// The code (or link) is out; the Mac asks its user to Allow or Deny. No Connect.
    case pending(hostName: String)
    /// The Mac allowed it and is recorded; checking that it takes this device. No Connect yet.
    case accepted(hostName: String)
    /// A normal row. `answered`: the check got through (else the minute ran out, and connecting will tell).
    case connectable(hostName: String, answered: Bool)
    /// Denied, a wrong code, an expired link, no answer: nothing was recorded.
    case refused(hostName: String, reason: String)

    enum Event: Equatable {
        /// The host's name, from its challenge (the code was right).
        case awaiting(String)
        /// The Mac allowed this device (its name, from its identity).
        case allowed(String)
        /// A status probe authenticated.
        case answered
        /// The minute of checks ran out.
        case gaveUp
        case failed(String)
    }

    var hostName: String {
        switch self {
        case .pending(let n), .accepted(let n), .connectable(let n, _), .refused(let n, _): return n
        }
    }
    var inProgress: Bool {
        switch self { case .pending, .accepted: return true; case .connectable, .refused: return false }
    }

    func next(_ e: Event) -> PairingPhase {
        switch (self, e) {
        case (.pending, .awaiting(let n)): return .pending(hostName: n)
        case (.pending, .allowed(let n)): return .accepted(hostName: n)
        case (.pending(let n), .failed(let why)): return .refused(hostName: n, reason: why)
        case (.accepted(let n), .answered): return .connectable(hostName: n, answered: true)
        case (.accepted(let n), .gaveUp): return .connectable(hostName: n, answered: false)
        default: return self   // a late or out-of-order event changes nothing
        }
    }

    /// The row's second line while in progress.
    var line: String? {
        switch self {
        case .pending(let n): return "Waiting for \(n) to accept…"
        case .accepted(let n): return "Waiting for \(n) to accept…"
        case .connectable, .refused: return nil
        }
    }

    /// The note under the list once it ends.
    var note: String? {
        switch self {
        case .pending, .accepted: return nil
        case .connectable(let n, _): return "Paired with \(n)."
        case .refused(let n, let why): return "Not paired with \(n): \(why)"
        }
    }
}

/// How a pairing runs: given the callback for "the Mac is asking", the host's record once it allowed this device.
enum HostPairing {
    typealias Run = @Sendable (_ awaiting: @escaping @Sendable (String) -> Void) async throws -> DeviceRecord

    /// The Mac's question waits for its user: it says no after 120 s itself; this side gives up a little later.
    static let answerWithin: TimeInterval = 150

    /// Pairing on a connection of its own (never a viewer's), closed when it ends; recorded under `alias`.
    /// `password`: one handed over another channel (Pair over SSH) with the host key it pins, used as is.
    static func run(host: String, port: UInt16, alias: String, code: String?, link: PairingLink?,
                    password: (String, Data)? = nil, within: TimeInterval = answerWithin) -> Run {
        return { awaiting in
            let store = try Store()
            let identity = try ViewerCredentials.clientIdentity(store: store)
            let client = QUICClient(host: host, port: port)
            defer { client.close() }
            try await client.connect(timeout: 15)
            guard let fp = client.tlsFingerprint else { throw MirageError.transport("no TLS fingerprint") }
            let stream = try await client.openStream()
            let session = ClientSession(identity: identity, store: store, alias: alias, tlsFingerprint: fp, stream: stream)
            final class Deadline: @unchecked Sendable { let lock = NSLock(); var fired = false }
            let timer = Deadline()
            return try await withThrowingTaskGroup(of: DeviceRecord?.self) { g in
                g.addTask {
                    if let link { return try await session.pair(link: link, onAwaitingHost: awaiting) }
                    if let (p, key) = password { return try await session.pair(password: p, secret: false, pinnedKeyHash: key, onAwaitingHost: awaiting) }
                    guard let c = PairingCode.normalize(code ?? "") else { throw MirageError.pairingFailed("the code needs 6 digits") }
                    return try await session.pair(code: c, onAwaitingHost: awaiting)
                }
                g.addTask {
                    try await Task.sleep(for: .seconds(within))
                    timer.lock.withLock { timer.fired = true }
                    client.close()   // the pairing's receive returns
                    return nil
                }
                defer { g.cancelAll() }
                do {
                    if let r = try await g.next() ?? nil { return r }
                } catch {
                    let fired = timer.lock.withLock { timer.fired }
                    if !fired { throw error }
                }
                throw MirageError.pairingFailed("no answer from the Mac")
            }
        }
    }

    /// The reason a pairing ended, for the note: the host's own words when it sent some.
    static func reason(_ error: Error) -> String {
        switch error as? MirageError {
        case .pairingFailed(let s)?: return s
        case .authenticationFailed(let s)?: return s.hasPrefix("host rejected: ") ? String(s.dropFirst("host rejected: ".count)) : s
        case .transport?: return "it couldn't be reached"
        default: return "\(error)"
        }
    }
}

/// The device lists' pairings (Mac and iOS): the new row shows at once, selected, "Waiting for <Mac> to accept…" with no
/// Connect; once the Mac allows it a status probe checks that it takes this device (every few seconds, for a minute);
/// then it is a normal row and a note says it is ready. A refusal says why; nothing is recorded then.
@MainActor
final class HostPairingCenter: ObservableObject {
    static let shared = HostPairingCenter()
    @Published private(set) var phases: [String: PairingPhase] = [:]
    /// Bumped on every change: the lists reload.
    @Published private(set) var revision = 0
    /// The row to select (the new one): the lists take it and clear it.
    @Published var selectRequest: String?

    /// Whether a recorded host takes this device now (tests replace it).
    var check: (String) -> @Sendable () async -> Bool = { alias in
        let connect = HostConnector.connect(alias: alias, timeout: 3)
        return { await HostPairingCenter.authenticates(connect) }
    }
    var checkEvery: Duration = .seconds(3)
    var checkWindow: TimeInterval = 60
    var defaults: UserDefaults = .standard
    private var tasks: [String: Task<Void, Never>] = [:]

    /// A 6-digit code typed for a Mac by name or address.
    func pair(address: String, code: String) {
        let (host, port) = ConnectList.parseAddress(address)
        pair(alias: host, hostName: nil, run: HostPairing.run(host: host, port: port, alias: host, code: code, link: nil))
    }
    /// A scanned or opened link, after "Pair with <Mac>?".
    func pair(link: PairingLink) {
        pair(alias: link.address, hostName: link.hostName, run: HostPairing.run(host: link.address, port: link.port, alias: link.address, code: nil, link: link))
    }

    #if os(macOS)
    /// Add a Mac › SSH: an SSH destination from the person's config (or user@host).
    func pair(ssh destination: String) {
        let alias = SSHPairing.resolvedHost(destination)
        pair(alias: alias, hostName: destination, run: SSHPairing.run(destination: destination, alias: alias))
    }
    #endif

    /// Starts one; the returned task ends with it (tests wait for it).
    @discardableResult
    func pair(alias: String, hostName: String?, run: @escaping HostPairing.Run) -> Task<Void, Never> {
        tasks[alias]?.cancel()
        phases[alias] = .pending(hostName: hostName ?? alias)
        selectRequest = alias
        revision += 1
        let check = self.check(alias), every = checkEvery, window = checkWindow
        let t = Task { [weak self] in
            // `run` and `check` are nonisolated: they run off the main actor, and a cancel (pairing the same Mac again) reaches them.
            let record: DeviceRecord
            do {
                record = try await run { name in Task { @MainActor in self?.apply(alias, .awaiting(name)) } }
            } catch {
                if !Task.isCancelled { self?.apply(alias, .failed(HostPairing.reason(error))) }
                return
            }
            guard !Task.isCancelled else { return }
            self?.apply(alias, .allowed(record.name))
            let deadline = Date().addingTimeInterval(window)
            while !Task.isCancelled {
                if await check() { self?.apply(alias, .answered); return }
                if Date() >= deadline { self?.apply(alias, .gaveUp); return }
                try? await Task.sleep(for: every)
            }
        }
        tasks[alias] = t
        return t
    }

    func apply(_ alias: String, _ e: PairingPhase.Event) {
        guard let now = phases[alias] else { return }
        let next = now.next(e)
        guard next != now else { return }
        phases[alias] = next
        if case .accepted = next { ViewerSettings.noteConnected(alias, defaults) }   // the new Mac first in the list
        // How it ended: a passing note when it worked, an alert when it did not (phrz, 2026-10-26: nothing stays).
        switch next {
        case .connectable:
            // No note (CLAUDE.md): the row becoming a normal one, selected, is the news.
            selectRequest = alias
            tasks[alias] = nil
        case .refused(let n, let why):
            ListNotices.shared.alert(ListAlert(title: "Not paired with \(n)", message: why.prefix(1).uppercased() + why.dropFirst() + "."))
            tasks[alias] = nil
        case .pending, .accepted:
            break
        }
        revision += 1
    }

    /// The list with the pairings in progress: a Mac not recorded yet shows first; a recorded one carries its phase.
    func rows(_ hosts: [PairedHost]) -> [PairedHost] {
        var out = hosts
        var new: [PairedHost] = []
        for (alias, phase) in phases.sorted(by: { $0.key < $1.key }) where phase.inProgress {
            if let i = out.firstIndex(where: { $0.alias == alias }) { out[i].pairing = phase }
            else { new.append(PairedHost(alias: alias, name: phase.hostName, pairing: phase)) }
        }
        return new + out
    }

    /// Takes the row to select, once.
    func takeSelection() -> String? {
        defer { selectRequest = nil }
        return selectRequest
    }

    /// A status probe that authenticated (a refusal or no answer is "not yet").
    nonisolated static func authenticates(_ connect: HostUpdateTrigger.Connect) async -> Bool {
        do {
            let (s, close) = try await connect()
            defer { close() }
            _ = try await s.authenticate(features: [ControlMessage.Feature.updateStatus, ControlMessage.Feature.probe], probe: true)
            return true
        } catch { return false }
    }
}

// MARK: - Notes and alerts under the device lists (phrz, 2026-10-26)

/// Something to acknowledge: an alert with OK (NSAlert on the Mac, .alert on iOS).
struct ListAlert: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
    static func == (a: ListAlert, b: ListAlert) -> Bool { a.title == b.title && a.message == b.message }
}

/// The device lists' outcomes: nothing stays under a list. A passing note clears itself after a few seconds; what needs
/// acknowledging is an alert, one at a time. The rows' own status (Seen, Unreachable, Updating) is not here.
@MainActor
final class ListNotices: ObservableObject {
    static let shared = ListNotices()
    @Published private(set) var note: String?
    @Published private(set) var alerts: [ListAlert] = []
    var lifetime: Duration = .seconds(8)
    private var clearing: Task<Void, Never>?

    /// A note under the list for `lifetime`, then gone.
    func flash(_ text: String) {
        note = text
        clearing?.cancel()
        let lifetime = self.lifetime
        clearing = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled, self?.note == text else { return }
            self?.note = nil
        }
    }

    func alert(_ a: ListAlert) { if !alerts.contains(a) { alerts.append(a) } }
    /// The alert showing now.
    var current: ListAlert? { alerts.first }
    func dismiss() { if !alerts.isEmpty { alerts.removeFirst() } }
    /// Tests: nothing showing.
    func reset() { clearing?.cancel(); note = nil; alerts = [] }
}

/// How an update from the list ended, for the person (phrz, 2026-10-27): the host's own reason, never a timeout guess.
enum UpdateOutcomeNotice: Equatable {
    /// Not known (the host did not answer): nothing said; the row shows the host as it is.
    case quiet
    case note(String)
    case alert(ListAlert)

    static func make(_ end: ControlMessage.UpdateStatus, name: String) -> UpdateOutcomeNotice {
        // CLAUDE.md: an alert, or nothing. Success says nothing (the row's version changes, the badge goes).
        if end.unanswered == true { return .quiet }
        if end.notPublished == true {
            return .alert(ListAlert(title: "\(name) can't get that build yet", message: "Try again in a few minutes."))
        }
        switch end.phase {
        case .done:
            if end.message.contains("missing") {
                return .alert(ListAlert(title: "\(name) needs a permission", message: "Allow it in the window Mirage shows on that Mac."))
            }
            return .quiet
        case .failed: return .alert(ListAlert(title: "\(name) didn't update", message: end.message))
        case .rolledBack: return .alert(ListAlert(title: "\(name) kept its previous version", message: end.message))
        case .unknown, .trial:
            return .alert(ListAlert(title: "\(name) is finishing its update", message: end.message))
        default: return .quiet
        }
    }
}

/// The viewer's own feed checks (`ViewerFeed`), once per platform, not per host: each Mac channel its paired hosts follow,
/// and the Linux host's builds when a Linux host is paired.
///
/// - When a list opens or the app comes forward (at most once a minute; phrz, 2026-11-21: that is when someone sees the
///   offer): the download URLs, which no API rate limit counts. GitHub's CDN can serve the previous head for a few minutes
///   after a publish, so a head older than the one kept is never taken.
/// - Hourly, and at launch: through the GitHub API (fresh), a channel read in the last 30-60 min (jittered) not read
///   again; a failure is quiet and backs off (5 min doubling to an hour). GitHub's unauthenticated API allows 60 requests
///   an hour per address, shared with the hosts there.
@MainActor
final class ViewerFeedCenter: ObservableObject {
    static let shared = ViewerFeedCenter()
    /// Bumped after a check that changed something: the lists reload.
    @Published private(set) var revision = 0
    var store: () -> Store? = { try? Store() }
    var feed = Feed()
    static let every: TimeInterval = 3600
    /// A channel is read again only after this (30-60 min, drawn per check).
    nonisolated static func freshFor() -> TimeInterval { TimeInterval.random(in: 1800...3600) }
    private var lastRun: Date?
    private var backoff: TimeInterval = 0
    private var loop: Task<Void, Never>?

    private var lastOpenCheck: Date?
    static let openCheckEvery: TimeInterval = 60

    /// A list appeared, or the app came forward (launch included).
    func nudge(now: Date = Date()) {
        if lastOpenCheck.map({ now.timeIntervalSince($0) >= Self.openCheckEvery || now < $0 }) ?? true {
            lastOpenCheck = now
            Task { await checkOpened(now: now) }
        }
        if loop == nil {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.checkAll()
                    let wait = (self?.backoff ?? 0) > 0 ? self!.backoff : Self.every
                    try? await Task.sleep(for: .seconds(wait * Double.random(in: 0.9...1.1)))
                }
            }
            return
        }
        if let l = lastRun, now.timeIntervalSince(l) < backoff { return }
        Task { await checkAll() }
    }

    /// The Mac channels the paired Macs follow (a Linux host's channel is its own platform's).
    static func channels(_ known: [String: Store.KnownHost]) -> Set<UpdateChannel> {
        Set(known.values.filter { !ViewerFeed.isLinux($0) }.compactMap { $0.hostChannel })
    }

    /// The list opened: each platform's head from the download URLs, kept when it verifies and is not older than the one kept.
    func checkOpened(now: Date = Date()) async {
        guard let store = store() else { return }
        let feed = self.feed
        let known = (try? store.knownHosts()) ?? [:]
        var changed = false
        for ch in Self.channels(known).union(ownChannels()).sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let (v, m, s) = try? await feed.checkDownload(ch, trust: ManifestTrust(), now: now) else { continue }
            let kept = ViewerFeed.verified(store.viewerFeed(), now: now)[ch]
            guard v.manifest.build >= (kept?.build ?? 0), store.viewerFeed()[ch]?.manifest != m else { continue }
            try? store.saveViewerFeed(.init(manifest: m, signatures: s, checked: now), channel: ch)
            changed = true
        }
        if known.values.contains(where: ViewerFeed.isLinux), let (v, m, s) = try? await feed.checkLinux(now: now) {
            let kept = ViewerFeed.verifiedLinux(store.viewerFeedLinux(), now: now)
            if v.manifest.build >= (kept?.build ?? 0), store.viewerFeedLinux()?.manifest != m {
                try? store.saveViewerFeedLinux(.init(manifest: m, signatures: s, checked: now))
                changed = true
            }
        }
        if changed { revision += 1 }
    }
    /// This device's own channel too (the Mac's own host, set by the Mac app), for the update card. None on iOS.
    var ownChannels: () -> Set<UpdateChannel> = { [] }

    /// Whether a channel last read at `checked` is read again now.
    nonisolated static func due(_ checked: Date?, now: Date, freshFor: TimeInterval = freshFor()) -> Bool {
        guard let c = checked else { return true }
        return now.timeIntervalSince(c) >= freshFor || now < c
    }

    /// Check for Updates…: this channel now, past the throttle; the error is the caller's to say.
    func checkNow(_ ch: UpdateChannel, now: Date = Date()) async throws -> Manifest {
        guard let store = store() else { throw MirageError.storage("no store") }
        let (v, _, m, s) = try await feed.checkWithBytes(ch, trust: ManifestTrust(), now: now)
        try store.saveViewerFeed(.init(manifest: m, signatures: s, checked: now), channel: ch)
        revision += 1
        return v.manifest
    }

    func checkAll(now: Date = Date()) async {
        lastRun = now
        guard let store = store() else { return }
        let feed = self.feed
        var failed = false, changed = false
        let read = store.viewerFeed()
        for ch in Self.channels((try? store.knownHosts()) ?? [:]).union(ownChannels()).sorted(by: { $0.rawValue < $1.rawValue }) {
            if !Self.due(read[ch]?.checked, now: now) { continue }
            do {
                let (_, _, m, s) = try await feed.checkWithBytes(ch, trust: ManifestTrust(), now: now)
                if store.viewerFeed()[ch]?.manifest != m { changed = true }
                try store.saveViewerFeed(.init(manifest: m, signatures: s, checked: now), channel: ch)
            } catch {
                failed = true   // quiet: the hosts' own reports still stand
            }
        }
        backoff = failed ? min(Self.every, max(300, backoff * 2)) : 0
        if changed { revision += 1 }
    }
}

// MARK: - This device's own update, as a card at the top of the device list (phrz, 2026-10-27)

/// The card's rules: this Mac's own Mirage (its host's report, with the viewer's verified feed for the channel it follows),
/// installed by its updater from the card. Remote hosts keep their row badges; no card for them. Not on iOS (DESIGN
/// §3.10 TODO): the app's build number there is TestFlight's upload time, so there is no feed build to compare.
enum OwnUpdateCard {
    /// How long Automatic gets to find a quiet moment before the card asks.
    static let automaticGrace: TimeInterval = 24 * 3600

    /// The build to offer: the newer of the host's report and the viewer's verified head for the channel, when newer than
    /// what runs, and (from the feed) when its macOS meets the build's minimum. `os`: nil skips that check (iOS).
    static func offered(running: MirageVersion?, reported: MirageVersion?, feed: Manifest?, os: OperatingSystemVersion? = ProcessInfo.processInfo.operatingSystemVersion) -> MirageVersion? {
        guard let running else { return nil }
        var best = reported.flatMap { $0.build > running.build ? $0 : nil }
        if let m = feed, m.build > running.build, m.build > (best?.build ?? 0) {
            let okOS = os.map { o in ViewerFeed.atLeast([o.majorVersion, o.minorVersion, o.patchVersion], ViewerFeed.parseOS(m.minOS) ?? [0]) } ?? true
            if okOS { best = m.mirageVersion }
        }
        return best
    }

    /// Shown: an offered build not dismissed, and under Automatic only once it has had 24 h (from when this device first saw
    /// the build) without installing it. Ask, or no policy known (iOS): at once.
    static func shouldShow(offered: MirageVersion?, policy: UpdatePolicy?, firstSeen: Date?, dismissedBuild: Int?, now: Date = Date()) -> Bool {
        guard let o = offered, dismissedBuild != o.build else { return false }
        if policy == .automatic { return firstSeen.map { now.timeIntervalSince($0) >= automaticGrace } ?? false }
        return true
    }

    /// What this device remembers: when it first saw each build, and the build whose card was closed.
    struct Memory {
        var defaults: UserDefaults = .standard
        static let seenKey = "ownUpdate.firstSeen", dismissedKey = "ownUpdate.dismissedBuild"
        /// When this build was first seen (now, the first time).
        func firstSeen(_ build: Int, now: Date = Date()) -> Date {
            var seen = (defaults.dictionary(forKey: Self.seenKey) as? [String: Double]) ?? [:]
            if let t = seen[String(build)] { return Date(timeIntervalSince1970: t) }
            seen = seen.filter { (Int($0.key) ?? 0) >= build - 50 }   // old builds go
            seen[String(build)] = now.timeIntervalSince1970
            defaults.set(seen, forKey: Self.seenKey)
            return now
        }
        var dismissedBuild: Int? { defaults.object(forKey: Self.dismissedKey) as? Int }
        /// Closed: until the next build.
        func dismiss(_ build: Int) { defaults.set(build, forKey: Self.dismissedKey) }
    }
}

/// The card: a subtle yellow tint (the update badge's yellow), rounded, at the top of the list. "Mirage 0.1 (499) is
/// available" with the action and a small close; while an update runs, its step; a failure, with the host's reason.
struct UpdateCardView: View {
    var title: String
    var action: String?
    var progress: String? = nil
    var failure: String? = nil
    var onAction: () -> Void = {}
    var onClose: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "arrow.up.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.black, .yellow)
                .font(.system(size: 22))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if let p = progress, !p.isEmpty { Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                if let f = failure { Text(f).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer(minLength: 8)
            if progress != nil {
                ProgressView().controlSize(.small)
            } else if let a = action {
                Button(a, action: onAction).buttonStyle(.borderedProminent).tint(.accentColor).controlSize(.small)
            }
            if progress == nil {
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.yellow.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.yellow.opacity(0.45)))
    }
}

/// Check for Updates… (the Mac app menu; phrz, 2026-10-27): what a fresh check found, and what the alert says.
enum UpdateCheckOutcome: Equatable {
    case upToDate(MirageVersion)
    /// `canUpdate`: this Mac's host can install it (not a development build or a test instance).
    case available(offered: MirageVersion, running: MirageVersion, canUpdate: Bool)
    /// No host on this Mac to install updates (none running, or none in this copy).
    case noHost
    case failed(String)

    /// From the host's fresh status (nil: no host answered) and the viewer's fresh feed read (or why it failed).
    static func decide(running: MirageVersion?, reported: MirageVersion?, canUpdate: Bool, feed: Manifest?, feedError: String?,
                       os: OperatingSystemVersion? = ProcessInfo.processInfo.operatingSystemVersion) -> UpdateCheckOutcome {
        guard let running else { return .noHost }
        if let o = OwnUpdateCard.offered(running: running, reported: reported, feed: feed, os: os) {
            return .available(offered: o, running: running, canUpdate: canUpdate)
        }
        if let e = feedError { return .failed(e) }
        return .upToDate(running)
    }

    struct Alert: Equatable {
        var title: String
        var message: String
        /// The buttons, the default first.
        var buttons: [String]
    }

    var alert: Alert {
        switch self {
        case .upToDate(let r):
            return Alert(title: "You're up to date", message: "Mirage \(r.display) is the newest version available.", buttons: ["OK"])
        case .available(let o, let r, true):
            return Alert(title: "Mirage \(o.display) is available", message: "You have Mirage \(r.display).", buttons: ["Update Now", "Later"])
        case .available(let o, let r, false):
            return Alert(title: "Mirage \(o.display) is available",
                         message: "You have Mirage \(r.display). This copy can't update itself: it is a development build or a test instance.",
                         buttons: ["OK"])
        case .noHost:
            return Alert(title: "Mirage can't update itself here",
                         message: "Mirage installs updates through its host on this Mac, which isn't running. Install Mirage with install-host.sh to get updates.",
                         buttons: ["OK"])
        case .failed(let why):
            return Alert(title: "Couldn't check for updates", message: Self.oneLine(why), buttons: ["OK"])
        }
    }

    /// The reason in one line, in words.
    static func oneLine(_ error: String) -> String {
        let e = error.lowercased()
        if e.contains("rate limit") { return "The update server is busy right now. Try again later." }
        if e.contains("offline") || e.contains("not connected") || e.contains("network connection") || e.contains("-1009") {
            return "This Mac seems to be offline."
        }
        if e.contains("timed out") || e.contains("-1001") { return "The update server didn't answer in time." }
        let first = error.split(whereSeparator: \.isNewline).first.map(String.init) ?? error
        return first.count > 160 ? String(first.prefix(157)) + "…" : first
    }
}
