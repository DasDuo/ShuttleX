import Foundation

enum HostValidation {
    /// Whitespace, control characters and shell metacharacters that must never
    /// appear in a connection target (host, IP, user). Real values don't use them.
    ///
    /// This is defense-in-depth only — the actual injection guard is `Shell.quote`,
    /// which single-quotes every target when the `ssh` command is built. Square
    /// brackets are therefore deliberately *allowed*: they carry no shell risk once
    /// quoted, and they're legitimate IPv6 syntax, e.g. `[2001:db8::1]`.
    static let unsafeCharacters: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.formUnion(.controlCharacters)
        set.formUnion(CharacterSet(charactersIn: ";|&$`<>(){}!*?\\\"'#~,"))
        return set
    }()

    static func isSafe(_ value: String) -> Bool {
        value.rangeOfCharacter(from: unsafeCharacters) == nil
    }

    /// A value handed to `ssh` as the destination or the login name.
    ///
    /// On top of the character rules it must not *look like an option*: `ssh`
    /// reads a leading `-` as a flag, and shell-quoting does not prevent that —
    /// quoting protects the shell, not ssh's own argument parsing. A host of
    /// `-oProxyCommand=…` would otherwise run a local command. The `ssh` calls
    /// also pass `--` before the target; this is the second lock on that door.
    ///
    /// `-` stays legal *inside* a value, because real hostnames contain it.
    static func isSafeTarget(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("-") && isSafe(value)
    }
}
