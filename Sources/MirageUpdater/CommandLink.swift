import Foundation

/// `mirage-host` on the PATH: a link to the installed bundle's host, so `mirage-host pair` works in a terminal and updates
/// keep it current. install-host.sh makes it (with sudo when it must); a Mac installed before it, or updated since, gets it
/// from the host at start, in the first PATH folder it may write without a password.
public enum CommandLink {
    public static let name = "mirage-host"
    /// Where it goes, in order: the usual place, then Homebrew's (on the PATH where Homebrew is, and the user's own).
    public static let folders = ["/usr/local/bin", "/opt/homebrew/bin"]

    /// Links `target` as `mirage-host` unless one of `folders` already has a working one. Returns the link made, if any.
    @discardableResult
    public static func repair(target: URL, folders: [String] = folders, fileManager fm: FileManager = .default) -> String? {
        let links = folders.map { ($0 as NSString).appendingPathComponent(name) }
        // A working one anywhere (fileExists follows the link) is enough: install-host.sh's, or one the person made.
        if links.contains(where: { fm.fileExists(atPath: $0) }) { return nil }
        for (folder, link) in zip(folders, links) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: folder) else { continue }
            try? fm.removeItem(atPath: link)  // a dangling link to a moved app
            if (try? fm.createSymbolicLink(atPath: link, withDestinationPath: target.path)) != nil { return link }
        }
        return nil
    }
}
