import Foundation

/// Loads servers from a dedicated JSON file (~/.config/shuttlex/servers.json).
enum JSONHostStore {
    struct File: Codable {
        var groups: [Group]?
        var hosts: [Entry]?
    }

    struct Group: Codable {
        var name: String
        var hosts: [Entry]
    }

    struct Entry: Codable, Identifiable {
        /// In-memory identity (not persisted) so duplicate-named entries stay distinct
        /// in the editor. Regenerated on load; never written to JSON.
        var id = UUID()
        var name: String
        var host: String?
        var user: String?
        var port: Int?
        /// A raw command run verbatim (overrides host/user/port) — e.g. jump hosts.
        var command: String?
        /// A command to run on the server, built on top of host/user/port (gets a TTY).
        var remoteCommand: String?
        /// User-pinned favorite (written only when true, so the JSON stays clean).
        var favorite: Bool?
        /// Optional free-form tags (written only when non-empty).
        var tags: [String]?

        private enum CodingKeys: String, CodingKey {
            case name, host, user, port, command, remoteCommand, favorite, tags
        }
    }

    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/shuttlex/servers.json")

    static func load(from url: URL, defaultUser: String = "") throws -> [HostGroup] {
        try decode(Data(contentsOf: url), defaultUser: defaultUser)
    }

    /// Builds groups from raw JSON. `allowCommands: false` strips the `command`
    /// and `remoteCommand` fields — used for remote sources, which provide
    /// inventory only (groups/names/host/port) and never executable commands.
    static func decode(_ data: Data, defaultUser: String = "", allowCommands: Bool = true,
                       userOverrides: [String: String] = [:], favoriteKeys: Set<String> = []) throws -> [HostGroup] {
        let file = try JSONDecoder().decode(File.self, from: data)

        // Merge groups that share a name (e.g. from hand-edited JSON) so group
        // names stay unique — otherwise they'd collide as SwiftUI identities and
        // share expand/collapse state. First-seen order is preserved.
        var order: [String] = []
        var hostsByName: [String: [SSHHost]] = [:]
        func add(_ name: String, _ hosts: [SSHHost]) {
            if hostsByName[name] == nil { order.append(name) }
            hostsByName[name, default: []].append(contentsOf: hosts)
        }

        // Entries that can't be turned into a safe command are dropped; say so
        // in the log rather than letting a server quietly vanish from the menu.
        var rejected = 0
        func build(_ entries: [Entry]) -> [SSHHost] {
            entries.compactMap { entry in
                let host = makeHost(entry, defaultUser: defaultUser, allowCommands: allowCommands,
                                    userOverrides: userOverrides, favoriteKeys: favoriteKeys)
                if host == nil { rejected += 1 }
                return host
            }
        }

        if let ungrouped = file.hosts, !ungrouped.isEmpty {
            add("Servers", build(ungrouped))
        }
        for group in file.groups ?? [] {
            add(group.name, build(group.hosts))
        }
        if rejected > 0 {
            panelLog.notice("dropped \(rejected, privacy: .public) entr\(rejected == 1 ? "y" : "ies", privacy: .public) with an unusable host, user or port")
        }
        return order.map { HostGroup(name: $0, hosts: hostsByName[$0]!) }
    }

    /// Resolves the effective login user: a local `override` wins, then an
    /// entry's own user, then the global `defaultUser`; if none is set, none.
    private static func effectiveUser(_ entry: Entry, defaultUser: String, override: String?) -> String? {
        if let over = override?.trimmingCharacters(in: .whitespaces), !over.isEmpty { return over }
        if let own = entry.user?.trimmingCharacters(in: .whitespaces), !own.isEmpty { return own }
        let fallback = defaultUser.trimmingCharacters(in: .whitespaces)
        return fallback.isEmpty ? nil : fallback
    }

