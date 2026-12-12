# AllInOneIME Linux ↔ macOS parity

The gap list for the owner's goal (2026-12-09): the Linux shell is to match the macOS product one to one.
Written 2026-12-09 from a full read of the macOS shell (`Sources/AllInOneIME*`, `Sources/AllInOneIMEMac`)
and the core (`Core/Sources/AllInOneIMECore`), against the Linux shell as it stands (`Linux/`).

**The shape of the problem.** The product's brain is the core, and the core is already portable: it builds
and is CI-tested on Linux, its config is the same `config.json` (`$XDG_CONFIG_HOME/allinoneime/`, written by
the same `Config` calls), its session (`InputSession`) is the very code the Linux bridge drives, and its AI
pipeline (`Converter → ChatClient → HTTP/AWS`) has no platform dependency of its own. What macOS has and
Linux lacks is almost entirely **shell**: the platform implementations behind the core's seams (secret
store, clipboard, search, terminal…), the settings window, and the desktop behaviours IBus gives differently.
Nothing below needs a change to `Core/` or to the macOS shell.

**Review-fix pass (2026-12-10).** A two-reviewer audit of the whole Linux shell was fixed in five
batches (C glue and field state; storage/secrets/privacy; Rime/`@open`/reminders/stats; settings
window/CLI/terminal/voice; packaging and this document). Several fixes deliberately trade reach for
safety, and the ledger below was re-marked against the repaired behaviour, not the pre-review claims:
a field whose client never told a content type is now *unknown* and its selection is not read (an
ordinary GTK field that never sets a type loses selection reading — the password rule's safe side);
desktop notifications then carried generic words only (round 14 sends the reminder's and agent's own text over D-Bus, never argv — the generic words remain the notify-send fallback's); a `claude --bg`
prompt still travels in claude's own argv (the core's launcher contract — the shell's own terminal
and notification paths no longer put prompts in argv); the secret store's write rollback is
implemented but has no fault-injection test (its same-second rewrite is regression-tested
against a real keyring where one answers); voice "live partials" are periodic re-recognition of
the audio so far, not true streaming. Items verified only against a stub/fake are ◐ by the ledger's
own definition. Unverified scope, plainly: a real GNOME or KDE session, Wayland compositors, Qt
clients, a cloud AI provider endpoint, and any CLI session after sign-in — the exercised desktop is
Xvfb + openbox + GTK (acceptance rounds 1–12).

## The count

macOS user-visible surface, as inventoried 2026-12-09:

| area | macOS | Linux today |
| --- | --- | --- |
| Settings (55 indexed spots, ~95 items with sub-items) | 6 pages + 5 groups | **6 pages** — the GTK window over the `allinoneime-config` CLI has them all (rounds 6–7): AI and General whole, Commands with its editor, This Week, More, About; what each page can *do* on Linux is gap 4's remainder |
| Built-in @ commands | 14 (+ `edit`, custom, plugin, script, snippet commands) | the session runs them all; what each can *do* depends on the services below |
| Input behaviour (panels, menus, voice, clipboard panel, ghost text…) | ~40 | the typing core of it, the clipboard panel for texts (round 6), and round 8's voice input, inline ghost text and type-out — each with its differences recorded in gaps 5, 10 and 11 |
| Platform services (search, clipboard history, notes, reminders…) | ~20 clusters | round 6's five (`@open`'s app + file search, clipboard write and read, clipboard history, `xdg-open`/`gio launch`), round 7's notes folder, reminder store and terminal launching, round 9's reminder alarm and Week store, round 10's `@open` content search — the ledger at the end counts them item by item |
| Installer + first-run onboarding | ~8 | a `.deb` is built, an enable-steps README written (round 10, gap 13), and the clean-state install acceptance passed (round 11 — which first caught and fixed a package whose binaries could not start; re-run on the rebuilt package as round 13, the reviewers' release gate, and passed); round 12 added the updater, the first-run window, and the separate voice-assets package |

## Aligned already (verified in the desktop acceptances)

- **Level-one typing**: librime 1.16.1 + rime-ice (the same build and data as the Mac's), full pinyin with
  segmentation, candidates, paging, number selection, the Lua filters (emoji included), drafts kept across
  focus switches, no crash on focus/reset. (`acceptance/ACCEPTANCE.md`, rounds 2–3.)
- **The session itself**: because the bridge drives the core's `InputSession`, everything the core decides —
  the Magic Key list and its filtering, per-command panels, draft keeping, learned per-app starts the core
  tracks — is the same code as the Mac's. The shell differences are in what the session's *outputs* and
  *services* can do (below), not in the session.
- **Config**: the same file, the same format, read by the same `Config.load` (`SessionServices.linux`).
  A config written on the Mac means the same thing here, minus the platform pieces below.
- **Timers, notices, copy, open**: the bridge answers the session's timers, shows notices as IBus auxiliary
  text (desktop notification bubbles carry the reminder's/agent's own text over D-Bus since
  round 14, never in argv; the notify-send fallback keeps generic words),
  copies through `xclip`/`wl-copy`, opens through `xdg-open`. (The parenthetical above is round 14's
state; desktop bubbles now carry the reminder's/agent's own text over D-Bus.)

## The gaps, by user value

### 1. AI actually answering — *this round*
`@improve` / `@translate` / `@question` / `@reply` and the Magic Key flow are core code and already run in
the Linux session, but two shell pieces kept them from answering:
- **API keys had nowhere to live.** `Platform.linux` inherited the core's `.unavailable` secret store, so a
  key could only come from the engine process's environment. **Done this round**: `SecretServiceStore.swift`
  keeps keys in the desktop's Secret Service (gnome-keyring/KWallet) through libsecret's C API
  directly (`CSecretService`, a thin fixed-signature layer over it — not the `secret-tool` command;
  only the first-run window's keyring probe shells out to `secret-tool`), bound to hosts by the
  core's own rules, and `Platform.linux` installs it. Degradation, said plainly: with no Secret
  Service answering, saves fail with the reason and nothing is kept — no plaintext file — and the
  environment fallback remains, as on the Mac. Writes store the new item before clearing the old
  and roll back on failure — every store carries a fresh nonce attribute, so a same-second
  rewrite can never replace the old item in place and be deleted as it, and the stored item's
  presence is verified before and after the old items go. That rollback path has no
  fault-injection test yet, which is one reason the ledger marks the store ◐, and the settings'
  `apiKey` with it (the same store, the same degradation).
- **No way to choose the AI.** The settings window doesn't exist on Linux. **Done this round, minimally**:
  `allinoneime-config` (a small executable in this package) sets the provider, model, base URL and Magic Key
  through `Config.change`, and the key through `APIKeys`, exactly as Settings does. A real settings window
  is gap 4.
- Verified end to end against a local OpenAI-compatible stub (acceptance round 4). **Round 12:** verified
  end to end again against a real endpoint the machine itself provides — a local Ollama serving
  Qwen2.5-0.5B-Instruct — through the IME (`@improve` panel, commit, and the settings Test connection all
  passed through it). That is a real model over the real HTTP path, labelled as what it is; a *cloud*
  provider endpoint remains unverified, because no provider key exists on this machine, and neither the
  stub's pass nor the local model's may be read as one.

### 2. CLI sessions for `@question` (Claude Code / Codex / Antigravity / Kiro)
**Aligned (round 5), with the real tools unverified.** The wiring the Mac shell has is mirrored:
`LinuxShellEnvironment` (the login-shell environment), `ClaudeSessionLinux` (the four managers over the
core's launcher, injected as `Converter(questionSessions:)`), `allinoneime-config backend …` for the
choice, and the sessions' processes stopped when the engine disconnects. Verified end to end on the
desktop against fake CLIs — the core's own acceptance-test fake, speaking the pinned protocols —
including a follow-up question answered in the same Claude session (one process, two questions).
**The real tools (round 12).** All four are now installed from their official channels (codex
0.164.0-alpha.9, claude 2.1.341, agy 1.5.28, kiro-cli 3.10.1) and each was driven through its real
protocol path in the IME itself: codex's app-server `initialize` handshake succeeds signed-out (its
session then never answers a turn, and the panel's fallback answered, saying so); claude, agy and kiro
each produced the session's own sign-in demand in the panel ("run claude in Terminal and /login",
"run agy in Terminal", "run kiro-cli login in Terminal"), with the provider fallback answering. Agy's
and kiro's ACP `initialize` also succeed signed-out. What remains unverified is a real *answer* from
any of the four: none has an account on this machine, and none was borrowed. Antigravity's keychain
sign-in check is Apple-only in the core, so on Linux only the file-based half of `signedIn` can say
signed-in — a real `agy` without sign-in files will report signed-out; that is the platform's answer,
not a wiring fault.

### 3. The field around the caret (surrounding text and selection)
**Partial (round 5; narrowed by the review-fix pass).** The bridge asks the way that holds
on this stack — the engine is built with `active-surrounding-text` on (the enable-time
`ibus_engine_get_surrounding_text` ask is cleared by the client library's "Enabled" handling; see
acceptance round 5) — and the session's context is built from the tellings: the selection is read at
the Magic Key, `@improve` and its kin work on it, and a result replaces exactly its range
(`deleteSurroundingText` + commit), all verified on the desktop. The password-field answer comes from
the content type the client *actually set*: a field whose client set a password/PIN purpose stays
unread, and — since the review-fix pass — a field whose client never set any content type is
*unknown* and is not read either, instead of the engine's cached default purpose being passed off as
"known ordinary field". That is the safe side of the core's rule, at a real cost: an ordinary GTK
field that never sets a content type loses selection reading and replacement (caret-only), where the
Mac reads it. The `IBUS_INPUT_HINT_PRIVATE` hint also marks a field private (unread, nothing
learned), whatever its purpose. **This per-platform behaviour difference from the Mac was put to
the owner under AGENTS.md rule 1 and confirmed by him on 2026-12-10: unknown content type stays
unread (the safe side), and ordinary GTK fields losing selection reading is the accepted cost —
settled intended behaviour, not an open question.** The password-field rule therefore stands ✓
in the ledger (password/PIN purpose unread, private hint unread, unknown unread — implemented
and desktop-verified as confirmed). Selection reading/replacement stay ◐ for the remaining
reason below, not for this one. **Degraded, by the client's nature:** clients that tell no
surrounding text (the XIM bridge is the standing example) get no selection and caret-only replacement,
and the `@` flow over that bridge is inconsistent in the ways round 5 records. A conversation still
can't be read (IBus offers no window title or other messages) — that part of the gap stands.

### 4. The settings window (~95 items)
**All six pages stand (rounds 6–7); what remains is depth behind three of them.** Six pages on the Mac
(Common / AI / Week / Commands / More / About): provider and key registration, Magic Key, input languages
and Chinese typing options, voice, clipboard history, rewrite styles, custom commands and their editor,
plugins and extensions, privacy/redaction, per-app profiles, suggestions, type-out, updates, the week
stats, troubleshooting. The Linux GTK window (`Settings/allinoneime-settings`, over the CLI — every
read and write through the core's `Config`/`APIKeys`, verified end to end on the desktop, acceptance
rounds 6–7) now has every page: AI whole and General's core (round 6); Commands (the custom-command
list and editor with the Mac's fields and the core's validation, the `@agent` and `@note` sections,
plugin and script-extension lists with their switches), This Week, More (voice, rewrite styles,
privacy/redaction, per-app profiles, suggestions, type-out, updates) and About (round 7 — a snippet
command added in the window ran in the restarted engine in the acceptance). **What stands behind the
pages:** the Week page reads the same `usage.json` the Mac's store writes, and since round 9 the
Linux engine keeps that file itself (`LinuxWeekStatsStore`, the Mac store's mirror, its per-app salt
in the Secret Service under the Mac's names, an app named from the active window's `WM_CLASS` at
focus-in), so the page shows the real week (round 9's acceptance: counts matching the characters
committed, two apps counted). Plugins and extensions are listed and switched from the same scans and
config, but the Linux services still answer the core's empty defaults, so the engine does not load or
run them. Notion's link Test / target resolution is not in the window (an async network call; the CLI
is synchronous) — token and resolved target are. The command editor has no Test-run button and no
graphical icon/color pickers (text fields over the same config). Common's remainder (Chinese typing
options, candidate layout, switch key…) is still config-file only. The interface language stands
✓ **within its owner-confirmed scope**: on 2026-12-10 the owner confirmed under AGENTS.md rule 14
that the Linux interface is Chinese/English only — the settings window's translation table (149
entries: title, pages, frames, buttons, field labels, explanatory text, empty states,
placeholders, and the static combo rows, which `translate_tree` now reaches along with entry
placeholders) plus the English originals is the complete scope, and the first-run window carries
Chinese/English likewise. Outside that scope by the same decision, recorded rather than done:
strings composed at runtime stay English, the CLI is English-only, and the core's other-language
catalogs are not wired — where the Mac's interface is fully catalogued in every language.
Per-app settings (`appsWithoutAI`, previous-app settings, learned starts) are ◐ as a family: the
key space is the X11 `WM_CLASS` at focus-in, not a bundle ID, and on Wayland no app identity is
available at all — a config carried from the Mac names apps this shell cannot recognise.
Apple-only items are omitted, not
faked: the Notes app destination, Raycast script discovery, iCloud sync, the input-source enablement
steps, the Mac's permission Doctor.

