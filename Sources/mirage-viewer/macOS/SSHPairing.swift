import Foundation
import MirageCore

/// Pair over SSH (Add a Mac › SSH): signing in to the host with the person's own SSH setup proves they own it, so no code
/// is typed and nothing is asked there. `ssh` runs only when the person presses Pair (no probing), with their config
/// (~/.ssh/config: user, port, jump hosts, 1Password's agent) and BatchMode, so it never asks for a password or trusts an
/// unknown host key. Over it `mirage-host pair --ssh` hands back a one-time password and the host's key; the pairing is the
/// usual CPace exchange over QUIC, pinned to that key, and the host allows only this device's id.
enum SSHPairing {
    static let ssh = "/usr/bin/ssh"

    /// The host names in the person's SSH config (no patterns), for the field's suggestions. Reads files only.
    static func configHosts(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let dir = home.appendingPathComponent(".ssh")
        var seen = Set<String>(), out: [String] = [], files = [dir.appendingPathComponent("config").path], read = Set<String>()
        while let f = files.first {
            files.removeFirst()
            guard read.insert(f).inserted, let text = try? String(contentsOfFile: f, encoding: .utf8) else { continue }
            let (hosts, includes) = parseConfig(text)
            for h in hosts where seen.insert(h).inserted { out.append(h) }
            for pattern in includes {
                let p = pattern.hasPrefix("~/") ? home.path + pattern.dropFirst() : pattern.hasPrefix("/") ? pattern : dir.path + "/" + pattern
                files += expand(p)
            }
        }
        return out
    }