    /// `nil` when the entry can't be turned into a safe `ssh` invocation —
    /// see the validation below. Callers drop those entries.
    private static func makeHost(_ entry: Entry, defaultUser: String = "", allowCommands: Bool = true,
                                 userOverrides: [String: String] = [:], favoriteKeys: Set<String> = []) -> SSHHost? {
        let tags = entry.tags ?? []
        // A raw command takes over completely — but never from a remote source.
        if allowCommands, let command = entry.command, !command.isEmpty {
            return SSHHost(name: entry.name, detail: command, command: command,
                           favorite: entry.favorite ?? false, tags: tags)
        }

        let host = entry.host ?? entry.name
        let serverKey = RemoteUserOverrides.key(host: host, port: entry.port)
        let override = userOverrides[serverKey]
        // A favorite comes from the JSON entry (local source) or the local
        // per-person favorites set (remote source).
        let favorite = (entry.favorite ?? false) || favoriteKeys.contains(serverKey)
        let user = effectiveUser(entry, defaultUser: defaultUser, override: override)

        // Validate here, not just in the editor: a hand-edited file and above
        // all a remote inventory never pass through the editor's checks. Host
        // and login name end up in the terminal's input stream, so a control
        // character or a leading `-` in them is not survivable — drop the entry
        // rather than build a command we can't vouch for.
        guard HostValidation.isSafeTarget(host) else { return nil }
        if let user, !HostValidation.isSafeTarget(user) { return nil }
        if let port = entry.port, !(1...65535).contains(port) { return nil }

        let target = user.map { "\($0)@\(host)" } ?? host
        let remote = allowCommands ? entry.remoteCommand.flatMap { $0.isEmpty ? nil : $0 } : nil

        // Build `ssh [-t] [-p port] -- user@host [remote-command]`. Everything
        // is shell-quoted so values can't inject shell commands, and `--` ends
        // ssh's own option parsing so a target can never become a flag.
        var parts = ["ssh"]
        if remote != nil { parts.append("-t") } // TTY, so interactive tools (htop) work
        if let port = entry.port, port != 22 { parts.append("-p"); parts.append(String(port)) }
        parts.append("--")
        parts.append(Shell.quote(target))
        if let remote { parts.append(Shell.quote(remote)) }

        let detail = remote.map { "\(target): \($0)" } ?? target
        return SSHHost(name: entry.name, detail: detail, command: parts.joined(separator: " "),
                       favorite: favorite, favoriteKey: serverKey, tags: tags)
    }

    // MARK: - Error messages

