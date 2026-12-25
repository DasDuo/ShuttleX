# ShuttleX — Concept

The thinking behind the tool: what it is, what it deliberately isn't, how it's built, and
why the decisions went the way they did. Written as of **v1.17.3**.

This is a design document, not a user manual. For usage see the
[README](../README.md) and the [Wiki](https://github.com/DasDuo/ShuttleX/wiki).

---

## 1. What ShuttleX is

**A menu-bar SSH launcher for macOS.** It lists your servers, you click one, and your
terminal opens a connection to it.

That is the entire product. Everything else in this document is either in service of that
sentence or an explanation of why something was left out of it.

Concretely: ShuttleX lives in the menu bar as an accessory app (no Dock icon, no main
window). Clicking the icon opens a dropdown anchored to it; a global hotkey opens the same
list as a centered Spotlight-style panel. Hosts come from `~/.ssh/config`, a local JSON
file, or a read-only remote URL. Picking one builds an `ssh …` command and hands it to the
terminal of your choice.

### What it is not

| Not | Why |
|---|---|
| A general app launcher | Opening web UIs, RDP or VNC targets widens the product into "launcher for everything". There are better tools for each. |
| An SSH client | ShuttleX never speaks the SSH protocol. It builds a command string; `ssh` and your terminal do the work. |
| Key management | No key generation, storage, deployment or rotation. That's [Secretive](https://github.com/maxgoedjen/Secretive)'s job, and it does it with hardware backing. |
| A credential store | No passwords, no passphrases, no password-manager integration. Authentication is strictly between `ssh`, your keys and your agent. |
| A connection manager | ShuttleX doesn't own, track, multiplex or reconnect sessions. Once the command is handed over, it's out of the loop. |
| A session history | No "recently connected" list — see §9. |

---

## 2. Origin and audience

ShuttleX is a **build-for-yourself project**. The author is its first user and uses it
daily for real work; every feature exists because that friction was actually felt, not
because it looked good on a list.

Its lineage is explicit: [SSHMenu](https://sshmenu.sourceforge.net), the GNOME panel applet
that kept grouped SSH connections one click away, and [Shuttle](https://github.com/fitztrev/shuttle),
the macOS take that popularized the menu bar + `~/.ssh/config` combination. ShuttleX is
that idea rebuilt on a modern macOS stack.

The audience, in order of priority:

1. **The author**, as a daily driver.
2. **People with the same job shape** — admins and engineers who connect to a handful to a
   few dozen boxes across environments, many times a day.
3. **Small teams**, via the read-only remote source: one person curates an inventory,
   everyone else consumes it.

This ordering matters. When a feature request helps group 2 or 3 but would compromise the
tool for group 1, it loses.

---

## 3. Design principles

**Keep it simple.** The scope is one sentence (§1). A feature that needs a paragraph to
justify its place in that sentence probably doesn't have one.

**One clear purpose beats covering adjacent ones.** Adjacent purposes are infinite; the
pull never stops at the first one. A feature set that says "no" has an identity.

**Opt-in by default.** New behavior ships switched off (tags, update check, compact list,
launch at login). Someone who installed the tool for what it did last week should get
exactly that this week.

**Honest over clever.** Where ShuttleX can't actually know something, it doesn't pretend
to. The staggered group open uses a fixed delay rather than a heuristic that guesses at
readiness (§9), and the docs say so.

**No credentials, ever.** The security model is largely "there is nothing here to steal"
(§8). Every feature is checked against that before anything else.

**Strict SemVer.** Features are minor versions, fixes are patches, and the number is never
inflated for marketing reasons. A "2.0" would have to mean something.

**Documentation is part of the change.** Code, `CHANGELOG.md`, `README.md` and the Wiki
move together in the same commit. A behavior change that isn't documented isn't finished.

---

## 4. Technical foundation

| Choice | Value | Reasoning |
|---|---|---|
| Language | Swift 6 toolchain, Swift 5 language mode | Current toolchain; language mode 5 avoids a strict-concurrency migration with no user-visible payoff |
| UI | SwiftUI with `@Observable`, AppKit where needed | SwiftUI for the views, AppKit for everything the menu bar actually requires |
| Minimum OS | macOS 14 | `@Observable` and the SwiftUI APIs in use |
| Architecture | **arm64 only** | Apple Silicon only, deliberately not universal — no Intel machine to test on, and shipping an untested slice is worse than not shipping it |
| Dependencies | exactly one: [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) | Global hotkey recording is genuinely fiddly; everything else is first-party frameworks |
| Build | SwiftPM (`swift build`) + `build.sh` to assemble the `.app` | No Xcode project to keep in sync |
| Size | 24 source files, ~4,200 lines, 38 tests | Small enough that one person can hold it in their head |

### Why a custom `NSPanel` instead of `MenuBarExtra`

SwiftUI's `MenuBarExtra` cannot be opened programmatically, which rules out a global
hotkey. ShuttleX therefore drives its own `NSStatusItem` and hosts the menu in a custom
`NSPanel` (`SpotlightPanel`):

- level `.floating`, collection behavior `.canJoinAllSpaces` / `.fullScreenAuxiliary` / `.transient`
- opened either **anchored** below the status item (icon click) or **centered** (hotkey)
- rebuilt on every open via `.id(showCount)`, so SwiftUI `@State` resets instead of
  carrying stale search text or selection into the next session
- closed by Escape, by outside clicks, or after launching — and `NSApp.hide(nil)` returns
  focus to whatever app you were in, so the keyboard doesn't end up nowhere

The app is an **accessory app** (`LSUIElement`), so it has no Dock icon and no menu bar of
its own. This has two consequences worth knowing: a SwiftUI `App` still requires at least
one `Scene`, so an empty placeholder exists and has to be actively suppressed (macOS will
otherwise restore it as a blank window), and `⌘,` only reaches the app while one of its own
windows is key.

---

## 5. Code map

| File | Responsibility |
|---|---|
| `ShuttleXApp.swift` | Entry point; the minimal `Scene` an accessory app still needs |
| `AppDelegate.swift` | Owns the status item, the panel, the settings window and the editor window |
| `SpotlightPanel.swift` | The `NSPanel` itself: show/hide, anchoring, outside-click handling, logging |
| `MenuView.swift` | The menu: search, groups, rows, keyboard navigation, per-row actions |
| `AppState.swift` | Single source of truth: settings, loaded hosts, errors, connect actions |
| `Models.swift` | `SSHHost`, `HostGroup`, and the `HostSource` / `TerminalApp` / `LaunchMode` enums |
| `SSHConfigParser.swift` | Reads `~/.ssh/config`, including `Include` |
| `JSONHostStore.swift` | Reads/writes the JSON source; validation; human-readable decoding errors |
| `RemoteHostStore.swift` | Fetches and caches the read-only remote inventory |
| `TerminalLauncher.swift` | Turns a command + launch mode into an actual terminal window |
| `HostValidation.swift` | What may appear in a host or user value |
| `Shell.swift` | POSIX single-quoting — ten lines, load-bearing |
| `HostFiltering.swift` | Search matching |
| `ServerEditing.swift` | Add/edit/delete operations on the JSON model |
| `ServerEditorView.swift` / `RemoteEditorView.swift` | The in-app editors |
| `SettingsView.swift` | Settings UI |
| `ImportView.swift` / `TableImporter.swift` | CSV / XLSX / Google-Sheets import |
| `HotkeyRecorder.swift` / `HotkeyName.swift` | Global hotkey binding |
| `UpdateCheck.swift` | Optional, off by default: asks the public Releases API at most once a day |
| `ShuttleIcon.swift` / `AppInfo.swift` | Icon drawing and bundle metadata |

The shape to notice: **`AppState` is the hub.** Sources write into it, views read from it,
and the launcher is called from it. There is no separate service layer, no DI container and
no coordinator — at this size those would be ceremony.

---

## 6. Data model and sources

The whole app runs on two structs:

```swift
struct SSHHost {
    let name: String        // what you see
    let detail: String?     // user@host, shown under the name
    let command: String     // the full command to run
    var favorite: Bool
    var favoriteKey: String?
    var tags: [String]
}

struct HostGroup { let name: String; let hosts: [SSHHost] }
```

Everything a source produces is normalized into this. The UI never knows where a host came
from — with one deliberate exception: the editor button is hidden for the `~/.ssh/config`
source, because ShuttleX does not write to that file.

### The three sources

**`~/.ssh/config`** — zero setup, instantly useful on an existing machine. Read-only;
wildcard patterns (`Host *.example.com`) are skipped because they're not connectable
targets. This is the default source.

**JSON file** — the curated option, at a configurable path. Supports groups, per-entry
user and port, remote commands, raw custom commands (jump hosts, tunnels), and tags. The
in-app editor writes it, and the last three versions are kept as automatic backups.

**Remote URL** — a read-only HTTPS inventory for teams: one maintainer publishes, everyone
consumes. Two rules make this safe to point at a shared file: **`command` fields are
ignored** (so the publisher cannot push an arbitrary command into someone's terminal), and
**favorites and the login user stay local** per person. Fetches are throttled to one per
minute per URL unless forced.

### Table import

CSV, Excel and Google Sheets exports can be mapped into the JSON format. This exists
because real server inventories live in spreadsheets, and retyping forty hosts is exactly
the friction this tool is supposed to remove. Rows that fail validation are skipped rather
than imported, and the count is reported.

---

## 7. Terminal integration

Seven terminals are supported, in two families:

**AppleScript-driven** (Terminal.app, iTerm2) — ShuttleX sends an AppleScript to an app it
doesn't control. This is the only path where window/tab/split modes are fully available,
and also the only path with real hazards: text handed to `do script` / `write text` reaches
the terminal's **line editor**, so control characters in it are interpreted as editing keys
rather than printed (§8).

**CLI-driven** (Ghostty, Alacritty, kitty, WezTerm) — the command goes in as process
arguments. Simpler and safer, but the terminal decides the window behavior.

**Warp** is its own case: it reads a YAML launch configuration and is triggered via a
`warp://launch/` URL.

Launch modes are **new window, new tab, split right, split down**, with the split modes
available where the terminal supports them. After an iTerm2 split, the new pane is
explicitly selected — a launcher that opens a connection you then have to click into has
only done half the job.

---

## 8. Security model

The foundation is **structural, not procedural**: ShuttleX holds no secrets, so a
compromise of its files yields a list of hostnames. That shapes every other decision.

### Command construction

The only thing ShuttleX produces is a command string, so that string is the entire attack
surface. Three layers protect it:

1. **`Shell.quote`** — POSIX single-quoting of the target. This is the real guard: inside
   single quotes nothing is special to the shell.
2. **`HostValidation`** — defense in depth. Rejects whitespace, control characters, and
   `;|&$\`<>(){}!*?\\"'#~,`. Square brackets are deliberately allowed, for IPv6.
3. **`--` before the target** — this is the one that is easy to miss: *shell quoting does
   not protect `ssh`'s own option parsing.* A host named `-oProxyCommand=…` is a perfectly
   valid quoted string and would still be read by `ssh` as an option. `--` ends option
   parsing; `HostValidation.isSafeTarget` additionally refuses anything starting with `-`.

Validation runs **where data arrives**, not only where humans type — a lesson learned the
hard way: an early version validated editor input but not JSON import, so a hand-edited or
imported file could bypass it. `makeHost` now returns `nil` for an entry that fails
validation, and the count of dropped entries is logged.

### Control characters

Characters that survive shell quoting can still reach the terminal's line editor through
AppleScript. `\u{15}` (Ctrl-U) erases the line that was just typed, which is enough to make
a command look like one thing and run as another. `withoutControlCharacters` strips
everything except `\r`, `\n`, `\t` as the first step of both AppleScript and YAML escaping.

Worth noting: Swift's `JSONDecoder` rejects *raw* control characters in strings but accepts
the `\u0015` *escape*, so "it's JSON, so it's clean" is not a safe assumption.

### Other boundaries

- **Remote inventories cannot carry commands.** `command` fields are ignored on the remote
  source, so the person hosting the file cannot execute anything on a consumer's machine.
- **No auto-install.** The update check is off by default, hits only the public Releases
  API at most once a day, requires no account, and links to the download — it never
  installs anything.
- **Ad-hoc signed, not notarized.** Stated plainly in the README rather than papered over;
  users get Gatekeeper instructions. Notarization requires a paid Developer ID.
- **Private vulnerability reporting** via GitHub Security Advisories; only the latest
  release is supported, because a single-developer project cannot honestly promise
  backports.

---

## 9. UX decisions worth their own entry

**Search-first, keyboard-complete.** The search field is focused on open. ↑/↓ walk the
whole list regardless of which groups are expanded, Enter connects, ←/→ jump between groups
(only while the search field is empty, so typing still works), Escape closes and returns
focus to the previous app.

**Accordion, not expand-all.** Arrow navigation expands only the group you're currently in.
The first implementation expanded everything, which turned a tidy list into a wall.

**A single group collapses too**, and defaults to collapsed above five hosts — with many
hosts you search rather than scroll.

**Favorites, not recents.** A "recently connected" list optimizes for *recency* when the
thing that matters is *intent*. During an incident, muscle memory clicks the top entry — if
that's the Dev box you touched last, you've just connected to the wrong environment.
Favorites, groups and tags make the *right* host obvious instead; that's a curated,
intent-first launcher.

**Staggered group open, with a fixed delay.** Right-clicking a group header opens all its
servers spaced by a configurable interval (1–10 s, default 2 s). The reason is SSH agents:
an agent signs one request at a time, and a confirming agent like Secretive asks *you* for
each one, so eight simultaneous connections mean eight competing Touch ID prompts.

The delay is fixed rather than detected, and that is a decision, not a shortcut. ShuttleX
doesn't run `ssh` — the terminal does — so there is no child process, pipe or exit code to
watch. Every observable signal fails: a running `ssh` process only proves it started; an
established TCP connection is *too early*, because authentication comes after it; the agent
socket can't be inspected at all. The one approach that would work — a `ssh -f -N -M`
ControlMaster preflight, which backgrounds itself only after successful authentication — was
rejected because it would make ShuttleX own connections, which is a different product.
Usefully, the delay paces *your hand at the sensor*, not the network, and human reaction
times vary far less than round-trips.

**Error messages that name the problem.** A broken servers file reports the field and its
position (`groups[0].hosts[1]`, line and column where available) instead of "could not
decode". Launch failures for CLI terminals surface in the UI rather than failing silently.

---

## 10. Settings

All persisted in `UserDefaults`, all with conservative defaults:

| Setting | Default |
|---|---|
| Host source | `~/.ssh/config` |
| Terminal | first installed, Terminal.app as fallback |
| Launch mode | New window |
| Global hotkey | unset (and modifier-less combinations are refused) |
| Default SSH user | empty |
| Tags | off |
| Compact list | off |
| Open-all stagger | 2 s |
| Update check | off |
| Launch at login | off |
| Custom JSON path | unset (default location) |

The pattern: **nothing that reaches the network or changes the look is on by default.**

---

## 11. Quality and release process

**Tests (38).** Not UI tests — the logic that would quietly break: command construction for
every terminal and launch mode, shell quoting, host validation (including the
option-injection and control-character cases), the ssh-config parser, JSON decoding and its
error messages, the remote fetch throttle, login-user precedence, search matching, hotkey
validation. Pure functions were deliberately extracted from stateful types to make this
possible.

**CI** runs build and tests on every push.

**A monthly scheduled run** (`maintenance.yml`) exists because a finished project gets no
pushes, so CI would never run and breakage would surface only the next time a release is
actually needed — i.e. under pressure. It builds and tests on the pinned macOS image, and
compares the Homebrew cask's version against the latest release, because the cask bump in
`release.yml` is `continue-on-error` and a failed one leaves a green release behind.

Two caveats are worth knowing. The macOS image is pinned rather than `macos-latest`: the
latter never got a runner in three attempts and was cancelled after 15 minutes each time,
and a cancelled job fails the run even with `continue-on-error`, so the report would have
been permanently red. And GitHub disables scheduled workflows after 60 days without repo
activity — expect that to happen here, and treat the notification email as its own signal.

**Release automation** (`release.yml`, triggered by a `vX.Y.Z` tag):

1. A guard fails the run unless `Info.plist` matches the tag *and* `CHANGELOG.md` has a
   matching section — this makes the maintenance checklist mechanical instead of a habit.
2. Builds the arm64 app, the `.zip` and a drag-to-install `.dmg`.
3. Creates the GitHub Release using the matching CHANGELOG section as the notes.
4. Bumps the Homebrew cask in `DasDuo/homebrew-tap` — skipped gracefully if the token is
   absent, so the release still succeeds.

A `vX.Y.Z-beta.N` tag ships a prerelease that power users opt into manually, without
touching the stable cask.

**Verification habit.** Every release is checked by downloading the *published* artifact
and grepping it for the strings that prove the new code is in there. This exists because of
two real incidents: a release commit that staged only the CHANGELOG and `Info.plist` while
the actual code sat uncommitted, and `build.sh` silently packaging a three-month-old binary
after Swift 6.4 moved its output path. Both shipped. Hence `build.sh` now resolves the path
via `swift build --show-bin-path` and hard-fails if no binary is there — and hence the
grep, using string literals longer than 15 UTF-8 bytes, because Swift stores shorter ones
inline and they don't show up in a binary search.

---

## 12. How features get decided

The bar is deliberately high, and the process is written down so it doesn't drift:

1. **Does it fit the one sentence in §1?** If not, it's done — no matter how good the
   request is. Good ideas that belong in a different product are still good ideas.
2. **Has the friction actually been felt?** The author is user zero. If the pain isn't
   real to the daily driver, it waits.
3. **Has a second person asked?** One request is a data point; two is a pattern. Until
   then it goes in the Wiki's [Ideas](https://github.com/DasDuo/ShuttleX/wiki/Ideas) page.
4. **If rejected, write down why.** Ideas has a "Considered but dropped" section with the
   full reasoning for each. This is what stops the same debate from restarting every few
   months, and it's a more respectful answer to a contributor than silence.

Things dropped on purpose, each with its reason recorded: URL entries and other protocols
(built, shipped in betas, then deliberately left out of stable), custom per-entry icons,
password-manager integration, a recents list, per-server terminal profiles, auto-detected
connection readiness, and a bundled SSH agent.

The URL-entry case is the clearest statement of the policy: the feature *worked*, a real
user wanted it, and it was still removed — with the betas left published and the
cherry-pick commit documented, so anyone who wants it can have it in a fork. MIT-licensed,
after all.

---

## 13. Known limitations and open items

Stated plainly, because a concept document that only lists strengths isn't one.

- **arm64 only.** Intel Macs are not served and won't be.
- **Not notarized.** First launch requires a Gatekeeper detour.
- **No readiness detection** for the staggered open (§9) — by decision, but it remains the
  least elegant part of the product.
- **Display inconsistency:** JSON entries show `user@host` in the menu without the port,
  while ssh-config entries and the editor show `user@host:port`.
- **Optional hardening not yet done**, from an external review: bounds and size caps in the
  XLSX import path, a response-size cap and non-HTTPS redirect rejection for the remote
  source, and `0600` permissions on the files ShuttleX writes.

---

## 14. Outlook

There is no roadmap, and that is intentional. ShuttleX is at the point where it does its
job and most changes would be additions rather than improvements — which is exactly when a
small tool starts to rot.

The realistic future is: fix what breaks, harden what the reviews turn up, and add a
feature only when the friction is real and the sentence in §1 still holds afterwards.

A Linux port has been floated and not decided. The honest assessment is that the logic
layer would port fine while essentially everything else — the menu bar, the panel, the
AppleScript terminal integration — is AppKit-specific, that modern GNOME no longer has tray
icons, and that `fzf` over `~/.ssh/config` is already the idiomatic answer on Linux. It
would be a rewrite wearing the same name.

---

*ShuttleX is MIT-licensed. The concept above is the product; the code is just how it's
currently implemented.*
