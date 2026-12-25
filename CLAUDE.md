# CLAUDE.md

Everything about developing Morse: architecture, commands, conventions,
design decisions and the traps that have already cost time. `README.md` is for
people who use the app; keep development material here, not there.

> **Keep the history in `CHANGELOG.md`, not here.** After finishing a significant
> task, add an entry to the matching section (Added / Changed / Fixed / Removed)
> under `Unreleased`. Commit every meaningful change and every new feature.

## This fork

A modified Termstead, taken from upstream 0.18.0 (`0bc6600`,
https://github.com/pkhorenyan/termstead) in December 2026, with its interface
laid out anew after Apple's Human Interface Guidelines (see "The interface").
How it connects — `Sources/SSH`, `SFTP`, `S3`, `RDP`, `VNC`, the helpers and the
engines — is upstream's, all but untouched except for how a connection ends (see
"Nothing stays connected"), for who may join it (see "Nobody joins a connection"),
for what a server refuses (`ChannelRequests`) and for desktops that a command
opens (`VNCAccess`), and upstream releases every few days, so its work is worth
merging: add it as a remote, `git fetch`, merge its `main`. Expect conflicts in
`Sources/Views`, `Sources/Theme` and `Sources/Window`. Take over what upstream
changed in behaviour there, not its layout; a new upstream view written with
`SBFont` and `Theme` tokens lands on the system's type and colors by itself.

"Pavel" below is upstream's author. Where a rule is about what he asked for, it
is why upstream works that way; where one speaks of him as the person the work
is for, read: this fork's owner. Upstream asks forks to use a name and an icon
of their own, hence Morse. Much of this file says Termstead still, as the code
does (see "Names").

## What this is

Morse is a native macOS SSH client — a MobaXterm replacement. A tab is the system
`/usr/bin/ssh` in a pseudo-terminal, drawn by SwiftTerm. The session tree is
saved to `~/Library/Application Support/Termstead/sessions.json`, secrets live
in the login Keychain, and `termstead-askpass` hands them to ssh. There is no
SSH code of our own: everything ssh can do (agent, config, known_hosts,
ProxyJump) comes from OpenSSH, and `SSHLaunch` only writes the config it runs
with.

**Names.** A person only ever reads Morse: the bundle and its executable, the
menus, what a window says, the files the app names, the repository on GitHub.
That name is written in one place, `APP_NAME` in `project.yml`; the scripts take
it from there, and the code from the bundle (`appName`). Everything else goes on
saying Termstead: the bundle id `com.pavelkhorenyan.Termstead` (and with it the
UserDefaults domain), the Keychain service of the same name, the Application
Support folder, `.termstead` files, `termstead-askpass`, the engines, the Xcode
project, targets and Swift module. **The data identifiers are fixed from the
first release** — renaming any of them loses users' sessions, settings or saved
passwords — and the rest spares every merge from upstream a conflict. Upstream's
new texts do say "Termstead": `AppNameTests` names each line that has to say
`appName`. Development launch flags keep their short `-sb-` prefix. The Help
menu has no items of its own — there is no help book — only macOS's menu search.

## Build and run

Without Xcode, with the Command Line Tools and their macOS 26 SDK:

```sh
scripts/build-local.sh release          # build/Morse.app, engines included
scripts/test-local.sh                   # every suite; or name some
QUIET=1 scripts/test-local.sh           # those without a window, while somebody uses the Mac
```

`Package.swift` is behind both: SwiftPM compiles the app and the tests, and the
scripts do what it cannot — the helpers, the two XPC engines, the icon, the
bundle and its signature. They sign ad hoc and build for this Mac's processor
only. From macOS 27 on, SwiftUI's `@State` is a macro whose plugin ships with
Xcode, hence the older SDK; and SwiftPM stamps the deployment target into the
executable as its SDK version, which turns Liquid Glass off, so `build-local.sh`
stamps it again with `vtool`.

With Xcode:

```sh
brew install xcodegen                   # once
xcodegen generate                       # after adding, renaming or deleting a file
xcodebuild -project Termstead.xcodeproj -scheme Termstead \
           -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Morse.app
```

- **SwiftTerm is vendored** in `Vendor/SwiftTerm` — 1.11.2, the library
  target only, with patches listed in `Vendor/SwiftTerm/PATCHES.md`. It is held at 1.11: 1.12 added Metal shaders, which
  need Xcode's separately downloaded Metal Toolchain to build. Change it only
  through a new entry in PATCHES.md, and keep it free of warnings like the rest
  of the build.
- **Sparkle is idle here** (`AppUpdater.isAvailable`): Info.plist names no feed,
  since upstream's would replace this app with upstream's own. A feed of this
  fork's needs `SUFeedURL`, `SUPublicEDKey` and `SUEnableAutomaticChecks` back
  in `Resources/Info.plist`; the menu item then returns by itself.
- **Sparkle comes through Swift Package Manager** (a binary framework), so the
  first build with Xcode fetches it from GitHub. If macOS then asks for the login keychain
  password on behalf of xcodebuild for "github.com", deny it: the repository is
  public, and a stored GitHub login is only being offered.
- **The RDP engine's C libraries are built by a script**, not committed:
  `scripts/build-rdp-deps.sh` (needs `brew install cmake ninja`) downloads
  OpenSSL and FreeRDP at pinned versions and sha256 sums, applies
  `scripts/rdp-patches/`, and builds static universal archives into
  `Vendor/rdp`. About a minute and a half the first time; afterwards it
  returns at once unless a version, a flag or a patch changed. The
  `TermsteadRDP` target refuses to build without it, and says so.
- `Termstead.xcodeproj` is generated from `project.yml` and is **not** committed.
  Adding a source file means re-running `xcodegen generate`.
- The build must stay free of warnings as well as errors.
- **The version is written in two places**: `MARKETING_VERSION` in
  `project.yml` and the version badge under the title of `README.md` (its
  image URL and its alt text). Bump both.
- Hand Pavel the **Release** build. Debug is materially slower for interaction
  work (drag start measured 105 ms in Debug against 67 ms in Release).
- **Launch it for him with the sample data**: quit the running copy, then
  `open build/Build/Products/Release/Morse.app --args -sb-sample YES`. He
  asked for every fresh build to come with something to experiment on. The
  sample tree is in memory only and never touches his real `sessions.json`.

### Debug routes

`open build/Build/Products/Release/Morse.app --args -sb-route <name>` lands
straight on a screen: `newSession`, `newGroup`, `sessionSettings` and
`portForwarding` (with `-sb-session <name>`), `groupSettings` (with `-sb-group <id>`), `quickConnect`,
`empty`, `appearance`.
`-sb-color-picker YES` opens the custom color dialog over the main window.
`-sb-connect a,b,c` opens those sessions' tabs at launch (the first in front), `-sb-layout sideBySide|stacked|grid` splits the window first and then deals those tabs out to the panes in turn, `-sb-broadcast YES` turns broadcast input on over them, `-sb-tunnels a,b` starts those sessions' port forwarding,
`-sb-inspector status|files|snippets` opens the inspector on that page, and `-sb-ssh-prefix <file>` puts that file's ssh options
ahead of the generated config (trust settings for a throwaway local sshd; start
one with `Subsystem sftp /usr/libexec/sftp-server` to look at the Files page).
Appearance can be forced with `-appearance.mode light|dark`, the terminal's
colors with `-appearance.scheme.light <id>` and `-appearance.scheme.dark <id>`,
and Settings' pane with `-settings.tab general|appearance|terminal|files`.
Arguments live in the volatile domain and never persist.

**A launch route keeps the tree in memory** — the sample data, or nothing for
`empty` — and never reads or writes Pavel's real `sessions.json`. So do
`-sb-sample YES` and a test run. `-sb-store <path>` points at another file, and
wins over a route's sample tree, so a route can open a form on it. See
`SessionStorage.forThisLaunch`. Anything that launches the app for testing must
use one of these. For the same reason "Reopen tabs at launch" neither saves
nor restores tabs in such a launch (`SessionStorage.isTheUsersOwn`): its
tabs belong to another tree, and would replace the user's list. Try that
option in a launch without flags.

**The Debug menu** (Load Sample Data, Add Test Lab Sessions, Clear All
Sessions — the last without asking) exists only in Debug builds or when any
`-sb-*` flag is given (`DevelopmentLaunch`). Users never see it.

How each screen is reached in normal use:

| Screen | How to reach it |
|---|---|
| Main window | default |
| First launch | a fresh install, `-sb-route empty`, or Debug ▸ Clear All Sessions |
| Connect | double-click a session, its context menu, or ⌘O |
| New session | ⌘N, the + above the session list, or a group's context menu (New Session…) |
| Session settings | a session's context menu, or ⌘I |
| New group | ⇧⌘N, the + above the session list, or a group's context menu (New Subgroup…) |
| Group settings | a group's context menu |
| Port forwarding | a session's context menu, in the sidebar or on its tab |
| Connect to Address | ⌘K (the welcome page's own field while no tab is open, otherwise a form); ⌘T for a new tab |
| Local terminal | ⌥⌘T, Session ▸ New Local Terminal, the tab strip's + menu, the sidebar's + and blank-space menus, or the welcome page's button |
| Settings | ⌘, |
| Inspector | ⌥⌘I, or the toolbar's last button |
| Files (SFTP) | the inspector's Files page |
| Snippets | the inspector's Snippets page, or Session ▸ Snippets ▸ Show Snippets; a snippet's form from its "+" or context menu (`-sb-route snippet`, `-sb-inspector snippets`) |
| Logs | Settings ▸ Terminal ▸ Output (the folder), a session's "Log to file", Start Logging in a tab's or the Session menu |

The forms are windows of their own, not sheets, so they can be moved aside. A
group's color and a session's icon are set in them; the sidebar only shows them.

## Tests

```sh
xcodebuild -project Termstead.xcodeproj -scheme Termstead -derivedDataPath build test
```

`TermsteadTests` (Swift Testing) is hosted in the app, and so runs in **Debug**,
which is built without the hardened runtime: library validation otherwise
refuses the ad-hoc-signed test bundle. It covers persistence, the drop
arithmetic, `SSHLaunch` (including a check that `ssh -G` reads the generated
config as intended), askpass prompt matching and the Keychain store.

**Run suites in processes of their own** when a run has failures you did not
expect; `scripts/test-local.sh` does nothing else. In one process they all share
the main actor, and the suites that draw windows and read their pixels hold it
for seconds at a time in a debug build, so tests with short waits time out: 36
of 751 in one such run here, and 42 of upstream's 743 before anything was
changed. But each process brings up the app's main window, so a full run takes the
screen and the keyboard from whoever is at the Mac more than a hundred times. Use
`QUIET=1` then, and leave the suites with windows for when nobody is.

**A form is tested as a person uses it**, by the names of its controls:
`WindowReader` puts a view in a window and reads, presses and types into what
VoiceOver would find there. That way a control without a name fails as well.
It asks the app's own accessibility tree (`AXUIElementCreateApplication` for
this process), which needs no permission but only works on the main thread;
from another one it crashes.

`ConnectionIntegrationTests` starts `/usr/sbin/sshd` on 127.0.0.1 as the
current user, in a temporary directory, and connects with the app's own code:
key auth through a jump host, `exit` and reconnect, a passphrase answered from
the Keychain, and a refused stored passphrase falling back to the terminal. The
Keychain tests use a service of their own and delete their items. A non-root
sshd cannot check system passwords, so those tests cover keys only.

`TestLabTests` cover the rest, **passwords included**, against the Docker lab
in `TestLab/`. They are skipped when nothing listens on 127.0.0.1:2202, so a
run without the lab still passes. They use the sample data's own "Test lab"
sessions, a known_hosts file of their own and a throwaway Keychain service.
**Anything that listens on one of the lab's ports makes them run**, a stand-in
server started for something else included, and then they fail.

### The test lab

SSH servers in Docker to connect to — directly, through one jump host, and
through two. Docker Desktop must be running.

```sh
TestLab/lab.sh up        # keys if missing, build, start
TestLab/lab.sh down
TestLab/lab.sh forget    # drop the lab's host keys from ~/.ssh/known_hosts
```

```
127.0.0.1:2201 ─▶ direct                     lab-direct, -password, -passphrase
127.0.0.1:2323 ─▶ direct, Telnet             lab-telnet
127.0.0.1:2202 ─▶ bastion ─▶ app, Telnet     lab-telnet-via-bastion
127.0.0.1:2202 ─▶ bastion ─▶ app             lab-app-1-jump, lab-app-password
                  bastion ─▶ middle ─▶ db    lab-db-2-jumps, lab-db-2-jumps-typed
127.0.0.1:3390 ─▶ rdp (xrdp, Xfce)           lab-rdp; lab-rdp-via-bastion (lab2) as rdp:3389
```

User `lab`, password `lab`, key `~/.ssh/termstead-lab` (and
`~/.ssh/termstead-lab-passphrase`, passphrase `lab`). The sessions are in the
sample data's "Test lab" group, or Debug ▸ Add Test Lab Sessions puts them into
the saved list. The first connection to each server asks to trust its host key
in the terminal, as ssh does. Each home folder is seeded with files for the
Files page: logs, a 20 MB file, odd names, symlinks, a read-only file and a
folder that cannot be opened (`TestLab/entrypoint.sh`).

**The README's screenshots** come from `TestLab/screenshots/shoot.sh`
(`stage`, `open`, `panes`, `desktop`, `clean`). It uses the sample sessions without the
test lab, opens four tabs, and makes them look like real servers:
- `prefix.conf` maps each sample address onto a lab container, `prod-web-02`
  through both jump hosts;
- a demo script per server prints plausible output, then hands over to a shell
  with the matching prompt;
- the Files page follows `prod-web-01` into a staged web root;
- `panes` deals the four tabs out to a 2×2 layout with broadcast input on,
  and every server runs `fleet.sh` instead: the same commands, as if typed
  once.
