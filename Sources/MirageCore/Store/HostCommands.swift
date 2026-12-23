import Foundation

/// `mirage-host pair`, `devices` and `revoke`, the same on Mac and Linux: each host's command line only picks the store
/// (and, on Linux, the addresses to show).
public enum HostCommands {
    /// Prints a one-time code, then waits: the Allow/Deny for a device using it is asked here, in this terminal (see
    /// HostSession.askPairTerminal). Returns the exit code.
    public static func pair(store: Store, timeout: Int, addresses: [String] = []) async throws -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        let code = PairingCode.generate()
        let pending = Store.PendingPairing(code: code, expiresAt: Date().addingTimeInterval(TimeInterval(timeout)))
        try store.setPendingPairing(pending)
        let others = addresses.dropFirst()
        print("""

            Pairing code:  \(code.prefix(3)) \(code.suffix(3))

            On the other device, in Mirage: click +, enter \(addresses.first ?? DeviceNames.current()) and this code.
            \(others.isEmpty ? "" : "Other addresses of this computer: \(others.joined(separator: ", "))\n")\
            Valid for \(max(1, timeout / 60)) minutes, one attempt. Waiting…
            """)
        let deadline = Date().addingTimeInterval(TimeInterval(timeout) + 65)
        while Date() < deadline {
            if let q = try store.takePairingConfirmRequest(attemptID: pending.attemptID) {
                print("\n\(q.deviceName) wants to pair with this computer (key \(q.deviceID.prefix(16))…). Allow? [y/N] ", terminator: "")
                let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
                try store.setPairingDecision(attemptID: pending.attemptID, allow: answer == "y" || answer == "yes")
            }
            if let r = try store.takePairingResult(attemptID: pending.attemptID) {
                print(r.ok ? "✓ \(r.message)" : "✗ \(r.message)")
                return r.ok ? 0 : 1
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        store.remove("pending-pair.json")
        print("✗ timed out, code expired")
        return 1
    }

    /// `mirage-host pair --ssh --device <id>`, run by a viewer over SSH (its "Pair over SSH"): signing in over SSH already
    /// proves the person owns this computer, so nothing is typed or asked. A one-time password (128 bits, not a 6-digit
    /// code) goes back over SSH with this host's key, which the viewer pins; the pairing itself is the usual CPace exchange
    /// over QUIC, and only the device whose id the viewer sent is allowed. Lines go to `emit` (stdout, or the Linux service's
    /// socket), each `SSHPairLine.prefix` + JSON, so a shell's own output around them is ignored. Returns the exit code.
    public static func sshPair(store: Store, deviceID: String, hostName: String, port: UInt16 = Mirage.defaultPort,
                               addresses: [String] = [], timeout: Int = 120, emit: (String) -> Void) async throws -> Int32 {
        let identity = try store.identity(role: "host", name: hostName)
        var rng = SystemRandomNumberGenerator()
        let password = Base64URL.encode(Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &rng) }))
        let pending = Store.PendingPairing(code: password, expiresAt: Date().addingTimeInterval(TimeInterval(timeout)))
        try store.setPendingPairing(pending)
        let offer = SSHPairOffer(password: password, hostName: hostName, port: port,
                                 key: Base64URL.encode(PairingLink.keyHash(forPublicKey: identity.publicKey)), addresses: addresses)
        emit(SSHPairLine.encode(offer))
        let deadline = Date().addingTimeInterval(TimeInterval(timeout) + 65)
        while Date() < deadline {
            if let q = try store.takePairingConfirmRequest(attemptID: pending.attemptID) {
                try store.setPairingDecision(attemptID: pending.attemptID, allow: q.deviceID == deviceID)
            }
            if let r = try store.takePairingResult(attemptID: pending.attemptID) {
                emit(SSHPairLine.encode(SSHPairResult(ok: r.ok, message: r.message)))
                return r.ok ? 0 : 1
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        _ = try? store.consumePendingPairing()   // never used: gone
        emit(SSHPairLine.encode(SSHPairResult(ok: false, message: "timed out")))
        return 1
    }

    public static func devices(store: Store) throws {
        let list = try store.authorizedDevices()
        if list.isEmpty { print("no paired devices"); return }
        let f = ISO8601DateFormatter()
        for d in list { print("\(d.id.prefix(12))  \(f.string(from: d.pairedAt))  \(d.name)") }
    }

    /// Returns the exit code.
    public static func revoke(store: Store, idPrefix: String) throws -> Int32 {
        let removed = try store.revoke(idPrefix: idPrefix)
        if removed.isEmpty { print("no device matches \(idPrefix)"); return 1 }
        for d in removed { print("revoked \(d.name) (\(d.id.prefix(12)))") }
        return 0
    }
}

/// What `pair --ssh` sends back first: the one-time password, and the host's key (SHA-256, base64url) the viewer pins.
public struct SSHPairOffer: Codable, Equatable, Sendable {
    public var password: String
    public var hostName: String
    public var port: UInt16
    public var key: String
    public var addresses: [String]
    public init(password: String, hostName: String, port: UInt16, key: String, addresses: [String]) {
        self.password = password; self.hostName = hostName; self.port = port; self.key = key; self.addresses = addresses
    }
    public var keyHash: Data? { Base64URL.decode(key).flatMap { $0.count == 32 ? $0 : nil } }
}

/// How the pairing ended, on the host's side.
public struct SSHPairResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var message: String
    public init(ok: Bool, message: String) { self.ok = ok; self.message = message }
}

/// One line of `pair --ssh` output: a prefix, then JSON.
public enum SSHPairLine {
    public static let prefix = "mirage-pair "
    public static func encode<T: Encodable>(_ v: T) -> String {
        prefix + String(decoding: (try? JSONEncoder().encode(v)) ?? Data("{}".utf8), as: UTF8.self)
    }
    public static func decode<T: Decodable>(_ type: T.Type, _ line: String) -> T? {
        guard let r = line.range(of: prefix) else { return nil }
        return try? JSONDecoder().decode(type, from: Data(line[r.upperBound...].utf8))
    }
}
