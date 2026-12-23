import XCTest
@testable import MirageUpdater

final class CommandLinkTests: XCTestCase {
    func testRepairLinksInFirstWritableFolderOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CommandLink-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let locked = root.appendingPathComponent("usr-local-bin"), brew = root.appendingPathComponent("homebrew-bin")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.createDirectory(at: brew, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let target = root.appendingPathComponent("miraged")
        try Data().write(to: target)
        let folders = [locked.path, root.appendingPathComponent("missing").path, brew.path]

        let link = CommandLink.repair(target: target, folders: folders)
        XCTAssertEqual(link, brew.appendingPathComponent("mirage-host").path)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link!), target.path)
        XCTAssertNil(CommandLink.repair(target: target, folders: folders), "a working link is left alone")

        // A dangling link (the app moved) is replaced.
        try fm.removeItem(atPath: link!)
        try fm.createSymbolicLink(atPath: link!, withDestinationPath: root.appendingPathComponent("gone").path)
        XCTAssertEqual(CommandLink.repair(target: target, folders: folders), link)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link!), target.path)
    }
}