- `desktop` opens `dev-desktop`, the lab's xrdp through `bastion-01`, as a
  user of its own (`desktop.sh`), and puts a file manager and a terminal on
  its desktop from inside the container. It needs that user's password in
  the Keychain for the session, added before and deleted after (see the
  script's header).

Nothing in them may show a real host, name or path. The sample host `nas`
never gets a color. The window is set with
`-window.frame.MainWindow "x y 1280 800 …"`; the
copy saves that frame into the real defaults, so put the user's back after.
`screencapture -l` on the session form returns its parent window: capture
the form by its rectangle (`-R`, from `CGWindowListCopyWindowInfo`) with the
app in front.

## VNC

`scripts/build-vnc-deps.sh` builds LibVNCClient 0.9.15 as a static universal
library in `Vendor/vnc` (gitignored). Run it after `build-rdp-deps.sh`: it uses
that build's pinned OpenSSL for Apple Remote Desktop authentication. The new
target `TermsteadVNC.xpc` is separate from the RDP engine. Sources, checksum,
build flags and the RFB 3.3 authentication allowlist patch are kept in the
repository; the GPL-2.0-or-later license ships in `Resources/Licenses/`.

- `SharedVNC/VNCProtocol.swift` is the XPC interface; the app hands over a
  connected TCP socket or the end of the existing SSH Unix-socket tunnel.
- `Helpers/VNC/` owns LibVNCClient on one thread. Input is queued onto that
  thread, never sent while a decoder is running on another queue. Shutdown
  interrupts partial reads; SO_NOSIGPIPE prevents closing one desktop from
  killing the shared VNC engine. Changed rectangles are copied into a shared
  BGRA IOSurface, with opaque alpha, and shown by the app's layer.
  Drain `rfbClient.buffered` and `SSL_pending` before waiting on the socket:
  both libraries read ahead, so select can strand a complete message.
- **The VNC worker waits on the network socket and a nonblocking input pipe.**
  `input-wakeup.patch` adds a wait hook in LibVNCClient's read path, so input
  is also flushed when a partially received frame waits for data. Library
  access remains on the same worker thread. Do not restore 10 ms idle polling
  or move library writes to XPC callback threads. Disconnect shuts down the
  network socket and wakes the pipe; the pipe descriptors outlive the worker.
  Direct TCP VNC configures 30-second keepalive idle, 10-second probes and
  three misses in `RDPSocket`; SSH tunnels already use ServerAliveInterval.
- **WITH_LZO=OFF does not remove Ultra/UltraZip:** LibVNCClient falls back to
  bundled minilzo. `disabled-ultra.patch` rejects both before decoding because
  Termstead does not request them and the bundled UltraZip parser has an
  out-of-bounds read (GHSA-87q7-v983-qwcj). Keep the unsolicited-encoding tests.
- **VNC cursors are local.** Advertise RichCursor/XCursor with
  `useRemoteCursor`, convert BGRA plus the decoded mask to RGBA, and send only
  the shape and hot spot through XPC. The app caches a native cursor at the
  desktop's displayed scale. Mouse movement must never wait for the server to
  paint a cursor into a frame. `empty-cursor.patch` forwards zero-sized cursor
  shapes too, so a server can hide the local cursor. Keep cursor changes and
  resizes invalidating the view's cursor rectangles, as in the RDP view.
- `Sources/VNC/` owns the tab's lifecycle, login questions, view, RFB keysyms
  (including Unicode), pointer mapping and text clipboard. The server's
  framebuffer fits the tab or lives in `VNCViewport` at 25–400% with native
  scrollbars. Option-scroll pans locally; ordinary scroll is remote. Rendering,
  cursor scale and pointer coordinates share `shownRect`. The persistent
  viewport moves with the tab; `TerminalPane.Container.keyboardView` focuses
  its document view. `presentsDesktop` hides other panes/chrome without
  modifying the layout; native fullscreen exit restores it.
  Server resizing is explicit, capability-gated and unavailable in view-only
  mode. Desktop dimensions are capped at 8192 per edge and 16M pixels.
- Authentication is restricted to VNC password and Apple ARD, with an
  explicit option for no authentication. The patch applies the same allowlist
  to RFB 3.3 as to 3.7/3.8. Standard mode retains that policy. Require TLS
  permits VeNCrypt X509VNC/X509Plain (username required) and explicitly opted
  in X509None only. `verified-tls.patch` filters VeNCrypt subtypes and delivers
  the peer PEM chain before VNC credentials. macOS evaluates the original
  destination name, including through jump hosts, using `RDPCertificate`.
  VNC pins use `vnc_known_hosts`, separate from RDP. Changed pins always ask.
  Closing a tab cancels the engine's certificate semaphore under a lock.
  OpenSSL's deferred verification callback is safe only because the post-TLS
  app verification must succeed before authentication; keep that ordering.
  Pin OpenSSL's default provider for the engine's lifetime: the upstream DES
  helpers load/unload providers on classic VNC login, disabling automatic
  provider fallback and leaving later SSL_CTX_new without ciphers otherwise.
  Test alternating classic/TLS logins in the same engine process.
- Balanced (stored as `automatic` for old sessions) uses full color/ZRLE with
  compression 2, Sharp full color/compression 6, and Fast reduced RGB565 color
  ranges/compression 1 (32-bit storage on the wire).
  Convert to BGRA in a separate display buffer: never change the decoder's
  framebuffer, which CopyRect and subsequent updates still use. Cursor
  channels use the same pixel-format maxima. No JPEG is compiled in.
- Clipboard directions are enforced in both app and engine. Keyboard profiles
  map Edit commands to Super/Command on macOS, Control on Windows/Linux;
  app shortcuts stay local. The tab and Session menus send selected system
  shortcuts explicitly through `VNCDesktop.press`. `VNCDesktop` retries drops
  only after a successful connection, at 2/5/10/30/60 seconds, then ends.
  Authentication and certificate
  failures ask/stop, never retry automatically. Stopping cancels retries.
- **Apple Screen Sharing needs its own pasteboard messages.** Standard
  ClientCutText reaches the Mac but creates only legacy `TEXT`, not the
  Unicode flavor modern apps read. `server-version.patch` retains the
  original banner: use the Apple path only for `RFB 003.889`, even though
  the connection negotiates 3.8. ViewerInfo's command bit 20 plus AutoPasteboard
  (0x15, selector 1) enable change notifications (0x14, command 2).
  ClipboardFetch (0x0b, **eight bytes**) gets a ClipboardSend (0x1f) archive;
  sending the same archive with `public.utf8-plain-text` supports Unicode.
  `vnc_apple_clipboard.c` bounds decompression and every archive field. The
  archive is Z_SYNC_FLUSH-framed; ordinary end-of-stream-only decoding fails.
  Requests run only with keyboard focus, with one outstanding at a time.
  Carry the local pasteboard revision through XPC and discard stale replies;
  identical echoes must not rewrite the clipboard. Do not poll the server.
  Protocol reference: https://github.com/renegadelink/iShareScreen/blob/main/src/isharescreen/proxy/protocol/clipboard.py
  Verified on native macOS 26.6.2, including Unicode and focus transitions.
  Native macOS Screen Sharing synchronizes text only. File transfer uses the
  optional SSH/SFTP access configured inside the VNC session, displayed in the
  inspector's Files page without an extra terminal tab. VNC and SSH authenticate
  separately. The isolated macOS VM under `TestLab/.state/macos` remains
  available for text clipboard and SFTP integration checks; preserve its disk
  and downloaded image when stopping the VM. `VNCMacOSTests` is opt-in and
  verifies Unicode text and focus. `VNCAppleClipboardTests` uses a socket peer
  and needs no external server. See `TestLab/macos/README.md` for lab details.
- Retry budgets are renewed after 30 seconds of **continuous** connection,
  measured with monotonic uptime when it ends. A long backoff must not count
  as stability. The SSH tunnel's budget follows the same rule, whichever
  disconnect callback arrives first.
  A manual reconnect starts a fresh budget; an automatic retry preserves it.
- `Session.vncOptions` is optional for old-file compatibility. Session
  archives already preserve protocol-specific fields and passwords. VNC is
  excluded from snippets, broadcast input and terminal Find.
- **Linux clipboard control pipes must suppress SIGPIPE per descriptor.**
  Closing the linked SSH tab used to terminate the app during a queued write;
  `try? FileHandle.write` cannot catch a signal. Set F_SETNOSIGPIPE on stdin,
  serialize writes/close, cancel the response read source before closing its
  descriptor and discard old-generation callbacks. The close-tab regression
  explicitly restores SIGPIPE's default action (XCTest launchers may ignore it):
  it crashed with "signal pipe" before the fix. Verify VNC stays connected and
  the clipboard can link to SSH again. Keep this check in the Linux lab suite.
- **Linux file clipboard uses an explicit SSH/SFTP connection.** TigerVNC's
  X11 clipboard exports text, not file-manager URI selections. The VNC tab's
  Linux File Clipboard menu selects saved SSH settings for the desktop user.
  VNCDesktop owns a background, tunnel-only Connection outside ConnectionStore:
  no extra tab or automatic port forwards. Its login terminal is mounted in
  VNCPane only while authenticating. Once logged in, VNCLinuxFiles runs
  Resources/VNC/linux-clipboard.py through that master; SFTP shares it.
  VNC close/disconnect stops helper then SSH. Automatic VNC reconnects keep the
  runtime SSH plan and start it again. Credentials stay in the saved session's
  Keychain accounts; renames update both running and retry plans. Python 3 +
  PyGObject + GTK 3 are required; X11 only. No remote service, listening port
  or automatic host matching. A new VNC tab needs its SSH settings selected.
  GTK serves text/uri-list, x-special/gnome-copied-files and KDE's copy marker.
  Check the returned selection's actual type: xclip answers unsupported URI
  requests with UTF8_STRING, which must remain text, even if it looks like a URL.
  Publication waits for GTK ownership and a TARGETS response/flush before its
  SSH acknowledgement, with a bounded fallback for desktops without watchers.
  Right clicks with local files prepare publication before forwarding the
  mouse down/up pair, without Ctrl+V; uploads can delay the menu. Never cache
  GTK's ownership acknowledgement alone: Thunar's can-paste is set on TARGETS
  replies, and otherwise the first menu remains grey. Context preparation must
  preserve concealed-clipboard protections. Cache the published revision, and
  invalidate on metadata-only owner-change events even in send-only mode.
  A synchronized local revision can be replaced by a remote file-manager Copy
  without requiring a local key event; a newly copied local selection is kept.
  SFTP writes unique private staging directories, never the visible
  destination; Thunar/Nautilus resolve collisions through their normal Paste UI.
  Roots retain their names. Reject links, special files and newlines (SFTP's
  batch protocol); cap roots/items/bytes. Completed uploads remain pasteable
  after closing the bridge, and marked, owned, private caches older than seven
  days are pruned on the next start. Incomplete uploads are removed on cancel.
  Direction and focus checks apply before reading selections. Explicit Copy
  keeps one bounded request alive after switching to Finder; a changed local
  clipboard invalidates it. Never publish background unsolicited changes.
  Expired URI selections are normal after files have been deleted: ignore
  FileNotFoundError in passive inspection, atomically discard the stale file
  selection and never fall back to sending its URI text. Upload/download
  failures still surface. Test fixtures must not poison the shared X11
  clipboard after cleanup. TestLab/vnc/test.py runs cleanup-clipboard.py in
  finally; it clears only typed URI selections under missing UUID fixture
  roots, never valid files, text or unrelated paths. A live regression starts
  with a deleted fixture URI, checks no error/text event, then downloads a
  subsequent valid selection through the same helper.
  Run `python3 -B TestLab/vnc/test_clipboard.py` and `python3 TestLab/vnc/test.py`;
  `--via-bastion` exercises the SSH/SFTP route through the jump host. Keep live
  clipboard suites sequential: they share the test desktop. Test credentials
  and SSH master live in a private /tmp directory, not Documents/TCC.
- The lab's `vnc` service reuses the RDP image's Xfce installation, adding
  TigerVNC, SSH and GTK: localhost:5901 directly, SSH localhost:2203
  (lab-vnc-ssh), vnc:5900 through lab-bastion,
  password `lab`. `lab-vnc`, `lab-vnc-tls` (self-signed X.509) and
  `lab-vnc-via-bastion` are sample sessions. Only rebuilding the VNC image is
  needed for entrypoint changes; do not discard the cached RDP base.
- **A command can open the desktop first**, for a computer that keeps screen
  sharing off until somebody needs it: `VNCOpening` in the session's options,
  `VNCAccess` for one run of it. `Connection` runs it in the tab's terminal, on a
  saved SSH session linked by its permanent identity, looks for the ready text in
  what it prints, and then connects to the session's own host and port, directly.
  It is meant to be safe first and convenient second:
  - It has a connection to itself (`SSHLaunchPlan.arguments(configPath:running:)`):
    `ControlMaster=no` and `ControlPath=none` are orders on the command line here,
    since nothing of the app's needs to go over it. No reconnecting brings it back,
    so it bears with three minutes of silence, twice as long as a shell's.
  - It runs only when a person asks for it, and in one tab. One that comes back at
    launch, or with its workspace, or is opened by `-sb-connect` over the user's own
    tree, only offers to run it, and so does one whose command is over. Just the
    desktop itself is tried again, for as long as the command runs. Return counts
    once the offer stands in the terminal (`offerCommand`), 1.5 s after the last
    key: what somebody was typing into a desktop as it ended arrives there.
  - The ready text counts from the login on. Before it, the server's banner could
    say the same.
  - The desktop is tried for two minutes before the way is closed again
    (`reachingTime`, `VNCDesktop.start(patience:)`): getting there took a password,
    and a poor network can be gone for more than a minute. "Refused" is an answer
    and is not waited out. Neither is a connection that breaks off once the
    desktop's own password has left (6 from `tsv_error_code`; 5 is before that):
    it may have been the wrong one, and too many of those can lock an account, so
    the login comes up again.
  - VNC does not prove whose desktop it is, and whoever answers can read the
    password. A lost desktop is even sent it again with nobody asked. So nothing goes
    to the port but on a way that leads to the same computer as when the command was
    run (`VNCAccess.connect`, `NetworkRoute`). A way is known by this Mac's own
    address on it, and by whether that is a tunnel's. It is looked up before anything
    is sent, the connection is tied to its interface, and once it stands it is looked
    at itself. Any other way counts as no answer, and is waited out like one.
  - Tailscale's addresses (100.64.0.0/10, fd7a:115c:a1e0::/48) need a tunnel with such
    an address at this end too, even if there was none when the command was run. With
    Tailscale off the system sends them into whatever network this Mac is in, and
    anybody there can answer. A proxy that takes in every connection (a "TUN mode")
    hides the network: from behind it they all look the same.
  - The command gets only what it has asked for (`VNCAccess.accepts`): nothing
    between Return and its next visible word, and nothing but ⌃C while the way is
    open. On a slow line people type their password again. By then the command
    does not hide it any longer, and takes its Return for the word to close the
    way. The desktop's login waits until nobody has typed for a second
    (`untilNobodyTypes`), and `showWaiting` says whose answer is awaited.
  - Closing the tab sends Return and waits, in sight, then hangs up. Closing it once
    more hangs up at once, and so does deleting its workspace. Save & Reconnect
    closes what is open before it opens anything.
  - Neither the command's last words nor its exit code say that the way is closed,
    so the port has the last word (`VNCAccess.check`). What that is worth depends on
    how the command ended (`Ending`). Silence is a closed port behind a firewall,
    but after a lost connection it may be a computer out of reach, or a network that
    is back within the minute (`silenceTime`). "Refused" proves nothing on another
    network, where the address may be another computer's (`NetworkRoute`). And a
    command cut off before it was ready may get there after all, so the port is
    looked at two seconds later.
  - While there is doubt the tab stays, in red, and Return does nothing in it. It
    may be out of sight, or gone with its workspace: hence the alert (`onLeftOpen`),
    which goes over any question that is up.
  - Quitting, or closing the window, ends the command and looks at nothing, or Quit
    would have to wait for a server. The question before it says so.
  - ssh asks for the terminal and for the command at once. If the server gives no
    terminal (`PermitTTY no`) it gives up, with no login to be seen and the command
    running. A connection that ends "before the login" is looked after like any.
  - The app neither keeps nor types a password for the command. While it may be
    asking, to open the way or to close it, `SecureTyping` keeps the keyboard from
    other programs. That switch is the whole computer's, and macOS counts how often
    it was turned: only `SecureTyping` may touch it.
  - The same password may be in the clipboard, or the desktop's own. So what was
    copied before is not offered to such a desktop (`startClipboard`), and "Save to
    Keychain" starts out off.
  - Session files never carry the command, out or in (`SessionArchive`): one that
    somebody else wrote would run on the user's servers.
  - No jump hosts: the tab has one ssh, and it is the command's.
  - Two tabs on one such computer know nothing of each other. The port that one
    finds open may be held by the other.
  `VNCAccessTests` covers it without a server, and `VNCAccessWindowTests` what of it
  is to be seen. The tests under "A desktop that a command opens" in
  `ConnectionIntegrationTests` run a command on their own sshd; it opens and closes a
  real port (`GuardedDesktop`), and misbehaves on request. `TravellingMac` has their
  connections look as if this Mac were on another network.
- `VNCSessionTests`, `VNCProtocolTests` and `VNCLabTests` cover persistence,
  encrypted transfer, legacy authentication policy, malformed dimensions,
  pixels, real connections and reconnects, jump hosts, keyboard and clipboard.

## Releases

This is how upstream releases, kept for reference: the certificate, the keys,
the feed and the tap are its author's. A fork that publishes needs its own.

```sh
scripts/release.sh 0.2.0
```

- **What it does.** Sets the version, builds an archive and exports it for
  Developer ID. It notarizes and staples the app, packs a DMG, then signs,
  notarizes and staples that too. It signs the DMG for Sparkle and writes
  everything into `releases/<version>/` (gitignored): `Termstead.dmg`,
  `appcast.xml`, `notes.html` and the Homebrew cask `termstead.rb`.
- **Apple can hold a submission for days** (the first ones were held a week, and
  cleared after a thread in the developer forums' Notarization section). A script
  left waiting that long gets killed with the session that started it. Check
  `xcrun notarytool history --keychain-profile termstead-notary` instead, and
  once the submission is accepted, `scripts/release.sh <version> --resume` reuses
  `releases/<version>/export`: Gatekeeper already passes that build online, so
  it is stapled rather than sent again, and the script carries on with the DMG.
- **Nothing is published by it.** Publishing is manual and happens only when
  Pavel says so:
  1. Commit and tag `v<version>`, then push.
  2. Create a GitHub release on that tag with `Termstead.dmg` **and**
     `appcast.xml`.
  3. Copy the cask to `Casks/` in `pkhorenyan/homebrew-tap` and push it.
- **Versions.** The version lives in `project.yml` and in README's version
  badge; the script sets both. The build number (`CURRENT_PROJECT_VERSION`)
  is what Sparkle compares, so it only ever goes up. The `Unreleased` section of
  CHANGELOG.md becomes the version's section and the release notes.
- **Needs, on the Mac that releases:**
  - the "Developer ID Application" certificate (team `YHQLC8PBT3`);
  - notarytool credentials saved as the keychain profile `termstead-notary`;
  - Sparkle's EdDSA private key in the login keychain. Its public half is
    `SUPublicEDKey` in upstream's Info.plist.
  - macOS asks once whether `codesign` and `sign_update` may use those keys.
- **The EdDSA key cannot be replaced** without breaking updates for everyone
  already installed. Keep a backup of it: `generate_keys -x <file>`, from
  `build/SourcePackages/artifacts/sparkle/Sparkle/bin/`.
- **The appcast is a release asset.** `SUFeedURL` is
  `releases/latest/download/appcast.xml`, so it always reads the newest
  release's copy. A release without it strands every installed copy on the
  previous version.
- **The updater never starts in a developer's launch** (`AppUpdater`: Debug
  builds, tests, any `-sb-*` flag). Otherwise it would offer to replace the
  build under test with the published one.

## Module map

| Path | Holds |
|---|---|
| `Sources/TermsteadApp.swift` | App entry, scenes, commands, `Metrics` |
| `Sources/AppState.swift` | Route (which form is up), the side columns and the inspector's page, the welcome page's address, `DevelopmentLaunch` |
| `Sources/AppUpdater.swift` | Sparkle: the daily check and "Check for Updates…", once there is a feed |
| `Package.swift`, `scripts/build-local.sh`, `scripts/test-local.sh` | Building and testing without Xcode |
| `Sources/AppName.swift` | `appName`, what the app is called wherever a person reads it |
| `Sources/AboutPanel.swift` | The standard About panel, with links to the source and to the original |
| `scripts/release.sh` | Builds a signed, notarized release with its appcast and cask |
| `scripts/make-icon.swift` | Makes every size of the app icon, and the README's, from one picture |
| `Sources/Model/` | `SessionStore` (the tree and all editing), `Snippet` and `SnippetStore` (`snippets.json`), `Session`, `SessionGroup`, `TreeNode`, row models, drag payloads, sample data, `SessionPersistence`/`SessionStorage` |
| `Sources/SSH/` | `SSHLaunch` (session → ssh_config), `Connection` (one tab: process + terminal view), `ChannelRequests` (what is asked of the server beside the terminal, and what a refusal does), `SessionLog` (a tab's output to a file), `NetworkWatch` (whether there is a network, for reconnecting), `ConnectionStore` (the tabs) and `ConnectionStore+Forwarding` (port forwarding: the tunnel connections and each tunnel's state), `TabMemory` (the tabs to reopen at launch), `ServerLoad` (the inspector's CPU, memory, disk and network: the remote script, its parser and `ServerLoadWatch`), `KeychainStore`, `AskpassServer` + `AskpassMatcher`, keyword highlighting, `~/.ssh/config` import |
| `Sources/SFTP/` | `FileSource` (what the Files page browses) with `LocalFiles` (this Mac, for a local terminal), `SFTPClient` (`sftp -b` over the tab's connection master), the `ls -la` parser, `FileBrowser` (the Files page's state per tab, transfers, open-and-edit) |
| `Sources/RDP/` | The app's side of a remote desktop: `RDPDesktop` (one tab's session, its questions, size and clipboard, and `RDPDesktopView`), `RDPEngineConnection` (XPC to the engine), `RDPSocket`, `RDPKeyboard`, `RDPPointer`, `RDPCertificate` and `RDPKnownHosts`, `RDPClipboardFiles` (files copied either way) |
| `Helpers/Askpass/` | `termstead-askpass`, the `SSH_ASKPASS` helper, installed in `Contents/MacOS` |
| `Helpers/Telnet/` | `termstead-telnet`, the Telnet client a Telnet tab runs, installed beside it |
| `Helpers/RDP/` | `TermsteadRDP.xpc`, the RDP engine: FreeRDP behind `rdp_bridge.c`, driven by `RDPEngine.swift`, in `Contents/XPCServices` |
| `Shared/` | The askpass wire format and `TelnetProtocol`, compiled into the app and the helpers |
| `SharedRDP/` | The XPC protocol between the app and the RDP engine |
| `Vendor/rdp/`, `scripts/build-rdp-deps.sh`, `scripts/rdp-patches/` | FreeRDP and OpenSSL, built, not committed; how they are built, and FreeRDP's patches |
| `Tests/` | `TermsteadTests` |
| `TestLab/` | Docker SSH servers for manual and automated testing (`lab.sh`), and the screenshot kit in `screenshots/` |
| `Sources/Theme/` | `Theme` tokens, `Theme.system` (macOS's colors, for everything around the terminal), the terminal's eight schemes, `RGB`, `ThemeStore`, `SBFont` |
| `Sources/Views/MainView.swift`, `MainToolbar.swift` | The main window: a `NavigationSplitView` with an inspector, and its toolbar |
| `Sources/Views/Sidebar/` | The tree: search field, rows, the AppKit mouse layer and the tree's keyboard (`TreeKeyboard`) |
| `Sources/Views/Inspector/` | `InspectorView` (the machine in front, its figures, and the page picker) and `StatusPage` (load, disks, network, processes, port forwarding, the connection) |
| `Sources/Views/Terminal/` | `PaneLayoutView` (the panes, `PaneSplit` dividers, `PaneView`, `EmptyPaneView`), tab bar and its mouse layer (`TabInteraction`: select, drag to reorder with edge scrolling or onto another pane, middle-click; `TabStripScrolling`: the wheel), find bar and `TerminalPane` (mounts a pane's active SwiftTerm view, applies the theme) |
| `Sources/Views/Sheets/` | Session and group forms plus their controls, and the color picker. They are *windows* now, not sheets; the names are historical |
| `Sources/Views/Files/` | `FilesPanel`, the inspector's Files page, and the file browser it shares with SFTP and S3 tabs |
| `Sources/Views/Snippets/` | `SnippetsPanel`, the inspector's Snippets page (the form is `Sheets/SnippetSheet`) |
| `Sources/Views/Settings/` | `SettingsView`, four panes in macOS's own Settings scene |
| `Sources/Window/` | `WindowConfigurator` (light or dark, and the frame to come back to), `ColumnWidthLink` (the split view's column widths, read and set), `FormWindow` (the forms, as movable child windows), `AppModal` (app-modal running for the forms), `MainWindowClosing` (the main window's close button quits) and `SecureTyping` (macOS's secure keyboard entry, while a terminal asks for a secret) |
| `Sources/Components/` | `MachineTile`, `RowSelection` (a selected row, with and without the keyboard), `EmptyNotice` (what an empty page says), `QuestionCard` (what a tab asks: a login, a certificate), `AddressLine`, small controls |
| `Resources/` | `Info.plist`, bundled fonts and their licences, asset catalogue |
| `docs/images/` | The README's screenshots |

**Panes are one `ConnectionStore`.** Each `Connection` carries its `pane`;
`layout`, `focusedPane` and each pane's tab in front live in the store, and
`active` / `activeID` are the *focused* pane's. Everything that acts on "the
tab in front" — menus, toolbar, inspector, sidebar, forms — therefore works
unchanged; only the strips and terminals ask per pane (`tabs(in:)`,
`active(in:)`). Setting `activeID` focuses that tab's pane. A layout with
fewer panes moves tabs to the pane covering the same corner
(`PaneLayout.pane(_:from:to:)`) and closes nothing.

`SessionStore` is the centre of gravity: the tree, the flattening that turns it
into sidebar rows, and every mutation. Views hold no tree logic — rows arrive
with indentation, inherited colour and drop targets already resolved.
`ConnectionStore` is its runtime counterpart: which sessions have live tabs is
read from there, never stored on `Session`.

## How a connection works

- **The command.** `SSHLaunch` turns a session into an ssh_config written for
  that one connection (0600, in a private temporary directory, deleted when the
  tab closes): a `Host` block per jump host and for the target, chained with
  `ProxyJump`, each with its own user, port and key or password preference.
  The user's `~/.ssh/config` and the system config are included after those
  blocks, so their settings still apply to anything the session does not set —
  and the blocks are named after the hosts as typed, so an alias such as
  `bastion-01` still picks up the `HostName` the user's config gives it.
- **A jump host** is `user@host:port`, or the name of a saved session, which then
  connects the way that session does. "Same as session" uses the target's
  authentication.
- **Keys** follow ssh's rules: the agent, the user's config and the default keys
  all work. A session set to a key uses exactly that key (`IdentitiesOnly`),
  unless it still carries the default path and that file does not exist.
- **Passwords and passphrases.** On Save, what was typed goes to the Keychain.
  When ssh asks, it runs `termstead-askpass`, which asks the app over a Unix
  socket. A password is handed over only for the exact `user@host` it was saved
  for; a key's passphrase belongs to the key file, so one entry serves every
  session using it. Each stored secret is offered once per hop that uses it —
  if ssh asks again, the stored value was wrong, and the prompt appears in the
  terminal as usual.
- **Host keys** are ssh's business: the first connection to a server asks yes/no
  in the terminal, against the real `known_hosts`.
- **Until ssh has reached the server** it prints nothing, however long that
  takes: a VPN that was idle may need half a minute. After two seconds the tab
  says whom it is connecting to (`SSHTerminalView.showWhileSilent`), in a line that
  goes with ssh's first word. After a prompt the line takes the row below, and the
  cursor stays where the answer goes. It is for the tabs whose terminal is ssh's: a
  shell, or a command that opens a desktop. The others say "Opening a tunnel" or
  have no terminal in sight.
- **Closed tabs** keep their output. Press Return to reconnect.
- **Nothing stays connected** behind a closed tab, a closed window or an app
  that has quit. This fork's owner insists on it, so it comes before a clean
  goodbye. `Connection.close` hands ssh to `ProcessReaper.end`: `SIGTERM`,
  `SIGKILL` if it is still there half a second later, then whatever is left of
  its process group, such as the ssh to a jump host. Closing the main window
  quits (`MainWindowClosing`); quitting closes every connection, other
  workspaces' tabs and the tunnels included, and waits until all are gone. The
  generated config says `ControlMaster no` for the jump hosts and the command
  line `ForkAfterAuthentication=no`, since the user's own config may have ssh go
  on in the background. After `exit` the load's two channels are closed, or ssh
  would stay connected for them. A local shell is only hung up, as in Terminal:
  it may have its history to save. A desktop that a command opened is the one
  tab that does not go at once: it stays in sight until the way is closed (see
  "VNC"). The tests under "Nothing stays connected" in
  `ConnectionIntegrationTests` look at both ends, the processes here and the
  server's connections. Run them after every merge from upstream.
- **Nobody joins a connection** that the user's config keeps to its terminal.
  ssh shares a tab's connection through a socket in its work directory, and
  every program of the user's account can use that: a session or a tunnel, with
  no login, no key and no line in the terminal. `ControlMaster no` for the host
  in `~/.ssh/config` rules it out. Upstream says `ControlMaster=auto` on the
  command line, which overrides it; here the config says it, after the user's.
  ssh then makes no socket and asks the server to take no further session.
  - A tab with a shell is not asked about beforehand. ssh decides, and `loggedIn`
    looks whether there is a socket (`Connection.isUnshared`). Without one there
    are no files, no load and no "follow the terminal", and `ChannelRequests.ask`
    refuses for all of them.
  - Everything else runs with `-N`, for the sake of what goes over its
    connection: SFTP tabs, port forwarding, desktops and Telnet through jump
    hosts, a VNC tab's files. `start` asks `ssh -G` first and says no before
    anybody has to log in. These were the easiest to join: the one session that
    a server with `MaxSessions 1` allows was still to be had.
  - `ask` and `autoask` hold as well. ssh then asks about each request, the app's
    own included.
  - Where it does not hold: ssh reads its config once more after
    `CanonicalizeHostname`, and a `ControlMaster no` found only then comes after
    our `auto`. And a target whose address is also one of its jump hosts' goes by
    a name of its own (`assemble`), which no `Host` block of the user's matches.
    In both cases the Files page still works, which is how to tell.
  - Without a terminal on the server (`RequestTTY no`) the login does not show, so
    such a tab goes on saying that it is connecting.
  - A merge may bring upstream's command line back. The tests under "ControlMaster
    no" in `ConnectionIntegrationTests` find out: they try to get onto such a
    connection as another program would, and onto a shared one, to see that the
    attempt is a good one.
- **Snippets** (`SnippetStore`, beside `sessions.json`; in memory, with
  samples or none, whenever the tree is not the user's own). Sent with
  `SSHTerminalView.sendSnippet`, which marks them as a paste is: a
  double-click in the sidebar has a mouse event in progress, and typing
  during one is not broadcast (`aSnippetIsBroadcastLikeTyping`). Lines go
  as typed, `\r` each, not as a bracketed paste, which a shell would hold
  until Return. The keyboard goes back to the terminal after a send.
  ⌃⌥1–⌃⌥9 take the first nine: ⌃ and a digit alone never reached the
  terminal, and ⌃6 is a key in nvim.
- **Logs** (`SessionLog`, `Connection.startLog`): a session's "Log to
  file" (`Session.logs`) starts one as its tab opens, before ssh, so the
  login is in it; Start Logging in the tab's or the Session menu does it
  for any tab. `SSHTerminalView.onOutput` hands every piece of output to
  `LogLineFilter`, which keeps plain lines: escape sequences dropped, a
  lone `\r` starts the line again (a progress bar keeps its last state),
  `\b` takes a character back, and what runs on the alternate screen
  (`?1049h` … `l`) is left out but for the command line that opened it.
  Lines are written on a queue of their own. The folder is
  `ThemeStore.logFolderPath`, a new file per log; prompts that move the
  cursor about (powerlevel10k's right prompt) come out jumbled — the log
  is the stream, not the screen.
- **A dropped tab reconnects by itself** (`Connection.shouldReconnect`,
  Settings' `reconnectAutomatically`, on by default): only when ssh ended
  with 255 after it was in, or an attempt to get back in failed again
  (12 attempts at most, at 2, 5, 10, 30 then 60 s). A login that never
  worked is not retried — a wrong password would be tried for ever —
  nor a local shell, a tunnel connection or an RDP tab. `NetworkWatch`
  (`NWPathMonitor`) holds an attempt while there is no network, and
  `ServerAliveCountMax=2` ends a connection gone quiet after ninety seconds.
  The lab test drops one by killing the server's session process
  (`kill -9 $PPID`): ssh then ends with 255, as with a network gone.
- **A Telnet tab** (`SessionKind.telnet`, `Connection.startTelnet`) runs
  `termstead-telnet` (`Helpers/Telnet`, beside the app's executable) in
  the terminal as ssh would be: macOS has had no `telnet` since High
  Sierra. The protocol is `Shared/TelnetProtocol.swift`, compiled into the
  helper and the app (for the tests): ECHO and SGA from the server, TTYPE
  (XTERM-256COLOR) and NAWS from us, everything else refused, each answered
  once. Until the server says WILL ECHO the terminal is canonical and
  echoes, Telnet's default; raw after. Return goes as CR LF, as PuTTY
  sends it. No login of its own (the server asks on screen), no Files
  page, no reconnecting by itself. Exit 0 when the server closes, 1 when
  it cannot be reached, 255 when the link is lost. Every lab host runs
  busybox telnetd: `direct`'s on 127.0.0.1:2323 (`lab-telnet`), `app`'s
  through the bastion (`lab-telnet-via-bastion`); user lab, password lab.
- **Telnet through jump hosts.** Unlike a desktop, Telnet needs the terminal
  ssh logs in on, so `termstead-telnet --via socket host port ssh …` is the
  tab's process and ssh its child (`SSHLaunch.plan(tunnelFor:)`, `-N`). It
  leaves the terminal alone while ssh asks for host keys and passwords, and
  waits with no time limit, as a person may be typing. `Connection` sees the
  login by the control socket as usual and forwards the server to a Unix
  socket in the work folder; the helper connects to that and goes on as
  ever. A server the last hop cannot reach shows as ssh's "open failed" and
  an immediate close. ssh ends with the helper, and with the terminal when
  the tab closes.
- **A local terminal** (`Connection.isLocalShell`,
  `ConnectionStore.openLocalTerminal`, ⌥⌘T) runs the account's login shell
  (`getpwuid`, started as `-zsh` so it reads the profile — an app launched
  from Finder has no `PATH` of the user's) in the home folder instead of
  ssh. No plan, no work directory, no login: server load and tunnels have
  nothing to ride, and Return after `exit` starts the shell again. The
  Files page browses this Mac instead (`LocalFiles`, behind the same
  `FileSource` as `SFTPClient`): "follow the terminal" asks the kernel for
  the folder of the terminal's foreground process (`tcgetpgrp`,
  `PROC_PIDVNODEPATHINFO`), and paths go through `realpath`, which names
  `/private/var` as the kernel does — `URL.resolvingSymlinksInPath` drops
  `/private`, and every Return looked like a move. The shell's start
  calls `onLogin`, so the inspector turns to the files as after a server login. `TabMemory` keeps it as `local`.
- **The Files page** rides the same connection (see the pitfall on
  `ControlMaster` below), so it never asks for a password twice. Where the
  connection is not shared, it says so.
- **Login** is when ssh's control socket (`cm` in the work directory)
  appears: ssh opens it only once logged in to the target, after every jump
  host, host-key question and secret. `Connection` watches the directory with
  a `DispatchSource` and calls `onLogin`; `AppState.showFiles(afterLoginOf:)`
  then loads the first folder and turns the inspector from Status to Files — not
  for a server without SFTP, not if the tab is no longer in front, and not from
  Snippets, which somebody chose. The screenshot kit turns it off
  (`-files.showAfterLogin NO`).
  With `ControlMaster no` there is no socket to wait for, and the login shows in
  the terminal: ssh reads it raw once its session runs. `lookForSession` looks
  when something is printed. Raw alone says nothing, since a `ProxyCommand` may
  ask for a code of its own and read that raw; ssh's also has `IGNPAR` set. Taking
  a question for a login means reconnecting for ever where nobody got in.
- **Tunnels** (`ConnectionStore+Forwarding.swift`) are an option of their
  own, as in MobaXterm: a tab never opens them. "Start Port Forwarding" gives
  **each tunnel its own connection** (`ssh -N`, kept in
  `ConnectionStore.tunnels`, shown as a tab only if ssh needs the user or
  fails before login). Stopping a tunnel ends its ssh. One shared ssh with
  `-O cancel` was tried and dropped: cancel closes only the listener, and
  connections already open through the tunnel — a browser's keep-alive, a
  SOCKS client — kept working after Stop. The tunnel is never on ssh's
  command line: after login the connection asks its master for it
  (`ssh -O forward`), so a refusal is a state with a reason, and the
  connection is closed. `TunnelLaunch` keeps what port forwarding started
  with, to start one tunnel again. Connect and double-click skip a tunnel
  connection shown as a tab: it has no shell.

## How an RDP tab works

- **A session is SSH or RDP** (`Session.kind`; an SSH session writes no key
  for it, so older files read unchanged). An RDP tab is a `Connection` with
  a `desktop` (`RDPDesktop`); it keeps its terminal, which shows how
  connecting went and why it ended, and Return reconnects as in any tab.
  Find, the Files page, server load and broadcast input leave it out.
- **The engine is FreeRDP in `TermsteadRDP.xpc`**, a process of its own
  and not sandboxed, as RDP clients on the Mac mostly are not. It was: no
  network, no files. A shared folder ended that — a sandboxed service can
  be handed a folder the user picked only through libsandbox's private
  extension calls — and Pavel chose to drop the sandbox. The app opens
  the connection — TCP straight to the server, or,
  with jump hosts, a Unix socket in the tab's private folder that ssh
  forwards from the last hop (`SSHLaunch.plan(tunnelFor:)`, then
  `ssh -O forward` once logged in) — and hands the socket over; FreeRDP's
  `TCPConnect` returns it. A crash in FreeRDP ends the remote desktops, not
  the app. All desktops share the one engine process (see pitfalls).
- **Frames are never copied.** FreeRDP draws straight into an IOSurface the
  engine makes and sends once per size; the app's layer shows it, and is
  handed it again for each changed area (at most 60 a second).
- **Size**: the desktop fits the tab at its pixels with Windows at 200% on
  a Retina screen ("Sharp on Retina"), and follows the tab through Display
  Control once its size holds for 0.3 s. A fixed size is only scaled.
- **Zoom** is the session's (100–300%) and ⌘+ / ⌘− / ⌘0 in the tab (the
  menu's font size items, for a desktop). With "Sharp" on, Windows zooms:
  it is asked for a larger scale at the same pixels (up to its 500%).
  Off, this Mac does: fewer pixels, stretched. xrdp ignores the scale, so
  only the second works there — there is no telling from the client which
  kind of server it is, and the form says so.
- **Keys go by position** (`RDPKeyboard`, WinPR's Apple table with fixes),
  ⌘ stays with the Mac — except the Edit menu's commands, which the
  desktop view takes and sends as Ctrl and the same key (⌘V hands the
  clipboard over first) — and the session always starts in US English (see
  pitfalls). Ctrl+Alt+Del and the Windows key are in Session and the tab's
  menu.
- **The pointer is the server's.** FreeRDP's `rdpPointer` hands each shape
  over once (RGBA, under an id) and then only which one to show;
  `RDPDesktopView` makes the `NSCursor` at the desktop's scale, so a
  64-pixel pointer from Windows at 200% is 32 points. It is set through
  cursor rects, again on each mouse move (SwiftUI may put its arrow back),
  and at once when the server changes it under a still mouse. The server
  moving the pointer is ignored: the Mac's mouse is the user's.
- **Certificates are the app's** (`ExternalCertificateManagement`): trusted
  by macOS for the host, or by the user before (`rdp_known_hosts` in
  Application Support), or asked in the tab — a change in red. TLS or
  nothing: legacy RDP security has no certificate, and whoever answered
  would get the stored password, so it is off (`FreeRDP_RdpSecurity`).
  FreeRDP then also refuses a server that picks it unasked (`nego_recv`);
  `RDPLegacySecurityTests` plays that server. **A login**
  missing or refused is asked in the tab too, and can be saved to the
  Keychain under the session's password account.
- **The clipboard** carries text and files, both ways, while "Share the
  clipboard" is on. The Mac's pasteboard is looked at once a second, but offered to the
  server only while the keyboard is in the desktop (`RDPDesktopView.hasKeyboard`,
  and again the moment it arrives): a desktop in a background tab never sees
  what is copied elsewhere. Content marked transient or generated
  (nspasteboard.org) is never offered; concealed — a password manager's —
  only on ⌘V, so a password can still be pasted into a Windows login.
- **Files** (`RDPClipboardFiles.swift`). Copied on the Mac, they are offered
  as a flat list, folders first (`RDPLocalFiles`); the server reads them by
  index as it pastes, and the app reads only files in that list, off the
  main thread (`RDPOfferedFiles`) — a server can ask for nothing else on
  the Mac through the clipboard. (An engine gone wrong could, now that it
  is not sandboxed: it reads the disk with the user's rights.) Links are
  left out. Copied on the server, they
  are fetched once the keyboard leaves the desktop (a copy and paste within
  the server fetches nothing) into `$TMPDIR/Termstead Clipboard`
  (`RDPFileDownload`), with the Mac's clipboard emptied meanwhile so a
  paste does not take what was there before; then the clipboard gets the
  files. Progress and a stop button are in the toolbar (`TransferItem`),
  whatever tab is in front. Names from the server that would leave that folder (`..`, an
  absolute path) stop the download.
- **A shared folder** (`RDPOptions.sharedFolder`) is a drive on the
  server, named after the folder (xrdp keeps its first eight characters,
  the DOS name). FreeRDP's `drive` device opens it in the engine. A folder gone since the session was saved is said in the tab, and the
  desktop connects without it.
- **FreeRDP's log** goes to the unified log:
  `/usr/bin/log show --predicate 'subsystem == "com.pavelkhorenyan.Termstead.rdp"'`
  (in zsh, `log` alone is a shell builtin).

## Conventions

- **Swift 6 strict concurrency** (`SWIFT_STRICT_CONCURRENCY: complete`) and
  `SWIFT_UPCOMING_FEATURE_EXISTENTIAL_ANY`. Protocol types need `any`.
- Observation (`@Observable`, `@MainActor`), not `ObservableObject`.
- **Comments say why, not what.** Most comments in this codebase exist because
  something non-obvious was tried and failed; keep that reason in the comment
  rather than describing the line below it.
- Colours are `RGB` tokens from `Theme`, never literals. Around the terminal the
  environment's theme is `Theme.system`, which holds macOS's own colours, moved
  only where they would not read; the terminal takes `ThemeStore.scheme`.
  SwiftUI's `.secondary` and `.red` for text are 3.95:1 and 3.57:1 on a light
  window, so use `textSecondary` and `danger`. SwiftUI also brings its own
  gray where nothing asks for one: a form's value, the line under a toggle, an
  empty view, a section's title on the inspector's glass. `ValueRow`,
  `CaptionedLabel`, `EmptyNotice` and `PageSection` say the color instead, and
  `TextContrastTests` measures every word in every form, page and pane.
  Group colours carry a separate light-theme variant (`GroupColor`) chosen to
  clear WCAG 4.5:1.
- Fonts are the system's text styles, by name (`.headline`, `.callout`,
  `.subheadline`), and `.monospaced()` for what may have to be compared or
  copied character by character. The terminal's bundled face goes by PostScript
  name (`SBFont.MonoWeight`): asking for the family can find another version the
  user has installed.
- Controls are the system's, each with a name that says what it does, also when
  only its icon shows. `labelsHidden()` hides a field's label from VoiceOver too
  unless the field is in a `Form`: give it an `accessibilityLabel`.
- Title case for buttons, menus, section headers and window titles; sentence
  case for row labels, toggles and explanations. An ellipsis only where a window
  opens or an answer is needed.
- Layout constants live in `SidebarMetrics` and `Metrics`, not inline.
- Write English in code, comments and documentation.
- Measure before claiming a speed-up, and say what was measured.

## The interface

Laid out after Apple's Human Interface Guidelines for macOS. Upstream's was
drawn from a mockup, so a pass that compares this one with upstream's
screenshots, or merges its views, will take all of this for regressions.

- **Three columns, a job each.** The sidebar picks a machine, the middle is
  where the work is, and the inspector (⌥⌘I) is about the machine in front: its
  state and figures always at the top, then one of Status, Files and Snippets.
  Upstream has the files and snippets take the session list's place, and the
  figures in a bar along the bottom, far from the machine's name. With the
  inspector at the trailing edge the sidebar stays at the leading one, and
  upstream's setting to swap it is gone.
- **The tile is the app's one mark of its own** (`MachineTile`): the machine's
  icon in its group's color, filled while it is connected, an outline while it
  is not, with a sign of its own when connecting failed. The sidebar, the tabs
  and the inspector all use it. Shape says whether it is live, color only whose
  it is: no colored dots beside names, no names in the group's color.
- **Other color means "look here"**, and never by itself: the load's bars are
  gray until 90%, orange is broadcast input and warnings, red a failure, and
  each comes with a sign or a word.
- **A selected row says where the keyboard is** (`RowSelection`): white on the
  accent color while its list has it, gray while something else does. The row's
  parts are handed a theme that reads on either, and need not ask.
- **The toolbar acts on the window**: sidebar, workspaces, panes, broadcast
  input, inspector. All of it is in the menu bar too. An item that could do
  nothing is not there, so broadcast input shows only with several panes. What
  acts on a machine is in the inspector or the tab's menu. Files on their way
  from a remote desktop and a failed save show there as well, since both have to
  be in sight whichever tab is in front.
- **The window is named after the machine in front**, with its address below,
  or how many panes typing goes to.
- **The sidebar stays dense**: no tree guides, no counts or "+" on the rows — a
  group's context menu has "New Session…" and "New Subgroup…". A session is
  38pt (name and address), a group 26, and the tree indents by 8pt per level
  from a 14pt base.
- **Widths**: sidebar 200–420 (250), inspector 270–560 (300), a pane 240 at
  least. They are remembered, saved with a workspace, and either column can be
  hidden (⌘B, ⌥⌘I) and stays so across launches.
- **Forms** are one column of grouped sections, in the order one would answer
  them, wide enough for one column and short enough for an 800pt window. Every
  one has a default button: Return connects a new session, but only saves an
  existing one. A button that cannot be pressed has its reason beside the field.
- **Settings** is macOS's own scene with four panes. A change applies as it is
  made; there is nothing to save or cancel.
- **⌥⌘I is the inspector's**, as in other Mac apps. Upstream broadcasts input
  with it, as iTerm2 does; pressed by habit here it must not start typing into
  every server at once, so that is ⇧⌘I.

## Design notes

### Themes

There are two, and they never mix. Everything around the terminal is drawn in
`Theme.system`: macOS's semantic colors, light or dark, with the user's accent,
read out as numbers so that views can mix and compare them, and moved towards
the label color only where they would not reach 4.5:1 (7:1 with Increase
Contrast). `ThemeDefaultTests` checks that on every surface text sits on. The
terminal is drawn in one of the eight schemes in `Theme.all`, one chosen for
light and one for dark (`ThemeStore.scheme`); any scheme can take either place.

The schemes once painted the whole window and still carry the full set of
tokens. Graphite is written out value for value; the others are expanded by
`Theme.derived(...)` from nine tokens each, using ratios calibrated so that
feeding it Graphite's nine seeds reproduces Graphite exactly.

### Group colors

`GroupColor.palette` carries two values per swatch. The pastels are tuned for
the dark themes; as text on a light sidebar they fall to roughly 3:1, and
darkening them enough to read (a 0.73 mix towards the text color) drains so much
chroma that the eight stop being distinguishable. The light themes therefore get
their own dark-on-light variants, the same way each theme defines its own ANSI
colors. Every variant clears 4.5:1 against both light schemes' sidebar and
selected-row backgrounds — re-check that if you change one. Custom colors derive
theirs the same way (see the color-id pitfall).

### The sidebar's mouse layer

Clicks and drags in the tree are handled by `RowInteraction`
(`Sources/Views/Sidebar/RowInteractionLayer.swift`), a small `NSView` mounted as
an `.overlay` on every row — not by SwiftUI gestures.

The reason is latency. A row used to carry a `Button` for its primary action and
`.onTapGesture(count: 2)` on the same view. SwiftUI resolves those exclusively,
so the single click could not fire until the double-click window had passed.
Measured on a stand-alone harness: **357 ms** for that pair against **3 ms** for
the button alone and **0.8 ms** for the AppKit layer. No CPU is burned during
the wait, which is why every profiler said the sidebar was idle while it felt
unusable. `NSEvent.clickCount` is known on the first `mouseDown`, so both
actions run on the press with nothing to wait for.

| Row | Click | Double-click | Drag source | Accepts |
|---|---|---|---|---|
| Session | select | connect | yes | above / below |
| Group | select | expand / collapse | yes | above / below / inside |
| Top-level header | select | expand / collapse | yes | inside |
| Pinned | select | connect | no | nothing |

There is **one icon column per depth**, shared by groups and sessions: a group's
folder sits in the same 20pt box as a session's tile, at
`SessionStore.indentBase + depth * indentStep` (14 + depth × 8). The disclosure
chevron hangs in the indentation to the *left* of that column rather than in
front of it, which is why `indentBase` exists at all — it is the gutter the
chevron needs at the shallowest level, and at 14 it is exactly
`SidebarMetrics.chevronInset` with nothing to spare. Going lower makes that
spacer's width negative, SwiftUI clamps it to zero, and the section headers
silently stop lining up with the icons beneath them. Putting the chevron in
front instead pushes every row right by its width, and then a session (which
has no chevron) has to reserve the same space or its icon lands *left* of its
own parent folder.

The chevron stays a SwiftUI button underneath the layer, which hands its strip
back through `hitTest` (`RowInteraction.passthrough`). Right-clicks select the
row (`onContextClick`) and then pass through, so `.contextMenu` is still
SwiftUI's — and that menu is the only way to pin a session.

### Dragging

Sessions and groups are dragged with the mouse. The vertical position inside a
row decides what happens: on a session the upper and lower halves insert above or
below it; on a group the outer quarters do the same while the middle half moves
the item inside, the split `NSOutlineView` uses. The strip under the last row
pulls a group out to the top level.

`SessionStore.drop(_:to:)` takes a `DropTarget` — a parent and a child index — so
rows can be reordered within a group and not only re-parented. `canDrop(_:to:)`
holds the rules: a group cannot land inside its own subtree, a session always
needs a group, and landing on either side of your own slot is refused so nothing
flickers. Moving down inside one parent shifts the index by one, because
detaching the row first closes the gap.

Drawing the drop indicator inside the `NSView` keeps a drag from touching
SwiftUI state, so crossing rows invalidates nothing. Hovering over a collapsed
group for ~450 ms opens it, and a drag near the top or bottom edge scrolls the
list.

### Performance

The sidebar is not CPU-bound: ~10 µs of app CPU per pointer move and ~0.2–0.5 ms
per group expand on the sample tree, Release build. When it feels slow, look for
something waiting rather than something computing — the 357 ms above cost
nothing and dominated everything. Keep a measuring workload state-neutral: a
script that drags hosts around leaves the tree different on every run, so the
traces are not comparable.

**Panes cost little by themselves.** Measured 2026-10-13 on the Release
build against the Docker lab, four tabs, app CPU over 10 s
(`ps cputime`): idle 0.4–1.4% with one pane, 1.7–2.5% with four; a log of
50 lines/s in every tab 36–43% with one pane, 35–47% with four; output
without pause ~150–160% either way. The cost is SwiftTerm's: parsing
every tab's output, visible or not, and redrawing the whole visible
screen on each scroll, up to 60 times a second, building a `CTLine` per
row. Two things tried: redrawing unfocused panes at 20 fps (a
`displayInterval` patch to SwiftTerm) changed nothing measurable and was
dropped; turning off the font's ligatures (`liga`/`calt`) cut
`CTLineCreateWithAttributedString` samples by 77% and the main thread's
busy share from 87% to 78%. That became Settings ▸ Appearance ▸
Ligatures, off by default (`ThemeStore.withoutLigatures`; SwiftTerm's
bold and italic fonts needed a patch to keep the setting). SwiftTerm 1.12's Metal renderer is the larger lever (see Build).

`SessionStore.flattened` is walked once per render and read for both the rows
and the pinned strip; the lighter `sessionIndex` (no rows, and no read of
`collapsedGroupIDs`) serves the tab strip and inspector, so expanding a group
does not invalidate them.

### The main window

A `NavigationSplitView` with an `.inspector`, a toolbar and a title: all the
system's, and with them Liquid Glass on macOS 26. Three things it does not do by
itself are in `Sources/Window`:

- `WindowConfigurator` gives the window its light or dark look, keeps a drag on
  its background from moving it, and brings back its frame (`FrameKeeper`).
- `ColumnWidthLink` reads a column's width after a drag and sets it for a
  workspace: SwiftUI says neither how wide a column is nor lets one be set.
- `MainWindowClosing` has the close button quit, which asks about live
  connections first. Upstream's window closes and leaves the app running without
  one, connected as before. It takes the button and not the window's delegate,
  which is SwiftUI's; a window closed in any other way ends the connections too,
  without asking.

### Typefaces

The app is set in the system's font. JetBrains Mono is bundled for the terminal,
under the SIL Open Font License 1.1; the text travels with it in
`Resources/Licenses/` and is copied into the app bundle.

The same folder carries Termstead's own license (GPL-3.0-or-later, a copy of
`LICENSE`), the MIT notices of SwiftTerm and Sparkle, and the Apache-2.0 texts
of FreeRDP and OpenSSL, which the RDP engine links statically: GPLv3 wants its
text with every copy of the app, MIT its notice and Apache its license. Refresh
`MIT-Sparkle.txt` when Sparkle is updated, and the two `Apache-2.0-*.txt` from
the pinned archives when `build-rdp-deps.sh` moves to another version.

**Symbols Nerd Font Mono** (`SymbolsNerdFontMono-Regular.ttf`, PostScript
`SymbolsNFM`, 2.5 MB) is bundled too, unchanged from Nerd Fonts v3.4.0's
`NerdFontsSymbolsOnly.zip` (sha256 `8e617904…a564c47`): the cascade list
behind the terminal font, for prompt icons, which most Macs have no font
for. Nerd Fonts is MIT; its icons come from thirteen projects under MIT,
CC BY 4.0, Apache 2.0, OFL and the like, all listed, with the OFL text, in
`MIT-NerdFontsSymbols.txt`. Replace both together, from the same release.

## Session references and persistence

### Session transfer files

- `SessionArchive` is a versioned interchange format separate from the internal
  `SessionSnapshot` version. `.termstead` files carry the format identifier
  `com.pavelkhorenyan.termstead.sessions`, version 1, folders, pins and records
  with a string `type` and an open JSON `settings` object. Adding VNC should
  add a `vnc` record and its own session options; do not bump the envelope
  version just to add a protocol. Older apps skip unknown record types before
  decoding their settings, prune their tree rows, and report the skipped count.
- Encrypted files wrap the entire document using AES-256-GCM (CryptoKit),
  a fresh 32-byte salt, PBKDF2-HMAC-SHA256 with 600,000 rounds (CommonCrypto),
  a random nonce and the format identifier as authenticated data. The envelope
  records the cipher and KDF; unsupported settings fail before deriving a key.
  Plain files cannot carry credentials. Neither export copies private-key files.
- Credential records name a session UUID, an optional hop UUID and a role,
  never an arbitrary Keychain account. `SessionTransfer` derives the account
  from the imported session. Generic session-password roles work for future
  desktop protocols too. Keep the existing Keychain service identifier.
- Folder export includes saved jump-host dependencies from other folders.
  First imports retain available session identities; additional copies get
  fresh ones. Hop and group identities are remapped. Keeping both sessions
  remaps the whole copied chain; skipping a same-name but unrelated jump host also
  skips its dependents. Missing references never bind to a coincidental local
  name or UUID. Existing Keychain values are never replaced; failed writes
  roll back newly inserted values before the session tree can change.
- In "Skip existing" mode, a saved UUID identifies a previously imported hop
  even after a local rename. Earlier development builds regenerated all UUIDs;
  their same-name SSH hops can be reused only when host, user, port and auth
  match (including the key path for key auth). Compare the settings a saved
  hop actually contributes to `SSHLaunch`, not its display metadata. A same-name
  hop with different endpoint settings still causes dependent sessions to skip.
- `SessionTransferSheet` uses the shared movable form window. Native file
  panels are sheets on that form. PBKDF2, file I/O and Keychain access run on
  `BlockingWork`; the form cannot close during a transfer. The tree is checked
  again after the Keychain operation in case another task changed it.
- Import can target an existing group, either nesting the archive's folders
  beneath it or adding the sessions directly. The target and its ancestors
  expand; a missing destination fails before any Keychain write. Group context
  menus preselect that destination, while the File menu follows the selection.
- Test all transfer operations with isolated trees, temporary export files
  and a private test Keychain service. Development routes `exportSessions`
  and `importSessions` open their forms over sample data.

### Local persistence and references

- **Names and permanent identities.** `Session.id` remains the display name
  and the historical tree/Keychain key. `persistentID` is a separate UUID;
  `JumpHost.sessionIdentity` links to it, while `host` keeps a readable label.
  `SessionReferences` assigns missing identities and binds legacy name-based
  links when a tree is loaded or edited. Changing a hop's host explicitly
  clears its link. A missing linked UUID is an error, never a literal host
  or another session that happens to reuse the old name.
- **Renaming and reconnecting.** The form and sidebar still move the named
  Keychain item. `ConnectionStore.renameSession` also updates password
  accounts in cached SSH, desktop/Telnet tunnel and forwarding plans.
- **Session files are version 2.** Before replacing an older file,
  `SessionPersistence` keeps its original bytes in a `before-v2-…` copy.
  `FileRecovery` gives each recovery file a unique name. An unreadable
  snippets file must be backed up before new edits can replace it; failure
  to create that copy continues to block replacement on subsequent saves.
- **Save failures remain visible.** SessionStorage and SnippetStore keep
  pending changes in memory. MainView shows the error; the toolbar keeps
  a Retry button even if the alert is dismissed. A successful retry clears
  the unsaved state.
- **SFTP operations have an order.** Each folder load owns a request token;
  only the latest may update the files, path, error, retry or loading state.
  This includes initial-folder and follow-terminal queries. Saves from an
  external editor form a queue per remote path, each uploading an immutable
  local snapshot. Closing the browser invalidates loads and cancels queued
  saves.

## Known pitfalls

These have each cost real time. They are not hypothetical.

- **A SwiftUI row whose height equals the ignored top safe-area inset does not
  paint.** A 28pt first row under `.ignoresSafeArea(.all, edges: .top)` reserves
  its layout and draws nothing — background included. 29 and 30 behave the same;
  40 paints. Leave titles to the window instead of drawing a bar for them.
- **SwiftUI backgrounds bleed into the safe area; overlays do not.** The window
  uses `.fullSizeContentView`, so a `.background(...)` at the top of a column
  paints up under the toolbar. For the system's glass that is right; a color
  that must end at the content needs a clip or an overlay.
- **A split view tells its columns apart by the views they are made from.**
  Going from one pane to four replaced the detail column's view, and SwiftUI
  built that column and the inspector beside it anew, the inspector at its
  narrowest. `MainView` keeps the detail in a `ZStack`, which stays the same view
  whatever it holds, and its minimum width does not depend on the layout.
- **A column's width is only a choice after a drag.** `ColumnWidthLink` once
  noted every width it was laid out at, among them those a column passes through
  while it slides out, and the next launch began with one of them.
- **`NSWindow.setFrame(from:)` puts the window on the display with the
  keyboard**, not on the one the frame names. `FrameKeeper` applies the numbers
  itself.
- **`.overlay`, not `.background`, for an AppKit interaction layer.** As a
  background the view is hit-tested and returns itself, yet SwiftUI still
  swallows the `mouseDown`. On top, it must hand back the strips SwiftUI still
  owns (`RowInteraction.passthrough`, and right-clicks for `.contextMenu`).
- **A `Button` plus `.onTapGesture(count: 2)` on one view costs 357 ms** before
  the single click fires. Never pair them.
- **`NSApp.appearance` must follow the theme**, not just the window's: sheets and
  popovers are their own `NSWindow`s and otherwise take AppKit's text, selection
  and placeholder colours from macOS. Consequently `ThemeStore` reads the system
  appearance from `AppleInterfaceStyle`, not from `NSApp.effectiveAppearance`.
- **`SessionStore.flattened` must stay pure.** It runs from `body`; writing to
  observed state there invalidates the view drawing it.
- **The top-level drop zone must be a sibling of the rows**, not an ancestor.
- **`.dropDestination` resolves its payload asynchronously.** Read the pasteboard
  synchronously in `performDragOperation` if the drop should land on mouse-up.
- **Windows move by their titlebar only** (`isMovableByWindowBackground` is
  off). While it was on, AppKit claimed drags from any view whose
  `mouseDownCanMoveWindow` is true, which is every plain SwiftUI view.
- **A picture taken with `cacheDisplay` has no glass and no vibrancy**, nor the
  window's background: what lies under the text there is not what is on screen.
  `TextContrastTests` puts the theme's own ground below each view, and the
  inspector's was measured on a screenshot (`Theme.system`'s `row`).
- **A program inherits the signals its parent ignores.** Started with `nohup`,
  the app ignored SIGHUP and so did every ssh, and one whose terminal is gone
  then went on running after a copy of the app was killed: 150 of them after a
  day of testing. The vendored `fork` sets every signal back first (PATCHES.md);
  a `Process` does not.
- **ssh does not exit while its terminal has output nobody has read.** It puts the
  terminal's mode back with `TCSADRAIN` first and waits there; killed, it still
  takes the kernel 0.6 s to let go. Output is read on the main queue, so whoever
  waits for an ssh on the main thread has to close its terminal first. SwiftTerm
  does that off the main queue (PATCHES.md).
- **Screenshotting cancels an interaction in flight.** `screencapture` during an
  `NSDraggingSession` ends the drag, and during `NSMenu` tracking dismisses the
  menu — both look exactly like a regression. Verify by the outcome instead.
- **Capture one window by id** (`CGWindowListCopyWindowInfo` + `screencapture -l`).
  A region capture pulls in whatever else is on screen. Note that `sips
  --cropOffset` is measured from the centre, not the top-left, so it is a poor
  tool for cropping a screenshot.
- **A sheet cannot be moved.** AppKit pins it to the parent's top edge for as
  long as it is up, and nothing in `presentationDetents`-land changes that on
  macOS. The forms are therefore plain titled windows added with
  `addChildWindow`, and they close by clearing `AppState.route` — SwiftUI's
  `dismiss` does nothing in a window it did not present, which is why the forms
  take a `\.closeForm` action from the environment instead.
- **`NSApp.runModal` must not start inside a main-queue block.** It is a nested
  run loop, and the serial main queue stays busy with the block that called it
  — terminal output and SwiftUI updates both come through that queue and would
  stall for as long as the form is open. `FormWindowHost` starts it from
  `RunLoop.main.perform` instead. Ending it: `stopModal` only takes effect after
  the current event, so a close that comes from a state change posts a wake-up
  event, and the form closes itself rather than waiting for SwiftUI to apply the
  cleared route.
- **Closing a form can update its presenter from inside the close.** The
  window hands the keyboard back to the main window, and SwiftUI may run
  `FormWindowPresenter.updateNSView` right there. While the route was still
  set, that update opened the form again — a second, modal window the host had
  already let go of, so nothing could close it. Escape over Session settings
  did it, with a sidebar row holding the main window's focus; tests (with the
  app inactive, so no key-window change) never saw it. `FormWindowHost` clears
  the route before closing and ignores `present` while a close is under way.
  `log stream --level debug --predicate 'subsystem == "com.pavelkhorenyan.Termstead"
  AND category == "modal"'` shows each form's open, modal begin and end, and
  where Escape went.
- **An NSWindow created in Swift must set `isReleasedWhenClosed = false`.**
  Otherwise closing releases it on top of ARC, and the close animation later
  touches freed memory — in the tests this crashed the host mid-suite and
  looked like a bug in the modal code.
- **Sidebar selection: one anchor, a set of rows.** `SessionStore.selection` is
  the anchor the commands act on; `selectedItems` is every highlighted tree row.
  A pinned session is also in the tree, so the Pinned strip is kept out of the
  set — selecting by id alone highlighted both rows once.
- **A plain press on a multi-selection must wait for mouse-up.** Clicks act on
  mouse-down (the 357 ms lesson), but narrowing the selection on the press made
  it impossible to drag several rows. `RowInteraction.isInMultiSelection` defers
  that one case.
- **Swapping an `NSHostingController`'s `rootView` leaves the window with no
  first responder.** The new fields draw normally, including the focus ring the
  form paints itself, and every keystroke is dropped until one is clicked;
  `makeFirstResponder(contentView.nextValidKeyView)` does not recover it. A
  window created with its content in place picks the first field by itself, so
  `FormWindowHost` opens a fresh window per form and carries the old one's
  top-left corner over.
- **SwiftTerm 1.11 may never report that the process exited.** When the pty
  hits end-of-file before its exit monitor fires, `LocalProcess` cancels the
  monitor and the `processTerminated` call is commented out. `Connection`
  watches the pid with its own `DispatchSource`. SwiftTerm's exit code is also
  the raw `waitpid` status: decode it (`Connection.exitCode(fromWaitStatus:)`).
- **A closed tab's ssh must still be collected.** SwiftTerm's `terminate`
  signals the process and stops watching it at once, and `Connection.close`
  ends the tab's own watch, so nobody called `waitpid`: every tab closed
  while connected, every Save & reconnect and every stopped tunnel left a
  zombie until Termstead quit (four after a few minutes of use; the limit
  is 2666 processes per user). `close` hands the pid to `ProcessReaper`, and
  from then on nothing else may signal it: once collected, the number can be
  another process's.
  `aClosedTabLeavesNoZombie` checks it — a zombie still answers
  `kill(pid, 0)`.
- **A process on its way out is reported as gone before it can be collected.** Told
  to watch one, macOS says at once that it has exited, and `waitpid` finds nothing
  for up to a quarter of a second more. A tab's ssh gets its signal before the
  reaper watches it, so this happened to about one closed tab in thirty: a zombie,
  the rest of its process group not ended, and Quit waiting in vain.
  `ProcessReaper.finishExited` looks again until it has it
  (`aProcessOnItsWayOutIsCollectedToo`). One watched from its start is not reported
  early.
- **SwiftTerm's delegate protocols are not actor-isolated** (the package is
  Swift 5 mode) but call back on the main queue. The relay copies what it needs
  into locals and uses `MainActor.assumeIsolated`; capturing `self` there is a
  Swift 6 error.
- **Shift-drag in mouse-tracking apps** is handled locally by the vendored
  SwiftTerm. `SSHTerminalView.mouseUp` copies on release or preserves the
  text for manual copying across redraws. Other selections use
  `selectionChanged(source:)` and poll the mouse button to copy once on release.
- **Clicking a sidebar row hands the keyboard to the tree**, not to the row:
  `RowInteraction.keyboard` makes `TreeKeyView` — one view behind the list —
  the first responder, and it takes ⌫, the arrows, Return and Esc. A row is
  the wrong owner: the rows sit in a `LazyVStack`, and folding a group or a
  long scroll takes the row out of the window, the keyboard with it. The
  steps themselves are `SessionStore.step`, and the list is read when the key
  arrives, not from the last render. Rows without `keyboard` — the root drop
  zone — never take focus. A key event made in a test needs its characters
  as well as its key code: SwiftUI's `onKeyPress` (↓ in the search field)
  goes by the character.
- **SwiftTerm's `Attribute` has no public initialiser.** Keyword highlighting
  (`HighlightPainter`) gets coloured attributes by feeding an SGR sequence to a
  private scratch `Terminal` and reading the cell back; it recolours only cells
  whose foreground is `.defaultColor`, and never on the alternate screen.
- **SwiftTerm sets the I-beam over its whole view**, scroll bar included, and
  both `resetCursorRects` and `cursorUpdate` are closed to overriding.
  `TerminalPane` lays `ScrollerShield` over the scroll bar for the arrow and
  forwards the mouse to it.
- **With Xcode the tests share the app's UserDefaults domain.** They are hosted
  in the app, bundle id and all, so a test run leaves window frames and the like
  in the real `com.pavelkhorenyan.Termstead` preferences. (`scripts/test-local.sh`
  gives its copies ids of their own and clears up after them.) To see what a new user
  sees, quit the app and clear that domain after the tests, not before. A test
  that needs clean defaults takes a `UserDefaults(suiteName:)` of its own (see
  `ThemeStore(defaults:)`, `AppState(defaults:)`).
- **Waiting in a main-actor test must suspend, not spin.** SwiftTerm delivers
  output with `DispatchQueue.main`; a `RunLoop.run` inside the test's own job
  never lets those blocks run, and the screen stays empty.
- **ssh truncates names in prompts**: `%.100s` for a key file, `%.30s` for a
  user. `AskpassMatcher` matches a name at that length by prefix, and only when
  exactly one candidate fits. Never send a secret on a guess — a password given
  to the wrong host has left.
- **A Unix socket path must fit in 104 bytes.** The connection's work directory
  is `$TMPDIR/sb-xxxxxxxx` for that reason; a UUID-named one was close to the
  limit.
- **An ad-hoc build cannot run under the hardened runtime.** Sparkle.framework
  is a separate library, and library validation refuses to load it into an
  ad-hoc app: "mapping process and mapped file have different Team IDs", and
  the app dies at launch. So `Config/Signing.xcconfig` turns the hardened
  runtime off for ad-hoc Release builds, and a real identity in the gitignored
  `Config/Signing.local.xcconfig` turns it back on. Pavel's builds are signed
  with his Developer ID there.
- **Keychain access is tied to the binary.** An ad-hoc build gets a new
  signature on every rebuild, so the first read of an existing item shows an
  access dialog. Builds signed with a stable identity (the local xcconfig
  above) keep their access. That
  is why the helper asks the app instead of reading the Keychain itself, and why
  it waits up to 60 s for an answer. `KeychainStore.contains` reads attributes
  only, which never prompts.
- **With `SSH_ASKPASS_REQUIRE=force`, every question goes to the helper** —
  including host-key yes/no. The helper hides input unless the prompt is a
  plain confirmation, and askpass is only switched on when the chain has a
  stored secret.
- **From macOS 15, SwiftUI owns the pointer inside its hosting view.** An
  AppKit view's `cursorUpdate`/`NSCursor.set()` is overwritten with the arrow
  on the next mouse move. Declare cursors with `.pointerStyle(...)` (see
  `resizeCursor()`), keeping the AppKit path only for macOS 14.
- **Don't use `frameAutosaveName` on SwiftUI's windows.** SwiftUI names them
  itself (`NSWindow Frame appearance`, and type-name keys for a `WindowGroup`)
  and puts its name back, so anything keyed on "already set" runs on every
  update — the saved frame was re-applied each time a theme was picked.
  `FrameKeeper` applies a saved frame once per window and saves on move/resize.
- **Scroll bars follow the input device, not the design.** With a mouse
  attached macOS gives every scroll view the legacy 15pt scroller, and the
  overlay one swells on hover. Put `ThinScroller` inside a SwiftUI
  `ScrollView`: it installs `SlimScroller` (a fixed 5pt knob, no track) and
  re-applies it when the system preference changes. The sidebar and the Files list pass
  `alwaysVisible: true` (the legacy style with `autohidesScrollers`): Pavel
  wants the bar in sight whenever the list overflows.
  The two styles differ in where the knob goes: the overlay style draws it
  over the content, the legacy (always-visible) one narrows the visible area
  by `SlimScroller.lane` while the bar shows.
- **AppKit window restoration is off** (`ApplePersistenceIgnoreState`,
  registered in `TermsteadApp.init`). A saved state with no windows in it
  brought the app up windowless — the process running, idle, and no window to
  bring forward. Frames are `FrameKeeper`'s job.
- **The sidebar is not CPU-bound.** When something feels slow and the profiler
  shows nothing, look for a gesture or a timer, not a hot loop. Measure with
  `proc_pid_rusage`; `xctrace` totals disagreed with it by ~40× here.
- **The app icon must fill its whole canvas.** macOS 26 rounds an app icon
  itself; one drawn on Apple's older grid (a body inset in transparent margins)
  lands on a light plate in the Dock. `AppIcon.appiconset` is full bleed, square.
  The README's `docs/images/icon.png` is not: nothing rounds it on GitHub, so
  it is the artwork clipped to a rounded square, 256 px with a 57 px radius
  and transparent corners, as macOS shows the icon. To change the icon, run
  `scripts/make-icon.swift` on one picture: it makes every size of both.
- **Let macOS render the Dock icon, including development launches.** Setting
  `NSApp.applicationIconImage` to the full-bleed `AppIcon.icns` bypasses the
  system's normal icon treatment: the Dock shows a square tile with hard
  corners. Do not use that property to work around a stale development icon.
- **"no debug symbols in executable" after an `Info.plist` change is Xcode's,
  not ours.** The dSYM carries a copy of `Info.plist`, so an incremental
  Release build regenerates it from the executable it did not relink — one
  that has already lost its debug information — and warns per architecture.
  A clean build (and so `release.sh`'s archive) has no warning; check there.
- **Blocking work goes to GCD, not to a task** (`BlockingWork`).
  `Task.detached` runs on Swift's shared pool — a thread per core, none
  added for a thread that blocks — and `sftp` transfers held theirs for as
  long as they ran: with a few at once a local terminal's Files page sat
  loading past 15 s (seen in the full test suite). Processes to wait for,
  copies, sockets, `ssh -G` and certificate checks all go through it.
- **A view that reads a store from the environment crashes a test that
  builds it without one.** `SnippetStore` came in for the Snippets page,
  and every test that mounts `MainView` or the sidebar died with "No
  Observable object of type SnippetStore found" — the whole test process,
  so the run restarted and reported only the tests after it. Give such
  tests the store (`SnippetStore(url: nil)`), and run the full suite after
  adding one: the suites of the feature alone passed.
- **A `LazyVGrid` outside a scroll view can stay empty in a form window.** The
  session form's icon grid kept its height and never made its cells, on
  screen only: an image of the same form taken with `cacheDisplay` (in a test,
  plain or modal, or built as `FormWindowHost` builds it) showed every icon,
  so no test caught it. It is a plain `Grid` now. Use `Grid` for small fixed
  sets; keep the lazy stacks for the long lists inside a `ScrollView`.
- **A row of tabs cannot shrink below its icons and buttons.** With enough
  tabs the strip's minimum width passed the window's, and SwiftUI widened the
  whole content instead: the sidebar slid off the left edge and every title
  was squeezed to nothing. `TabBarView` lays the tabs out plainly while they
  fit and in a horizontal `ScrollView` once they do not (`ViewThatFits`). The
  strip carries `layoutPriority(1)` so that it, not the `Spacer` beside it, is
  offered the room first. A horizontal scroll view ignores a mouse wheel
  (only Shift or a sideways swipe moves it), and over SwiftUI's own parts of
  a tab the event never reaches a view of ours, so `TabStripScrolling` takes
  the wheel for the whole strip in a local event monitor.
- **No sudden or automatic termination.** With `NSSupportsSuddenTermination`
  in Info.plist, Quit ran `applicationShouldTerminate` and then ended the
  process: `applicationWillTerminate` never came, so "Reopen tabs at launch"
  saved nothing. Automatic termination would end a windowless Termstead in
  the background, live ssh sessions and all. Both keys are gone, and
  `TabMemoryTests` checks they stay gone. The unit tests never quit the app,
  so only a real quit showed it (a marker file written from
  `applicationWillTerminate`).
- **A menu shortcut matches by character, Shift included.** "Bigger" is
  ⌘+, and ⌘= alone — the key people press — matched nothing, since `+` takes
  Shift on most layouts. `AppDelegate.plusForEquals` rewrites ⌘= as ⌘+ in a
  local event monitor, so the menu item still decides whether it is enabled.
  The same rule the other way round: ⇧⌘] and ⇧⌘[ type "}" and "{", so "Show
  Next/Previous Tab" are declared as ⌘} and ⌘{, as Terminal's are —
  `.keyboardShortcut("]", modifiers: [.command, .shift])` never fired
  (`TabKeysTests` checks against the real menu items).
- **Only the focused pane's terminal may take the keyboard.**
  `TerminalPane.Container.mount` used to make every mounted terminal first
  responder; with four panes they took turns. It now does so only with
  `takesFocus`, again when the focus comes to the pane, and once more from
  `viewDidMoveToWindow` — SwiftUI can mount before the view is in a window,
  and the request was lost (it failed one test run in the full suite).
  The other way round: SwiftTerm's `mouseDown` does not take the keyboard,
  so a click into another pane's terminal changed nothing — not the focus,
  not the keyboard. Each container sees clicks on their way in (a local
  event monitor; `mouseDown` is `public`, not `open`) and, when the click
  lands on its terminal, focuses the pane and makes the terminal first
  responder. The find bar lies over the terminal, so the check is a hit
  test, not the bounds. Any other way the terminal takes the keyboard is
  caught by KVO on the window's `firstResponder`. A test that clicks must
  go through `NSApp.sendEvent`: local monitors never see `window.sendEvent`.
  `log stream --level debug --predicate 'subsystem == "com.pavelkhorenyan.Termstead"
  AND category == "panes"'` shows every click into a terminal (and whether
  it was claimed), the keyboard moving, each change of focused pane, and
  Find opening — which is how a report of Find opening in the wrong pane
  was checked.
- **A terminal view moves between containers.** It belongs to its
  `Connection`, so a tab moved to another pane is added to that pane's
  container, which takes it out of the old one. The old container must
  then neither remove it nor size it in `layout` (`holdsMounted`), or the
  two fight over one view. Switching layouts is worse: SwiftUI mounts the
  terminals in the new panes, then updates the old panes once more — with
  the new state — before removing them, and those took the terminals back
  (or the new panes' ones) and carried them out of the window: empty
  panes no click could focus. So `mount` never re-takes a view it lost,
  and a container entering the window reclaims its own; the panes that
  stay have the last word (`PaneWindowTests`).
- **Broadcast input must not carry the terminal's own replies.** A
  program asking the terminal something (cursor position, colours, focus
  in and out) is answered through the same `send(source: TerminalView, …)`
  that typing goes through. `SSHTerminalView` overrides the other entry,
  `send(source: Terminal, …)`, to mark those replies, and also leaves out
  what is sent during a mouse event (mouse reports in vim, htop, the wheel
  on the alternate screen). Snippets are marked explicitly so they can be
  broadcast when invoked with the mouse. Other panes receive those bytes
  through `receiveBroadcast`. An arrow key in application-cursor mode
  arrives in that form everywhere. Clipboard paste forwards the normalized
  text through `receivePaste`, which applies each pane's own bracketed
  paste mode.
- **Dropping a tab on another pane uses SwiftUI's global space.** Strips
  and tabs report `frame(in: .global)` to `AppState.paneStrips` /
  `tabFrames` (not observed), and `TabInteractionView` converts the pointer
  to the same top-left space through the window's content view.
  Off its own strip the tab is *carried*: `AppState.carriedTab` (set once)
  and `carryPoint` (every move, read only by `TabGhostLayer` over the panes
  area, held inside it) draw a copy under the pointer. The pointer is reported before the
  travel, so a tab leaving the strip never takes a slot on its way out. In
  a test window without `.fullSizeContentView` SwiftUI's global space sits a
  titlebar below the content view's: take test points from the frames
  SwiftUI reports, not from the views.
- **SwiftUI drops a command's shortcut when a stock item has it.** File ▸
  Close kept ⌘W and Session ▸ Close Tab showed none, so ⌘W closed the main
  window and left the app windowless — no warning anywhere. The stock group
  is replaced with nothing (`CommandGroup(replacing: .saveItem)`); the forms
  (`FormWindow.performKeyEquivalent`) close on ⌘W themselves, and Close Tab
  becomes Close Window while Settings is in front (`isSettingsInFront`). `TabKeysTests` checks the real menu
  for one ⌘W item.
- **A find match is a selection.** SwiftTerm shows it through the selection
  service, so `selectionChanged` fires with no mouse button down and
  copy-on-select would copy every match. `SSHTerminalView.find` sets
  `isFinding` around the call; search through it, not `findNext` directly.
  The match has a style of its own (`Theme.findMatch` / `onFindMatch`, a
  solid fill with its own text color, through the vendored
  `selectedTextForegroundColor` patch); the view swaps it for the
  translucent selection style when a selection is made any other way.
- **SwiftTerm counted a new font's columns over its whole width**, scroll
  bar included, while a resize counts them without it: after a tab was put
  in its pane or zoomed, two or three columns ran under the scroll bar
  until the window was resized. Fixed in the vendored `resetFont`
  (PATCHES.md); `theColumnsFitBesideTheScrollBar` checks it with
  SwiftTerm's own `getOptimalFrameSize`.
- **Prompt icons come from a cascade list.** powerlevel10k and the like draw
  icons from Nerd Fonts' private use area; `ThemeStore.withSymbols` adds the
  bundled "Symbols Nerd Font Mono" (by PostScript name, `SymbolsNFM`) to the
  terminal font's `.cascadeList`, and the vendored `FontSet.withFeatures` carries it to the
  bold and italic faces, which `NSFontManager.convert` derives without it.
  JetBrains Mono has the powerline arrows itself; test with a glyph it
  lacks (U+F07C).
- **`getBufferAsData` is not the screen in order.** Its lines can come out
  rotated: nvim's first line came last, and a fish session looked as if
  nothing it printed reached the terminal. To see what a user sees, render
  the view (`cacheDisplay`) or read `getCharData` by row.
- **fish on the far end.** Commands go through `sh -c`, and `shellQuote`
  keeps backslashes out of the single quotes, which fish reads differently
  from `sh`. fish 4 also sends `CSI = 5 u` at every prompt; see the
  `dispatchCsi` entry in PATCHES.md. It is not in the lab: a throwaway
  container with `apk add fish` is enough to try it.
- **SwiftTerm's `font` setter clears the selection**, even for the same
  font. `TerminalStyle` sets it only when it changed; otherwise every theme
  change dropped a find match or the user's selection.
- **An imported session's host is its `~/.ssh/config` alias**, not the address.
  The generated config reaches the user's block through `Include`, so the
  alias must stay the `Host` name; `user`/`port` are copied from `ssh -G`
  because Termstead's own block comes first and would override them. An empty
  key path means "let ssh choose".
- **Apple's ssh waits for ever for a name that nobody has.** As of macOS 27 it
  connects with Network.framework (`OpenSSH.nw_connection` in a `sample`). That
  takes DNS's "no such name" for an answer. A `.local` name or a single word is
  asked for on the local network, where nobody says anything, and it goes on
  waiting for somebody to turn up. There is no message and no end to it. So the
  generated config ends with a rule about CNAMEs, for such names alone and for no
  CNAME at all: where there is a rule, ssh calls `getaddrinfo` first, which gives
  up after 5 seconds, or 30 where DNS is asked too and is silent.
  - ssh then tries a server's addresses one after the other, as it does elsewhere;
    Network.framework tries IPv6 and IPv4 side by side. Hence for these names only.
  - Whatever reads that config looks the name up, `ssh -G` too, and fails where
    nobody has it. A test that asks `ssh -G` about a jump host gives it a name
    with a dot. A client that only joins a connection must not fail for that, so
    it says `none` (`SFTPClient.sharedOptions`).
  - `ConnectTimeout` would end the wait too. But ssh counts the time that somebody
    takes to answer a jump host's questions as well, and an idle VPN's.
  - `ssh -G` a moment later may show another address than a running ssh is after: a
    `Match exec` that tries which way is open runs anew. What ssh did is in the
    system's log, under the process `ssh` and the subsystem `com.apple.network`.
- **The Files page rides the terminal's connection.** The terminal's ssh gets
  its `ControlPath` on the command line, since `-o` is not passed on to
  `ProxyJump` hops, and `ControlMaster auto` from the end of the generated
  config: ssh takes the first value it finds, so there it is a default and on
  the command line an order. The hops get `ControlMaster no` ahead of the user's
  config. `sftp` reads the same file and joins with `ControlMaster=no`,
  `BatchMode=yes`, `RemoteCommand=none`, `RequestTTY=no`. A config with a
  `RemoteCommand` otherwise makes ssh refuse the sftp subsystem. The control
  socket's temporary name adds 17 characters, which must still fit the 104-byte
  socket path limit.
- **A server may allow the terminal's session and no other** (`MaxSessions 1`).
  ssh then writes "channel 3: open failed: connect failed: open failed" to its
  terminal for each channel the app asks for. That was four lines over the prompt
  after every login: the load, the disks, the terminal's folder, the home folder.
  Whatever opens a channel over the master tells `ChannelRequests` first, and
  what came of it after. `SSHTerminalView` takes out as many such lines as there
  are requests without an answer, and no more: an ssh on the server says the same
  of its own tunnels. After a refusal with nothing granted before, only "Try
  Again" asks again. With `MaxSessions 2`, which hardening guides suggest, there
  is room for one: the disks are asked for once the load is let in, or either
  might get it. An SFTP tab has a connection to itself, so its files work with
  `MaxSessions 1` too, but one request at a time: the server counts a session
  until its process is gone, a moment after the client here, and refused about
  half of what came in a row until `SFTPClient` sent it again.
  `LogLevel ERROR` for the terminal's ssh would have been one line, but it hides
  the server's banner as well. Leave it out of a file for `-sb-ssh-prefix` too,
  or what ssh writes is not there to be seen.
- **`sftp` quoting**: inside double quotes it takes `*`, `?` and `[`
  literally — escaping them left a real backslash in the name. Only `\` and
  `"` are escaped (`SFTPClient.quote`). The protocol cannot remove a folder
  that is not empty; that one is `rm -rf` over the same connection.
- **A stored secret may be needed once per hop.** The same passphrase-protected
  key on a bastion and a target is asked for by two ssh processes;
  `AskpassMatcher.uses(of:)` sets how many answers each secret gets before the
  terminal takes over.
- **A tunnel goes to its master after login, from a client with no config.**
  On the command line a port already taken was only a warning in the
  terminal and the tunnel still looked open. A client asking with
  `-O forward` sends every tunnel its own config names as well, so it runs
  with `-F /dev/null`; the terminal's ssh and every channel client run with
  `ClearAllForwardings=yes`, so a `LocalForward` in the user's config is not
  opened behind Termstead's back — import puts those into the session. A
  "localhost" tunnel binds 127.0.0.1 *and* ::1 and counts as open if either
  works; a test that wants it to fail must take both. A test that checks an
  open connection is closed by Stop must not lean on the lab's httpd closing
  it: busybox httpd keeps an idle connection well past 10 s.
- **sftp's output depends on the locale.** Without a UTF-8 `LC_CTYPE` it
  prints every non-ASCII byte in a name as `\ooo` — and an app launched from
  Finder has no `LANG`. `SFTPClient` sets `LC_CTYPE=UTF-8`. Also, a failed
  `ls` inside a batch does not fail the batch: `list` reads stderr for it.
- **Server load is one channel that stays open, not a poll.** Every new
  channel over the connection master is a line in the server's auth log
  ("Starting session: command …"); a command every three seconds would
  write thousands a day per tab. `ServerLoadWatch` runs `ServerLoadScript`
  — a `sh` loop printing /proc and `df` every `interval` seconds — and the
  loop ends at its next `echo` once the channel closes. Only the tab in
  front is watched (`ConnectionStore.watchesServerLoad`), and only after
  login. A server without /proc answers `@unsupported` at once and is not
  asked again. The loop's `sh` has no terminal, so "follow the terminal"
  never mistakes it for the user's shell.
- **"Follow the terminal" asks the server, not the screen.** Every channel
  over the connection master is a child of one `sshd` session process, so
  `SFTPClient.terminalDirectory` climbs from its own shell to that process and
  reads `/proc/<pid>/cwd` of the child with a terminal. Prompts vary and a
  shell reports nothing by itself (OSC 7) unless set up to. Linux only.
- **SwiftTerm 1.11 leaked a read op per partial delivery** (fixed in the
  vendored copy): DispatchIO calls the read handler several times per op, and
  re-arming on each call multiplied the read chains. One tab after 300k lines
  held 37k pending ops and 468 MB; with the patch, 126 MB. `ReadChainTests`
  checks that at most one read is outstanding.
- **An app gets one instance of an XPC service.** `_MultipleInstances` in
  the service's Info.plist is honoured for WebKit only: tried, and every
  connection landed in the one process. So all remote desktops share
  `TermsteadRDP`. It also ignores SIGTERM while it has work (libxpc holds
  it back), so a test that wants a crash sends SIGKILL — to its own build's
  engine only. After a crash launchd waits about ten seconds before it
  starts the service again; the crash itself is noticed in milliseconds.
- **xrdp draws before a resize is finished.** After a Display Control
  resize it sends updates while the client is still finalizing the
  reactivation, and stock FreeRDP 3 ended the session over them about one
  time in two. `scripts/rdp-patches/freerdp-reactivation-updates.patch`
  lets them through.
- **Sending the Mac's keyboard layout broke xrdp.** With Russian, keys in
  the session typed no letters at all — only the login screen, which xrdp
  draws itself, took them. Every session starts in US English
  (`RDPKeyboard.sessionLayoutID`); a test types a command into an Xfce
  terminal and checks that it ran.
- **xrdp gives a second login as the same user the first one's desktop**,
  and drops the first with "logged off by user" (Windows does the same
  unless several sessions per user are allowed); `RDPDesktop.explanation`
  says the server's reasons plainly. So `lab-rdp-via-bastion` logs in as
  `lab2`, and both can be open together. A session per connection
  (`Policy=UBC`) was tried and dropped: this xrdp never ends a disconnected
  Xorg session, `KillDisconnected` or not, and test runs filled the lab
  with desktops until its 50-session limit refused logins.
- **FreeRDP asks for a login before the certificate** over TLS (xrdp), and
  after it with NLA (Windows). An empty password must reach FreeRDP as none
  (`NULL`), or xrdp tries to log in with it and shows a black screen.
- **FreeRDP's root log is one per process.** Each session set up its
  appender in `tsr_new`, and two desktops starting together freed it under
  each other: a crash in `WLog_SetLogAppenderType` that ended both, seen
  only now and then in the two-desktop test. It is set up once
  (`pthread_once`).
- **xrdp 0.9 copies no folders**, either way ("skipping directory not
  supported" in `~/.local/share/xrdp/xrdp-chansrv.*.log`), and shows files
  from the client through FUSE, so the lab's container gets `/dev/fuse`.
  The lab tests files only; folders are covered by a test with a pretend
  server, and by Windows.
- **FreeRDP's channels go away on the session's thread.** The clipboard
  and Display Control are used from XPC's queues; a pointer read before
  the session ended and used after was a use-after-free. They are used
  and dropped under `channel_lock`. A clipboard data answer does not say
  what it answers, so a copy made before the last answer came marks that
  answer stale (`pending_stale`): taken as the new copy's, a file list
  became text on the Mac. And a tab closed before the engine's session
  existed must stop it once it does (`stopRequested`).
- **Nothing may reach FreeRDP while it disconnects.** Its input functions
  check that the session runs only on their way in, and
  `freerdp_disconnect` frees the transport and fast-path state they go on
  to use (`rdp_reset`): a mouse move from XPC's queue as the server ended
  the session would use them freed. `tsr_run` calls `closing` first, and
  the engine drops its `session` under `lock`, which `withSession` holds
  through every call into FreeRDP.
- **FreeRDP's threads need autorelease pools of their own.** The
  session's thread and drdynvc's last as long as the session, and what a
  call to the app autoreleases on them stays until the thread ends: every
  512 KB piece of a file copied from the server was kept until the tab
  closed — three copies of 47 MB took `TermsteadRDP` from 22 to 162 MB.
  Each callback in `RDPEngine.run` that talks to the app drains its own
  `autoreleasepool`, and a new one must too. To check, read
  `ri_phys_footprint` (`proc_pid_rusage`) of `TermsteadRDP` across repeated
  copies; it counts the whole process, so desktops other tests open at the
  same time add to it.
- **A URL sent over XPC gives a sandboxed service no access**, which is
  why the engine is no longer sandboxed. Sending the shared folder as an
  `NSURL` looked like it worked: the test read the Mac's file through the
  drive — only through the `temporary-exception.files.absolute-path.read-only`
  on `/` that Xcode adds to a Debug build's sandboxed targets. Writing was
  refused (`deny(1) file-write-create` in the kernel's log), and
  `files.user-selected.read-write` changed nothing. Only a token from
  `sandbox_extension_issue_file`, private API, let it in. Should a target
  be sandboxed again, check its file access in Release, or by writing.
- **xrdp says the user logged on before saying it can.** FreeRDP 3
  announces drives only after the server's User Logged On packet, and
  checks that the server's capabilities offer it; xrdp sends the packet
  before its capabilities, so it was dropped and no drive was ever
  announced. `scripts/rdp-patches/freerdp-rdpdr-early-logon.patch` keeps it
  in mind.
- **A new `Vendor/rdp` does not relink the engine.** The libraries come in
  through `OTHER_LDFLAGS`, which Xcode does not track: after
  `build-rdp-deps.sh`, touch `Helpers/RDP/rdp_bridge.c`, or the engine keeps
  the old FreeRDP.
- **A question the engine waits on must be cancellable.** FreeRDP's thread
  blocks in the callback until the app answers; closing the tab meanwhile
  left it blocked for good. `RDPEngine.disconnect` gives up the question.
- **OpenSSL does not build in a path with a space**, and build paths end up
  in the libraries. `build-rdp-deps.sh` builds in `/tmp/termstead-rdp-deps`
  with `-ffile-prefix-map` and installs under a neutral prefix; no home
  folder path may appear in `Vendor/rdp`.
- **FreeRDP's headers warn**, and `os/log.h` next to WinPR makes `TRUE` and
  `FALSE` ambiguous. `rdp_bridge.c` silences warnings for FreeRDP's includes
  only, and the unified-log forwarding lives in `rdp_log.c` on its own.
- **A color id is a palette id, `"none"` or `#RRGGBB`.** Groups and sessions
  store one in `colorID`; `GroupColor.swatch(for:)` resolves all three, so
  code that resolves ids handles custom colors without knowing. A colored
  group decides for every session in it; a session's own id shows only where
  no group colors it (`GroupColor.sessionColorID`, used by the flattening and
  `sessionIndex`) — Pavel's rule, and the session form hides its swatches
  there. Custom colors derive their per-theme
  variants in `GroupColor.readable` and are cached. They are picked in
  `ColorPickerWindow`, a Photoshop-style dialog, not the system color panel
  (a screen corner, crayons, web-safe lists). It opens over a form that is
  already app-modal, so it runs a **nested** modal session started from the
  modal-panel run-loop mode — `AppModal.begin` waits for the default mode,
  which never comes while the form's session runs — and its window title is
  the system's own (a SwiftUI title row sits under the titlebar or, at 28pt,
  does not paint).
