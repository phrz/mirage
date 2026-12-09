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
