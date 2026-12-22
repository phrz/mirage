import AppKit
import AVFoundation
import SwiftUI

/// macOS 27.3's System & App Protection Override (PrivacyPane.overridesProtections): no prompt, no dragging into the list,
/// and only the whole-Mac override lets the host post input, behind a warning with an OK per kind of access. This small
/// panel sits beside System Settings while the person goes through it: a loop of 27.3.1's own sheets (the asset
/// OverrideGuide, recorded with Mirage in them, the account name blanked) and the steps, the current one in step with the
/// video. It follows the Settings window, and closes once the host reports the grant (PermissionsWindow.update).
@MainActor
final class OverrideGuide: NSObject, NSWindowDelegate {
    static let steps = [
        "Click + and choose Mirage.",
        "Click Override System Protections.",
        "Click OK for each item, then Allow System & App Protection Override.",
        "Enter your password.",
    ]
    /// When each step starts in the video, in seconds.
    nonisolated static let stepStarts: [Double] = [0, 3.17, 5.03, 11.23]
    nonisolated static func step(at seconds: Double) -> Int { max(0, (stepStarts.lastIndex { $0 <= seconds }) ?? 0) }

    final class Model: ObservableObject { @Published var step = 0 }
    private let model = Model()
    private var panel: NSPanel?
    private var follow: Timer?
    private var placedOnce = false
    private var shownAt = Date.distantPast

    var isVisible: Bool { panel?.isVisible == true }

    func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 480),
                            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
            p.title = "Mirage"
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false          // System Settings is the active app the whole time
            p.becomesKeyOnlyIfNeeded = true
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            p.delegate = self
            p.contentViewController = NSHostingController(rootView: GuideView(model: model, video: Self.videoURL()))
            p.setContentSize(p.contentViewController?.view.fittingSize ?? p.frame.size)
            panel = p
        }
        placedOnce = false
        shownAt = Date()
        place()
        follow?.invalidate()
        follow = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
    }

    /// Gone with its player (the next show builds it again).
    func close() { panel?.close() }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            follow?.invalidate(); follow = nil
            panel?.contentViewController = nil
            panel = nil
        }
    }

    /// Beside the Settings window (right, else left, else over its right edge), top edges level; until Settings shows a
    /// window (it opens a moment after Allow), nowhere, and after two seconds without one, at the screen's right.
    private func place() {
        guard let p = panel else { return }
        let size = p.frame.size
        guard let s = Self.settingsFrame() else {
            if !placedOnce, Date().timeIntervalSince(shownAt) > 2, let screen = NSScreen.main {
                let v = screen.visibleFrame
                p.setFrameOrigin(NSPoint(x: v.maxX - size.width - 20, y: v.maxY - size.height - 20))
                p.orderFrontRegardless(); placedOnce = true
            }
            return
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: s.midX, y: s.midY)) } ?? NSScreen.main
        guard let v = screen?.visibleFrame else { return }
        var x = s.maxX + 12
        if x + size.width > v.maxX { x = s.minX - 12 - size.width }
        if x < v.minX { x = v.maxX - size.width - 12 }
        let y = min(max(s.maxY - size.height, v.minY), v.maxY - size.height)
        let origin = NSPoint(x: x.rounded(), y: y.rounded())
        if p.frame.origin != origin { p.setFrameOrigin(origin) }
        if !p.isVisible { p.orderFrontRegardless() }
        placedOnce = true
    }

    /// System Settings' main window, in AppKit's coordinates (the window list needs no permission for bounds).
    static func settingsFrame() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let frames = list.compactMap { w -> CGRect? in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.width > 200, r.height > 200 else { return nil }
            return r
        }
        guard let r = frames.max(by: { $0.width * $0.height < $1.width * $1.height }),
              let primary = NSScreen.screens.first?.frame else { return nil }
        return CGRect(x: r.minX, y: primary.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// The asset, as a file AVPlayer can open (written once per build to Caches).
    static func videoURL() -> URL? {
        guard let data = NSDataAsset(name: "OverrideGuide")?.data,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("com.paulherz.mirage", isDirectory: true)
        let url = dir.appendingPathComponent("OverrideGuide-\(data.count).mp4")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        }
        return url
    }
}

private struct GuideView: View {
    @ObservedObject var model: OverrideGuide.Model
    let video: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let video {
                LoopingVideo(url: video) { model.step = OverrideGuide.step(at: $0) }
                    .aspectRatio(1040.0 / 934.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(OverrideGuide.steps.enumerated()), id: \.offset) { i, text in
                    let current = video != nil && i == model.step
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "\(i + 1).circle.fill")
                            .foregroundStyle(current ? Color.accentColor : Color.secondary)
                        Text(text)
                            .fontWeight(current ? .semibold : .regular)
                            .foregroundStyle(current ? Color.primary : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

/// A muted loop, reporting its time so the steps can follow.
private struct LoopingVideo: NSViewRepresentable {
    let url: URL
    let onTime: (Double) -> Void

    final class PlayerView: NSView {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        var observer: Any?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let l = AVPlayerLayer(player: player)
            l.videoGravity = .resizeAspect
            layer = l
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { if let observer { player.removeTimeObserver(observer) } }
    }

    func makeNSView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.player.isMuted = true
        v.looper = AVPlayerLooper(player: v.player, templateItem: AVPlayerItem(url: url))
        let report = onTime
        v.observer = v.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { t in
            report(t.seconds)
        }
        v.player.play()
        return v
    }

    func updateNSView(_ nsView: PlayerView, context: Context) {}

    static func dismantleNSView(_ nsView: PlayerView, coordinator: ()) {
        nsView.player.pause()
        if let o = nsView.observer { nsView.player.removeTimeObserver(o); nsView.observer = nil }
    }
}