    /// `Host` names (patterns and negations left out) and `Include` arguments, in order.
    static func parseConfig(_ text: String) -> (hosts: [String], includes: [String]) {
        var hosts: [String] = [], includes: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard let key = parts.first?.lowercased(), parts.count > 1 else { continue }
            if key == "host" { hosts += parts.dropFirst().filter { !$0.contains(where: { "*?!".contains($0) }) } }
            if key == "include" { includes += parts.dropFirst() }
        }
        return (hosts, includes)
    }

    private static func expand(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }

    /// Where `destination` really goes, as `ssh -G` resolves the config (no connection): the address QUIC uses after.
    static func resolvedHost(_ destination: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ssh)
        p.arguments = ["-G", destination]
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return destination }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("hostname ") {
            let h = line.dropFirst("hostname ".count).trimmingCharacters(in: .whitespaces)
            if !h.isEmpty { return h }
        }
        return destination
    }

    /// The command the host runs: `mirage-host` wherever it is (a non-login SSH shell may not have it on its PATH).
    static func remoteCommand(deviceID: String) -> String {
        let id = deviceID.filter { $0.isHexDigit }
        let candidates = "mirage-host /usr/local/bin/mirage-host /opt/homebrew/bin/mirage-host /Applications/Mirage.app/Contents/MacOS/miraged"
        return "sh -c 'for p in \(candidates); do if command -v \"$p\" >/dev/null 2>&1; then exec \"$p\" pair --ssh --device \(id); fi; done; exit 127'"
    }

    /// What went wrong, in words the person recognises, from ssh's exit and its last lines.
    static func reason(destination: String, status: Int32, stderr: String) -> String {
        let e = stderr.lowercased()
        if e.contains("host key verification failed") { return "\(destination)'s SSH host key isn't known yet: connect to it once with ssh in Terminal" }
        if e.contains("permission denied") || e.contains("too many authentication failures") { return "SSH couldn't sign in to \(destination) without a password" }
        if e.contains("could not resolve") || e.contains("timed out") || e.contains("refused") || e.contains("no route") { return "\(destination) couldn't be reached over SSH" }
        if e.contains("unknown option") || e.contains("unexpected argument") { return "\(destination) needs a newer Mirage" }
        if status == 127 { return "Mirage isn't installed on \(destination)" }
        let last = stderr.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces)
        return last.flatMap { $0.isEmpty ? nil : $0 } ?? "SSH to \(destination) ended (\(status))"
    }

    /// One `pair --ssh` over SSH: `offer()` waits for the host's offer; `close()` ends ssh.
    final class Session: @unchecked Sendable {
        private let process = Process()
        private let lock = NSLock()
        private var outBuffer = Data(), errText = ""
        private var offerValue: SSHPairOffer?, failure: String?, waiter: CheckedContinuation<SSHPairOffer, Error>?
        let destination: String

        init(destination: String, deviceID: String) {
            self.destination = destination
            process.executableURL = URL(fileURLWithPath: SSHPairing.ssh)
            process.arguments = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", destination, SSHPairing.remoteCommand(deviceID: deviceID)]
        }

        func start() throws {
            let out = Pipe(), err = Pipe()
            process.standardOutput = out; process.standardError = err; process.standardInput = FileHandle.nullDevice
            out.fileHandleForReading.readabilityHandler = { [weak self] h in self?.output(h.availableData) }
            err.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard !d.isEmpty else { return }
                self?.lock.withLock { self?.errText += String(decoding: d, as: UTF8.self) }
            }
            process.terminationHandler = { [weak self] p in
                guard let self else { return }
                Thread.sleep(forTimeInterval: 0.1)   // the pipes' last bytes
                let why = self.lock.withLock { self.failure ?? SSHPairing.reason(destination: self.destination, status: p.terminationStatus, stderr: self.errText) }
                self.finish(.failure(MirageError.pairingFailed(why)))
            }
            try process.run()
        }

        private func output(_ d: Data) {
            guard !d.isEmpty else { return }
            var lines: [String] = []
            lock.withLock {
                outBuffer.append(d)
                while let nl = outBuffer.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: outBuffer[outBuffer.startIndex..<nl], as: UTF8.self))
                    outBuffer.removeSubrange(outBuffer.startIndex...nl)
                }
            }
            for line in lines {
                if let o = SSHPairLine.decode(SSHPairOffer.self, line) { finish(.success(o)) }
                else if let r = SSHPairLine.decode(SSHPairResult.self, line), !r.ok { lock.withLock { failure = r.message } }
            }
        }

        private func finish(_ r: Result<SSHPairOffer, Error>) {
            let k: CheckedContinuation<SSHPairOffer, Error>? = lock.withLock {
                if case .success(let o) = r, offerValue == nil { offerValue = o }
                if case .failure(let e) = r, offerValue == nil, failure == nil { failure = (e as? MirageError).map(HostPairing.reason) }
                defer { waiter = nil }
                return waiter
            }
            k?.resume(with: r)
        }

        func offer() async throws -> SSHPairOffer {
            try await withCheckedThrowingContinuation { k in
                let ready: Result<SSHPairOffer, Error>? = lock.withLock {
                    if let o = offerValue { return .success(o) }
                    if let f = failure { return .failure(MirageError.pairingFailed(f)) }
                    waiter = k
                    return nil
                }
                if let ready { k.resume(with: ready) }
            }
        }

        func close() { if process.isRunning { process.terminate() } }
    }

    /// The pairing for Add a Mac › SSH, recorded under `alias` (the address `ssh -G` resolved).
    static func run(destination: String, alias: String) -> HostPairing.Run {
        return { awaiting in
            let identity = try ViewerCredentials.clientIdentity(store: try Store())
            let session = Session(destination: destination, deviceID: identity.id)
            defer { session.close() }
            try session.start()
            let offer = try await session.offer()
            guard let key = offer.keyHash else { throw MirageError.pairingFailed("\(destination) sent no key") }
            // The host allows this device by its id: no question there, so nothing to wait for but the exchange.
            return try await HostPairing.run(host: alias, port: offer.port, alias: alias, code: nil, link: nil,
                                             password: (offer.password, key))(awaiting)
        }
    }
}