### 5. Voice input — *wired in round 8, with recorded differences*
whisper.cpp runs on this machine behind the core's seam (`LinuxVoice.swift`): hold the right Ctrl (the
terms' voice key here; IBus/X11 has no fn), speak, release, and the recognized text goes in. The `small`
model was chosen on evidence — `base` garbled the Chinese acceptance sample, `small` returned it whole
with the core's 简体中文 prompt — and `make install` puts the binary and model in
`/usr/local/share/allinoneime/voice`. The microphone is `arecord`'s; a file source
(`AIOIME_VOICE_FILE`, the same seam the Mac's `DictationSession` tests through) feeds it where no
microphone exists — this VM has no sound device, so the mic path itself is unverified here, and its
failure is reported, never faked. The differences from the Mac stand: no hands-free (these terms carry
no voice pair; the settings' limit is kept for the shared config). **Round 12:** live partials landed —
the recognizer records raw PCM and re-recognizes the audio-so-far every 2.5 s, each pass surfacing as a
partial (a re-recognition, so a partial can shift; the Mac streams), desktop-accepted through the file
source with a partial standing in the field while the key was still held. Those partials are not
true incremental streaming — each is a fresh recognition of all the audio so far — and the
microphone path (`arecord` on a real device) remains unverified on this VM, so hold-to-talk, the
voice service and live partials are ◐ in the ledger; recognition itself is verified through the
file source. The 488 MB model now ships in
its own package (`allinoneime-voice`, round 12) instead of only as a download. Round 8 also found the session's composer had been acting on the Mac's modifier roles all along
(nothing set them from the platform): the bridge now sets `ModifierRoles.linux` — the terms' windows
roles, with `pasteAnywhere` kept Ctrl because the session opens clipboard history on that key alone and
round 6 accepted ⌃V here.

### 6. Clipboard history (⌃V)
**Aligned for texts (round 6).** The engine process records what is copied (a 0.6 s poll of
`xclip`/`wl-paste` — X11 gives no change notice to a client; an XFixes watch is the refinement), the
store is a 0600 file in the data directory, the clipboard is read for real (answered off the engine's
thread), and the core's panel lists and inserts, verified on the desktop (acceptance round 6).
**Degraded, as recorded there:** `canPassPasteKey` is false (IBus gives an engine no way to post the
app's paste key — text rows go in by commit, which needs none), and recording lives only while an
engine process does. **Round 12:** images are recorded and answered for — PNG payloads kept as files
beside the history, keyed by the data's SHA-256 as on the Mac; the panel lists an image row with its
dimensions, and picking it puts the image back on the clipboard (desktop-accepted, byte-identical
readback). Thumbnails remain the Mac's own rendering; the row carries the dimensions, as IBus's panel
carries text only — clipboard images are ◐ for that, and clipboard read/write is ◐ because the
Wayland (`wl-copy`/`wl-paste`) path is unexercised (X11 is the verified one). Copies marked
concealed/transient by a password manager are not recorded: the offer is rechecked after the
read (the targets query and the read are not atomic), and where no tool can list the offer at
all — an xsel-only desktop — nothing is recorded and the history reports itself unavailable,
rather than recording blind. The settings' `clipboardHistory` is ◐ for that condition.

### 7. `@open` search worthy of the name
**Aligned for name search (round 6).** Apps come from the desktop's entries (`.desktop` files: any
localised name, Chinese names as the row's `chineseName`, the entry's own name), files from a bounded
in-memory index of the home folder, the standard user folders stand as places, and what `@open`
opened before is kept and ranks first — all matched and ranked by the core's `FileSearchRanking`,
verified on the desktop (acceptance round 6). **Round 10 closed the two search remainders:** app
names are also matched by their pinyin spelling and initials (readings taken from rime-ice's own
8105 table — 设置 is found by `shezhi`, by `she zhi` and by `sz`), and `searchFiles` is the core's
full search: the name results composed with a bounded content index of the home folder's text files
(text extensions only, ≤256 KB a file, ≤20,000 files, ≤128 MB in all, the core's noise exclusions;
a file whose text contains every keyword is a content match, as the Mac's is) — both verified on
the desktop (acceptance round 10; the content index's first build on a large home takes minutes,
the name index answers meanwhile). The content index is ◐, not aligned: it is bounded as above,
excludes hidden files and this shell's own config/data directories (its own secrets are never
indexed — a review-fix), does not follow symlinks, and reads regular files only, where Spotlight
indexes the whole home continuously. `@open` the command is ◐ with it. **What stands:** icons on
rows, and a real tracker behind the index (its bounds today: depth 8, 30,000 entries, refreshed
when 120 s old).

### 8. Notes, reminders, contacts, messages
**Notes and reminders wired and desktop-verified (round 7), each ◐ for the reasons below; contacts are read-only vCards (◐) and messages stand (eco).** The
acceptance's `@note` landed as a real `.md` in the folder and `@reminder` was stored with its parsed
due time (tomorrow 15:00 from 明天下午三点开会）; its creation notification was seen reaching the
session bus, with no daemon in the test desktop to display it. `@note` goes through the core's
`NoteDestinations.make` with a shell destination of our own in place of Apple Notes: a Markdown folder
in the data directory (`notes/`, made when missing — it is ours; a folder the user chose is still never
made, by the core's rule), so Notes and a chosen folder both land as real `.md` files through the core's
`MarkdownFolderDestination`, and a shell-side search reads them back (`LinuxMarkdownNotesDestination.search`;
the session itself has no note-search seam). Notion goes through the core unchanged, its token read from
the Secret Service store at save time; **partial**: a Notion target still has to be resolved into the
config by hand — the Linux settings window has no Notes page (Test/resolve UI) — so a config naming
Notion without a target answers `notionNotSetUp` at save time rather than saving anywhere else.
`@reminder` has no system counterpart, so it is the honest equivalent: drafts kept in a 0600 JSON file
in the data directory (`LinuxReminderStore`), sorted as the Mac's list is, with a `notify-send` desktop
notification when one is added (silently skipped when `notify-send` isn't installed). **The due-time
alarm landed in round 9** (`LinuxReminderScheduler`): where a systemd user manager runs, a per-reminder
user timer fires `allinoneime-config remind-fire <id>`; where none does, an autostarted watcher polls
the store — in the acceptance a one-minute reminder fired 3 s after its due time, marked fired before
notifying so it can't fire twice — the trade, stated: a crash between the mark and the
notification loses that one notification, where notifying first could repeat it; never-twice
wins, and the reminder stays in the store either way. The systemd timer's `OnCalendar` stamp is
local wall-clock with no offset, so a timezone change after arming moves the absolute moment
with the wall clock and a DST gap/repeated hour is resolved by systemd's calendar rules; the
watcher fires on the stored absolute date, and the atomic claim means whichever reaches it
first fires it once. One difference stands, the test desktop's rather than the shell's:
it runs no notification server, so no bubble can appear there; a desktop that runs one displays
it. Since round 14 the notification goes over D-Bus (`org.freedesktop.Notifications.Notify`
through GIO, `CNotify`) with the reminder's own title, as the Mac's shows it — the title never
travels in any argv or the journal; where D-Bus doesn't answer, the `notify-send` fallback keeps
the generic words ("Reminder due"). Round 14 verified both against a fake notification server
and an argv-recording `notify-send` shim. A date-only reminder (「明天开会」 with no time) behaves
as the Mac's does: due that day, no alarm on either platform — that part is aligned, not a gap.
Contacts are the desktop's vCard files read for `@imessage`'s address book (`LinuxContacts`):
read-only, no sender behind them; quoted-printable/base64 and charset decoding (round 14:
CHARSET-only values too) cover the common flavours, and Evolution/GNOME Contacts folders are
walked — the coverage still isn't a system address book, hence ◐.

### 9. `@agent` and terminal commands
**Terminal launching wired and desktop-verified (round 7); the background story stands.** The
acceptance's `@agent` opened xfce4-terminal (installed for the round — the VM had no terminal
emulator) with a stand-in agent, which logged the typed text as its first message, whole, and stayed
running in the held-open window. `runInTerminal`,
`continueInAgent` and `launchInTerminal` go through `LinuxTerminalLauncher`: `$TERMINAL` first (a stale
value is skipped), then xdg-terminal, gnome-terminal, kgx, konsole, xfce4-terminal, tilix, alacritty,
kitty, foot, xterm — the first installed — each handed a login shell running the command with every
argument quoted as one shell word (the prompt last, inert), the line ending in `exec bash` (plus the
terminal's own `--hold`/`-hold` where it has one) so the window stays open after the agent exits.
`agentInstalled`/`programInstalled` answer from the login shell's PATH. **What stands:** background agents (`startAgent`/`listAgents` for `@tasks`) and the Claude session
hand-off (`continueClaudeSession`) are built and unit-tested (the monitor lists real Claude
background sessions), but a live run needs a signed-in Claude, which this machine has none of —
◐ in the ledger, and `@agent` the command with them. The prompt reaches the terminal through a
0600 private file, not argv (a review-fix); the one exception is `claude --bg <prompt>`, where the
prompt is in claude's own argv by the core launcher's contract.

### 10. Ghost text and suggestions — *autocomplete wired in round 8, with recorded differences*
Autocomplete's ghost now shows at the caret as its own preedit in grey (the C bridge's preedit gained a
ghost flag: foreground grey, no underline), Tab puts it in, Esc or typing on dismisses it, and the
session's store is one shared file-backed store, as the Mac's is. The settings face grew with it: an
`autocomplete on|off` CLI command and a switch on the settings window's AI page. The differences from
the Mac stand: the Mac draws its own grey text in the field and can be told there is no room
(`ghostNotShown`) — an IBus preedit needs the app to accept a preedit at all, and the shell can never
learn there is no room, so `ghostNotShown` is never answered; and while the panel's own input line owns
the preedit, the ghost falls back to the panel's auxiliary line (IBus shows one preedit per engine).
Still open: the completion sources (plugins, code keywords/snippets) aren't wired as suggestion
providers — ghost text and the suggestions setting are ◐.

### 11. Type-out (逐字上屏） — *wired in round 8, with recorded differences*
A result now types out through the core's own plan (rate, varies, mistakes — the More page's switches,
which wrote config nothing read before this round): the bridge queues the plan's strokes through the
engine's own pump, so the pacing is real commits and deletes, not synthetic key events. A key, a click,
a reset or an incoming commit/replace flushes the rest at once (the plan's slips' residue deleted
first); losing the field drops the rest with a log line. The differences from the Mac stand: the Mac's
Typist reads the field as it goes and adapts — here nothing reads the field mid-typing, so if the app
moves the caret the rest still goes to where the caret then stands. Where the client gives no
surrounding text (XIM), the plan's mistakes are not typed at all — deleting a slip there would
delete the wrong characters, since `deleteSurroundingText` is ignored over that bridge — so
type-out is ◐.

### 12. The Rime wrapper's depth — *landed in round 9, two remainders*
The wrapper now does what the Mac's does: deployment runs in the background (a cold user folder takes
keys as Latin at once, candidates when the deployment lands); a settings change (the fuzzy pairs, the
typed characters, the scheme) is followed at focus-in and deployed again; a candidate deleted — by ⌃⌦
or a right-click on its row, both wired in the shell — is deleted in librime, held out by the
removed-candidates Lua filter, and kept on the config's list through the shell's writer, so it survives
a restart; learned words sit in the user dictionary and sync by `allinoneime-config rime-sync`. One
remainder stood into round 10 and fell there: the personal-dictionary *tables* are now authored by a
settings page of the window's own (a Dictionary page over the core's `PersonalDictionaryStore`, the
one dictionary named `userdict`; other dictionaries the store holds are listed, not edited) — an
entry added on the page was the first candidate at the engine's next focus, and removing it on the
page took it back out (acceptance round 10); the follow now watches the store's list as well as the
settings stamp, so an authoring change redeploys like a settings change. What stands: learned-word
sync has no automatic trigger (no iCloud counterpart), so it runs when asked and not otherwise.

### 13. Packaging, updates, onboarding
**The package builds with its data asserted in it (round 11; rebuilt honestly in the review-fix
pass).** `Linux/packaging/` holds `build-deb.sh`, which builds `out/allinoneime_<version>_amd64.deb`:
the release build staged by the Makefile's own install — rime-ice's data and Quick's staged files
(rime-quick's schema/dictionaries, rime-cangjie's base dictionary, rime-essay's `essay.txt`, plus the
shell's `default.custom.yaml` and removed-candidates Lua) installed into
`/usr/share/allinoneime/rime`, so Quick types from the package alone — plus the two things this
platform has no packages for, librime 1.16.1 (its lua/octagram/predict plugins linked into the one
`.so`, verified by symbol at build time) and the Swift runtime, carried under `/usr/lib/allinoneime`
with every binary's and carried library's rpath `$ORIGIN`-relative. `Depends` names the distro
libraries and the runtime tools the shell shells out to (`ibus-gtk3`, `libx11-6`, `alsa-utils`,
`libsecret-tools`, `wl-clipboard`, `xdg-utils`, `xclip`, `libnotify-bin`, …); third-party notices
(rime-ice/quick/cangjie/essay, librime and its plugins, the Swift runtime) ship in
`/usr/share/doc/allinoneime/`; the autostart entry is a declared conffile; `postinst`/`postrm`
refresh the IBus registry cache and the desktop database. `install.sh`/`uninstall.sh` are the
from-source route, removing exactly `packaging/installed-files.txt` (never the voice package's
tree), and the folder's README gives the enable steps that correspond to the Mac's first-run "add
the input source" step.
Round 11 installed an earlier build into a clean state (the owner's explicit go-ahead) and typed
through it — and the clean machine caught what round 10's listing could not: the first package's
binaries could not start at all, missing three Swift libraries (`libswift_Builtin_float`,
`lib_FoundationICU`, `libswiftSynchronization`) that the carried Foundation libraries need and a
build-machine `ldd` never shows as missing. The two-reviewer audit then found the shipped package
carried *no rime data at all* (the Makefile's default data path was wrong, the miss was a log note,
and the build's output was swallowed). The build now shows its output, fails when data is missing,
verifies the staged closure with `ldd` and no `LD_LIBRARY_PATH` (and refuses libraries resolving
to the build machine's trees), and `packaging/check-package.sh` asserts the staged tree and the
finished `.deb` — data incl. Quick, manifest, Depends, conffiles, notices — before the build
reports success. The rebuilt package's clean-state install was then re-run as round 13
(2026-12-10, the owner's go-ahead — the reviewers' release gate): the 69,056,712-byte
`allinoneime_0.7.7_amd64.deb` installed into a clean state (one declared dependency,
`wl-clipboard`, fetched by apt's fix-up), typed `nihao` → 你好， selected candidates, ran
`@improve` end to end against the local Ollama endpoint, and uninstalled clean (129 of 142
paths gone on `dpkg -r`; the rest shared system directories plus one registered conffile that
`dpkg -P` removes). One finding rode along: Quick did not engage in the packaged build via the
CLI-written scheme, though round 12 accepted it on the manual deployment — named in round 13,
root-caused and fixed in round 14 (the cold start forced the schema list back to full pinyin,
and a selection attempted mid-deployment stayed latched off; `ab` then gave Quick candidates
明/閒/晴/日月 on the desktop). pinyinScheme's ◐ stands for its other recorded reasons. The voice package's file-level acceptance remains round 12's; it
was not re-installed in round 13. The updater is ◐ likewise: the schedule-gated check runs and
fetched the live signed manifest (round 12), but a new version arrives as a new package — there is
no self-installing update as on the Mac. A first-run window stands (round 12), and the voice assets
ship as the separate `allinoneime-voice` package (its model hash-pinned at build time). IBus
registration itself works (the component XML installs and the engine is selectable).

### 14. Not portable by nature (said once, plainly)
iCloud sync, Apple Notes/iMessage/EventKit, the Apple on-device model, and the hosted cloud's sign-in are
Apple-ecosystem pieces. Their Linux equivalents, where the product wants them, are new features (gap 8's
destinations, a local model behind the same seam), not ports; nothing here pretends otherwise.

## Order of attack (as agreed by value)

1. **AI main line** — secret store, provider config, `@` commands answering end to end. *(Round 4.)*
2. CLI sessions wiring (gap 2) — the other half of "choose your AI". *(Round 5: aligned, fake-CLI
   verified; the real tools await the owner's sign-in.)*
3. Surrounding text & selection (gap 3) — unlocks the commands' full behaviour. *(Round 5: aligned
   for surrounding-text clients; XIM-class clients degraded as recorded.)*
4. Settings window, AI page first (gap 4). *(Round 6: the AI page and General's core items are in.
   Round 7: all six pages stand; the remainder is the depth behind Week, plugins/extensions and
   Notion resolution, as gap 4 now records it.)*
5. Clipboard history, `@open` search, notes destinations (gaps 6–8). *(Round 6: clipboard history
   aligned for texts, `@open` aligned for name search. Round 7: notes and reminders destinations
   wired and desktop-verified. Round 9: the reminder alarm and the week's counts behind gap 4's
   Week page landed, as gaps 8 and 4 record.)*
6. Voice (gap 5), agent/terminal (gap 9), Rime depth (gap 12), packaging (gap 13). *(Round 7:
   `@agent`'s terminal launching is wired and desktop-verified; its background story stands.
   Round 9: the Rime wrapper's depth landed, as gap 12 records. Round 10: `@open`'s content search
   and pinyin names, the personal-dictionary authoring page, and the built `.deb`. Round 11: the
   `.deb`'s clean-state install acceptance — which caught and fixed a package whose binaries could
   not start on a clean machine, as gap 13 records.)*

The changelog fragment for these rounds' user-visible changes (AGENTS.md rule 15) is written at
`Linux/changes/linux-port.md` — inside `Linux/` because this work is confined there; on merge it
moves to the repository's `changes/linux-port.md` unchanged.

## The ledger （一比一总账， review-fix pass 2026-12-10, round 14 2026-12-10/11)

Every named, checkable item in the inventory above, counted once, with its state after round 12 and
the five-batch review-fix pass. Settings are counted by their 55 indexed spots (not by the ~95
sub-items behind them — that is the counting basis, and it is why this total is 148 and not the ~160
the spot-and-sub-item mix suggests).
Marks: **✓ aligned** (works as the Mac's does, within the differences the gaps record) · **◐ partial**
(works with a recorded degradation, a missing window control, or only a stub/fake counterpart
verified) · **eco** (Apple-ecosystem by nature, gap 14) · **✗ missing**.

The review-fix pass moved 36 items from ✓ to ◐ (104 − 36 = 68, 38 + 36 = 74; eco and ✗ unchanged),
and the batch-6 recheck moved 4 more the same way (apiKey and clipboardHistory in Settings,
improve and translate in Commands — each now carrying the ◐ of the platform piece under it:
68 − 4 = 64, 74 + 4 = 78).
None is a new breakage: most are the ledger's own ◐ definition applied where round 12 had recorded
✓ for stub/fake-verified or degradation-carrying items, and the rest are the pass's deliberate
safety trades (unknown content type not read, generic notification words, concealed copies not
recorded) and, at the pass's end, the rebuilt package awaiting a fresh clean-state install
(since run and passed, round 13). Each ◐ names its reason in
the gaps above.

**Settings — 55 spots: ✓ 34 · ◐ 19 · eco 2 · ✗ 0** (round 14's settings controls: the scheme,
characters, layout, output-language, fuzzy, removed-candidate, English-word, AWS-profile and
Rime-folder spots gained their window controls + CLI/dump fields, desktop-verified round 14;
interfaceLanguage ✓ within the owner-confirmed Chinese/English scope, 2026-12-10, gap 4)
- Common (9): inputLanguages ✓ · pinyinScheme ✓ (round 20: runtime Full→Xiaohe→Quick→Full switching live without IBus restart, held keys replayed, characters reset to follow-system) · chineseCharacters ✓ · switchKey ◐ ·
  candidateLayout ✓ · magicKey ✓ · outputLanguages ✓ · clipboardHistory ◐ (no targets tool → not recorded, gap 6) · autocomplete ✓
- Input & keys (7): fuzzyPinyin ✓ · personalDictionaries ✓ · removedCandidates ✓ ·
  textReplacements eco · englishWords ✓ · codingLanguage ◐ · actionKey ◐ (presets in the window;
  the Option-tap presets are the Mac's gesture, unproven here)
- Suggestions (3): suggestions ◐ (completion sources unwired, gap 10) · suggestionsInsert ✓ ·
  appInserts ✓
- Privacy (7): hideSensitive ✓ · wordsToHide ✓ · appsWithoutAI ◐ (WM_CLASS key space, gap 4) ·
  pageContext ◐ (selection reading's limits, gap 3) · learnEnglishWords ✓ · learned ◐ ·
  installID ✓
- Interface (4): menuBarIcon ◐ · interfaceLanguage ✓ (Chinese/English only, owner-confirmed
  2026-12-10; runtime-composed strings and the CLI stay English by that decision, gap 4) ·
  iCloudSync eco · keyHints ✓
- Advanced (5): typeOut ✓ · useSelection ◐ (selection reading's limits, gap 3) · previousAppSettings ◐ (WM_CLASS key space) ·
  configFile ✓ · rimeFolder ✓
- AI (11): provider ✓ · model ✓ · apiKey ◐ (the Secret Service store's degradation, gap 1) · awsProfile ✓ · baseURL ✓ · testConnection ✓ ·
  rewriteStyles ✓ · improveTranslates ✓ · jargonList ◐ (the library is read and followed since round 14; no window control to open/edit it yet) · questionContinueIn ◐ (no signed-in CLI
  verified, gap 2) · rememberQuestions ✓
- Commands (6): customCommands ✓ · agent ✓ · notes ✓ · plugins ◐ · scriptExtensions ◐ ·
  extensionSources ✓
- About (3): updates ◐ · troubleshoot ◐ · reportIssue ◐

**Commands — 19: ✓ 5 · ◐ 13 · eco 1 · ✗ 0**
- Built in (14): improve ◐ · translate ◐ (the AI pipeline's ◐ below: cloud endpoint unverified, gap 1) · question ◐ (CLI answers unverified signed-in, gap 2) ·
  agent ◐ (background/hand-off gated on sign-in, gap 9) · open ◐ (content index bounded, gap 7) ·
  reply ◐ · note ◐ (Notion target resolvable in the window since round 14; a real token unverified, gap 8) · reminder ◐ (timed Chinese reminder stored with correct due round 19; notification bubble unproved, no server in VM) · js ✓ (round 19: `--run-js` dispatched to QuickJS, 6*7+1→43 live) · tasks ◐ · settings ✓ (round 19: spawn cwd fixed, opens live) · imessage eco · reportIssue ◐ · stats ✓ (round 19: opens This Week page live)
- Plus (5): edit ◐ (round 20: `@edit` is offered in the list and rewrites the text typed after it; the Mac's selection-plus-instruction semantics still need Core, so ◐ stands) · custom ✓ · plugin ◐ · script ◐ · snippet ✓

**Input behaviour — 40: ✓ 24 · ◐ 16 · eco 0 · ✗ 0**
- ✓: full pinyin · shuangpin · the schema list following the config (round 20: runtime switches live) · background deployment (round 20: letters and Space held during deployment replay in order) · the English word engine · candidate paging (index proof below) ·
  number selection · candidate deletion by right-click · candidate deletion by ⌃⌦ · deleted
  candidates persisting · word learning · the fuzzy-pinyin patch · the simplified/traditional patch (國家 typed round 14) · notices (the reminder's/agent's own words over D-Bus, round 14) · drafts kept across focus · the Magic Key list and its filtering ·
  per-command panels · on-device recognition (file-source
  verified, gap 5) · session timers · copy/open outputs · the clipboard panel for texts (round 19: records, opens, picks, commits live) · English word learning · the
  password-field rule (password/PIN/private unread; round 19 widened rule 1: untyped field whose client volunteers surrounding text may have selection read — confirmed by the owner 2026-12-12, gap 3) · Quick （速成； ✓ on the condition its data is present — it ships in
  the package's shared rime folder, gap 13; a pack-only install without the staged data has no Quick)
- ◐: Zhuyin · Wubi · learned-word sync (manual only) · the
  shape-code patch · hands-free voice · the status menu (the IBus panel's, not our own) · the
  panel's input line (an IBus preedit) · composition over the XIM bridge (GTK XIM clients compose
  and commit; native Xt/Xlib XIM clients still receive Latin only — IBus's bridge, not the shell) ·
  selection reading (clients telling no surrounding text, e.g. the XIM bridge, gap 3; the
  unknown-content-type behaviour itself is owner-confirmed intended, not the ◐'s reason) ·
  selection replacement (likewise) · ghost text (gap 10) · type-out (gap 11) ·
  hold-to-talk voice (microphone unverified, gap 5) · per-app learned starts (WM_CLASS key space) ·
  clipboard images (dimensions, no thumbnails, gap 6) ·
  voice live partials (re-recognition, not streaming, gap 5)

Candidate paging's index semantics, proved from the code: the bridge hands the panel model's rows
to the C side in order (`SessionBridge.showPanel`), the C side appends them to the lookup table in
that order and sets the table's cursor to the model's highlighted index (`cb_candidates` in
`IBus/engine.c`), and a click comes back as IBus's `candidate_clicked` index into that same table,
passed unchanged to the session's `.pick(index)` / `.delete(index)`. One index space — absolute in
the rows last shown — on both sides; the table's page size (10) only pages the display and never
renumbers a row, so a click on a later page picks the row it shows. (Mouse paging through a real
GNOME panel remains in the unverified scope at the top.)

**Platform services — 26: ✓ 10 · ◐ 14 · eco 1 · ✗ 1**
- ✓: the clipboard history store (round 19) · the reminder store (round 19) · `@open`'s app index · `@open`'s file-name index · `@open`'s history · notes to a Markdown folder · terminal launching ·
  program-installed answers · the Week stats store · the autocomplete store
- ◐: reminder firing (round 19: watcher fired and stamped; notification bubble unproved, no server in VM) · the Secret Service key store (no keyring → saves fail; rollback untested by fault injection,
  gap 1) · the AI provider pipeline (stub round 4; a real local model round 12; a cloud endpoint
  unverified, gap 1) · Claude sessions (fake round 5; real binary to its sign-in demand round 12,
  gap 2) · Codex sessions (likewise) · Kiro sessions (likewise) · Antigravity sessions (file-based
  sign-in only, gap 2) · `@open`'s content index (bounded, own data excluded, gap 7) · clipboard
  read/write (Wayland path unexercised, gap 6) · the voice recognition service (microphone unverified, gap 5) ·
  contacts (read-only vCard subset, gap 8) · Notion notes (resolve wired round 14; a real token unverified, gap 8) ·
  background agents (`@tasks`' service half: the monitor is built and unit-tested and the panel
  opens; it lists real Claude background sessions, and this machine has none until Claude is
  signed in) · the Claude session hand-off (built and unit-tested; a live hand-off needs a live
  Claude session — the same sign-in gate)
- eco: messages (iMessage)
- ✗: icons on `@open`'s rows — **cannot be done**: IBus's lookup-table protocol carries
  `IBusText` only; the headers put icons on `IBusEngineDesc` and `IBusProperty`, never on a
  candidate. No IBus engine can show one.

**Installer & onboarding — 8: ✓ 6 · ◐ 1 · eco 1 · ✗ 0**
- ✓: the enable-steps README · a first-run window (round 12) · the voice assets in a package
  (the separate `allinoneime-voice` .deb, model hash-pinned) · the `.deb` (rebuilt with data
  asserted in it; clean-state install of this build passed round 13, gap 13) · the uninstall
  path (exercised on the round-13 build: 129/142 paths gone on remove, the conffile on purge) ·
  the clean-state install acceptance itself (round 13, this build)
- ◐: an updater (check verified; installs arrive as packages, gap 13)
- eco: the permission Doctor

**Total — 148 items: ✓ 79 aligned · ◐ 63 partial · eco 5 ecosystem-only · ✗ 1 still missing.**
(34 + 5 + 24 + 10 + 6 = 79; 19 + 13 + 16 + 14 + 1 = 63; Round 21 fixed the 12 tails from the round-20 diff review (5 medium + 7 low: `@open` symlink-escape guard and rescan index cap, scheme-retry and owed-Shift settling, `@edit` no longer persisted, plus settings/keyring/wording tails) and moved nothing — the ledger stands at ✓79 · ◐63, edit stays ◐. Round 20 fixed the 7 round-18 "hard to use" items and 3 small defects and moved 3 back to ✓ (pinyinScheme, schema list following config, background deployment — runtime switching and held-key replay live without IBus restart): 76 + 3 = 79, 66 − 3 = 63. edit stays ◐ (offered and rewrites typed text; selection semantics need Core), reminder firing stays ◐ (bubble unproved). Round 19 fixed the 7 round-18 blockers and moved 6 back to ✓ (js, settings, stats, clipboard panel, clipboard history store, reminder store): 70 + 6 = 76, 72 − 6 = 66. 70 + 72 + 5 + 1 = 148. Round 18's real-user desktop test moved 12 items from ✓ to ◐: pinyinScheme; reminder, js, settings, stats, edit; schema-list following config, background deployment, clipboard panel for texts; clipboard history store, reminder store, reminder firing. See ACCEPTANCE.md round 18. Round 13 moved
the `.deb`, the uninstall path and the clean-state acceptance from ◐ to ✓ (64 + 3 = 67);
round 14 moved 13 more (the settings controls above, reminder + its firing + notices on the
D-Bus notification path, and the simplified/traditional patch): 67 + 13 = 80, 75 − 13 = 62.
The owner's 2026-12-10 confirmations moved 2 more — the password-field rule (rule 1's safe-side
semantics confirmed as intended) and interfaceLanguage (rule 14's Chinese/English-only scope
confirmed, its table completed to that scope): 80 + 2 = 82, 62 − 2 = 60. Selection
reading/replacement did not move: their ◐ is the XIM/no-surrounding-text clients, which no
confirmation removes.)
Quick in the packaged build — round 13's open finding — is fixed and desktop-verified round 14:
the selection attempted during librime's deployment had latched off for the field's life because
level one never reported `.starting` and the engine was never invalidated; both signals are now
the Mac's, and the start writes the settings' own schema list instead of forcing full pinyin.)
The one still missing, by name: icons on `@open`'s rows — not unfinished but impossible on this
platform, for the protocol reason recorded above. Two findings ride along: installing a language
pack through Core's `LanguagePackLibrary` always fails on a GNU-tar system (its `unpack` passes
bsdtar-only flags to `/usr/bin/tar`); the CLI's `pack install` falls back to the same steps with
the system tar, restricted to that known failure, and the fallback is verified. And the published
zh-pinyin 1.0.0 pack contains no Quick data (Core's comments put it in 1.1.0, unpublished); Quick's
data is staged from the same upstreams the pack is built from — and now also ships in the `.deb`'s
shared rime folder — the installed pack winning where it has the file.

**Tests.** The Linux package's suite is the count `swift test` reports on this tree (286 tests at round 19's end, 256 tests at round 15's end (the PR #1 review-fix pass), 227 at round 14's end, 188 at
the review-fix pass's end: the 151 the first four batches left, plus the later batches'
regressions; the old 65/65 and 82 figures in acceptance rounds are those rounds' counts, not
today's). File-size debt (AGENTS.md rule 8, 400 lines of code): `SessionBridge.swift` (one state
machine whose private state every method shares — splitting it into extensions would widen that
state's access for no behaviour gain), `LinuxOpenSearch.swift` (one search class over one index)
and `Settings/allinoneime-settings` (one standalone GTK script, installed as a single file; a
module split changes the install shape) stand over the line with those reasons recorded;
`RimeEngine`/`RimeServiceLinux`, the clipboard, voice and CLI helpers were split under it in this
pass. Shipped Swift contains no `try!`/`as!` (a packaging test greps for them); the shell's
user-facing strings go through `tr()`, the settings window through its translation table
(structural text complete in Chinese/English — interfaceLanguage's confirmed scope, gap 4;
runtime-composed strings stay English), and the CLI is English-only.
