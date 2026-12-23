#if os(macOS)
import XCTest
@testable import mirage_viewer

final class SSHPairingTests: XCTestCase {
    func testConfigHostsSkipPatternsAndFollowIncludes() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let ssh = home.appendingPathComponent(".ssh"), d = ssh.appendingPathComponent("config.d")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try """
        Include config.d/*
        # Host commented
        Host bigrig mac-daddy
          User phrz
        Host *.lan !secret
        Host=big-mac
        Host *
          IdentityAgent "~/op.sock"
        """.write(to: ssh.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "Host vps bigrig\n".write(to: d.appendingPathComponent("extra"), atomically: true, encoding: .utf8)
        XCTAssertEqual(SSHPairing.configHosts(home: home), ["bigrig", "mac-daddy", "big-mac", "vps"])
    }

    func testRemoteCommandFindsTheHostAndPassesOnlyTheID() {
        let c = SSHPairing.remoteCommand(deviceID: "abc123'; rm -rf ~")
        XCTAssertTrue(c.contains("--device abc123f;"), c)   // hex digits only
        XCTAssertFalse(c.contains("rm -rf"))
        XCTAssertTrue(c.contains("/opt/homebrew/bin/mirage-host"))
        XCTAssertTrue(c.contains("/Applications/Mirage.app/Contents/MacOS/miraged"))
    }

    func testReasonsSaySomethingThePersonRecognises() {
        XCTAssertEqual(SSHPairing.reason(destination: "bigrig", status: 255, stderr: "phrz@bigrig: Permission denied (publickey).\n"),
                       "SSH couldn't sign in to bigrig without a password")
        XCTAssertEqual(SSHPairing.reason(destination: "bigrig", status: 255, stderr: "Host key verification failed.\n"),
                       "bigrig's SSH host key isn't known yet: connect to it once with ssh in Terminal")
        XCTAssertEqual(SSHPairing.reason(destination: "x", status: 255, stderr: "ssh: connect to host x port 22: Operation timed out\n"),
                       "x couldn't be reached over SSH")
        XCTAssertEqual(SSHPairing.reason(destination: "x", status: 127, stderr: ""), "Mirage isn't installed on x")
        XCTAssertEqual(SSHPairing.reason(destination: "x", status: 64, stderr: "Error: Unknown option '--ssh'\n"), "x needs a newer Mirage")
    }
}
#endif
