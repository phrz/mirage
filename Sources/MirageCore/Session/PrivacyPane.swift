import Foundation

/// The System Settings panes a host Mac's grants live in, named as that Mac's System Settings shows them. macOS 27 renamed
/// Privacy & Security → Accessibility to "Device Control and Data Access" (its SecurityPrivacyExtension's "ACCESSIBILITY"
/// string, checked on 27.0.1); macOS 27.3 renamed it again, to "System & App Protection Override" (checked on 27.3.1), and
/// changed how an app gets in (`overridesProtections`). Screen & System Audio Recording kept its name (since macOS 15).
public enum PrivacyPane {
    public static let screenRecording = "Screen & System Audio Recording"

    public static func accessibility(osMajor: Int = current.majorVersion, osMinor: Int = current.minorVersion) -> String {
        if overridesProtections(osMajor: osMajor, osMinor: osMinor) { return "System & App Protection Override" }
        return osMajor >= 27 ? "Device Control and Data Access" : "Accessibility"
    }

    /// macOS 27.3 and later: asking for the grant shows no prompt; the app is only offered under the list's + (Recently
    /// Requested), and only "Override System Protections" (the whole Mac) lets it post input, behind a warning with an OK
    /// for each kind of access, then the password. Choosing apps one by one leaves input blocked.
    public static func overridesProtections(osMajor: Int = current.majorVersion, osMinor: Int = current.minorVersion) -> Bool {
        osMajor > 27 || (osMajor == 27 && osMinor >= 3)
    }

    /// "System Settings → Privacy & Security → <pane>".
    public static func path(_ pane: String) -> String { "System Settings → Privacy & Security → \(pane)" }

    @usableFromInline static var current: OperatingSystemVersion { ProcessInfo.processInfo.operatingSystemVersion }
}