    /// Turns a decoding failure into something a person can act on.
    ///
    /// Foundation's own wording names neither the field nor where it sits
    /// ("The data couldn't be read because it is missing."), which is no help
    /// at all when hand-editing a file. A `DecodingError` does carry the coding
    /// path and the offending key, so say those out loud. Syntax errors are the
    /// exception: neither JSONDecoder nor JSONSerialization reports a line or
    /// column, so point at the editor instead of pretending to know more.
    /// `syntaxHint` is appended to syntax errors only — the file source can
    /// point at the editor, a remote URL can't.
    static func describe(_ error: Error, syntaxHint: String? = nil) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        switch decoding {
        case .keyNotFound(let key, let context):
            return "\(place(context.codingPath)) is missing the field “\(key.stringValue)”."
        case .typeMismatch(_, let context):
            return "\(place(context.codingPath)) has the wrong type (text values need quotes around them)."
        case .valueNotFound(_, let context):
            return "\(place(context.codingPath)) is empty (null); give it a value or remove the field."
        case .dataCorrupted(let context):
            // Foundation's own wording is only "The given data was not valid
            // JSON." — but the underlying NSError usually does name a line and
            // column, so dig that out instead of leaving people to hunt.
            var base = "not valid JSON"
            if let underlying = context.underlyingError as NSError?,
               let detail = underlying.userInfo["NSDebugDescription"] as? String,
               !detail.isEmpty {
                base += ": \(detail.prefix(1).lowercased())\(detail.dropFirst())"
            } else {
                base += "; look for a missing bracket, quote or comma."
            }
            return syntaxHint.map { "\(base) \($0)" } ?? base
        @unknown default:
            return error.localizedDescription
        }
    }

    /// `groups[0].hosts[2]` style location, or a plain words fallback at the top
    /// level where there is no path to print.
    private static func place(_ codingPath: [CodingKey]) -> String {
        var text = ""
        for key in codingPath {
            if let index = key.intValue {
                text += "[\(index)]"
            } else {
                text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
        return text.isEmpty ? "The file" : "“\(text)”"
    }

    /// Writes the JSON file nicely formatted. By default it snapshots the previous
    /// version first; pass `snapshot: false` for trivial changes (e.g. toggling a favorite).
    static func write(_ file: File, to url: URL, snapshot: Bool = true) throws {
        if snapshot { snapshotIfChanged(url) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(file)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    /// Returns a copy of `file` with the favorite flag flipped on the entry that
    /// produces `host` (matched by the built command + name). `true` is stored as
    /// `true`, un-favoriting clears the field so the JSON stays clean.
    static func togglingFavorite(in file: File, host: SSHHost, defaultUser: String = "") -> File {
        func flip(_ entries: [Entry]) -> [Entry] {
            entries.map { entry in
                guard makeHost(entry, defaultUser: defaultUser)?.id == host.id else { return entry }
                var copy = entry
                copy.favorite = (entry.favorite == true) ? nil : true
                return copy
            }
        }
        var result = file
        result.hosts = file.hosts.map(flip)
        result.groups = file.groups?.map { group in
            var copy = group
            copy.hosts = flip(group.hosts)
            return copy
        }
        return result
    }

    // MARK: - Backup history

    private static let backupStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        // Millisecond resolution so two snapshots in the same second (e.g. the
        // pre- and post-import archives) don't collide on one filename.
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// Archives the current file next to it (e.g. `servers.backup-20260614-101530-123.json`)
    /// whenever its content differs from the newest existing backup, keeping `keep` versions.
    static func snapshotIfChanged(_ url: URL, keep: Int = 3) {
        guard let data = try? Data(contentsOf: url) else { return }
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "bak" : url.pathExtension

        let existing = backups(in: directory, base: base, ext: ext)
        if let newest = existing.first, (try? Data(contentsOf: newest)) == data { return }

        let stamp = backupStampFormatter.string(from: Date())
        var destination = directory.appendingPathComponent("\(base).backup-\(stamp).\(ext)")
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(base).backup-\(stamp)-\(counter).\(ext)")
            counter += 1
        }
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            NSLog("ShuttleX: backup write failed at \(destination.path): \(error.localizedDescription)")
            return
        }

        for old in backups(in: directory, base: base, ext: ext).dropFirst(keep) {
            do {
                try FileManager.default.removeItem(at: old)
            } catch {
                NSLog("ShuttleX: backup prune failed for \(old.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    /// Backup files for `base.ext` in `directory`, newest first (by modification date).
    static func backups(in directory: URL, base: String, ext: String) -> [URL] {
        let prefix = "\(base).backup-"
        let suffix = ".\(ext)"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let urls = names
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
            .map { directory.appendingPathComponent($0) }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return urls.sorted { a, b in
            let (da, db) = (modified(a), modified(b))
            return da != db ? da > db : a.lastPathComponent > b.lastPathComponent
        }
    }

    /// Loads the raw file (for merging); if it's missing, returns an empty structure.
    static func loadFile(from url: URL) -> File {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else {
            return File(groups: [], hosts: nil)
        }
        return file
    }

    /// Merges imported groups into an existing file: matching group and entry
    /// names are updated, new ones appended, everything else kept.
    static func merge(_ incoming: File, into existing: File) -> File {
        var groups = existing.groups ?? []
        for newGroup in incoming.groups ?? [] {
            if let index = groups.firstIndex(where: { $0.name == newGroup.name }) {
                var hosts = groups[index].hosts
                for entry in newGroup.hosts {
                    if let hostIndex = hosts.firstIndex(where: { $0.name == entry.name }) {
                        hosts[hostIndex] = entry
                    } else {
                        hosts.append(entry)
                    }
                }
                groups[index].hosts = hosts
            } else {
                groups.append(newGroup)
            }
        }
        return File(groups: groups, hosts: existing.hosts)
    }

    /// Creates a sample file if none exists yet.
    @discardableResult
    static func createSampleIfMissing(at url: URL) -> Bool {
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        let sample = """
        {
          "groups": [
            {
              "name": "Example",
              "hosts": [
                { "name": "Web server", "user": "root", "host": "web1.example.com" },
                { "name": "Database", "user": "admin", "host": "db.example.com", "port": 2222 },
                { "name": "Via jump host", "command": "ssh -J jump.example.com root@10.0.0.5" }
              ]
            }
          ]
        }
        """
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try sample.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }
}
