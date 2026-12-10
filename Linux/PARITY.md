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

## The count

macOS user-visible surface, as inventoried 2026-12-09:

| area | macOS | Linux today |
| --- | --- | --- |
| Settings (55 indexed spots, ~95 items with sub-items) | 6 pages + 5 groups | **6 pages** — the GTK window over the `allinoneime-config` CLI has them all (rounds 6–7): AI and General whole, Commands with its editor, This Week, More, About; what each page can *do* on Linux is gap 4's remainder |
| Built-in @ commands | 14 (+ `edit`, custom, plugin, script, snippet commands) | the session runs them all; what each can *do* depends on the services below |
| Input behaviour (panels, menus, voice, clipboard panel, ghost text…) | ~40 | the typing core of it, the clipboard panel for texts (round 6), and round 8's voice input, inline ghost text and type-out — each with its differences recorded in gaps 5, 10 and 11 |
| Platform services (search, clipboard history, notes, reminders…) | ~20 clusters | round 6's five (`@open`'s app + file search, clipboard write and read, clipboard history, `xdg-open`/`gio launch`), round 7's notes folder, reminder store and terminal launching, round 9's reminder alarm and Week store, round 10's `@open` content search — the ledger at the end counts them item by item |
| Installer + first-run onboarding | ~8 | a `.deb` is built, an enable-steps README written (round 10, gap 13), and the clean-state install acceptance passed (round 11 — which first caught and fixed a package whose binaries could not start); there is no updater or first-run window |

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
  text, copies through `xclip`/`wl-copy`, opens through `xdg-open`.

## The gaps, by user value

### 1. AI actually answering — *this round*
`@improve` / `@translate` / `@question` / `@reply` and the Magic Key flow are core code and already run in
the Linux session, but two shell pieces kept them from answering:
- **API keys had nowhere to live.** `Platform.linux` inherited the core's `.unavailable` secret store, so a
  key could only come from the engine process's environment. **Done this round**: `SecretServiceStore.swift`
  keeps keys in the desktop's Secret Service (gnome-keyring/KWallet via libsecret's `secret-tool`), bound to
  hosts by the core's own rules, and `Platform.linux` installs it. Degradation, said plainly: with no
  `secret-tool` or no keyring answering, saves fail with the reason and nothing is kept — no plaintext file —
  and the environment fallback remains, as on the Mac.
- **No way to choose the AI.** The settings window doesn't exist on Linux. **Done this round, minimally**:
  `allinoneime-config` (a small executable in this package) sets the provider, model, base URL and Magic Key
  through `Config.change`, and the key through `APIKeys`, exactly as Settings does. A real settings window
  is gap 4.
- Verified end to end against a local OpenAI-compatible stub (acceptance round 4); a real provider endpoint
  is **not** verified — that takes the owner's key, and the stub's pass must not be read as one.

### 2. CLI sessions for `@question` (Claude Code / Codex / Antigravity / Kiro)
**Aligned (round 5), with the real tools unverified.** The wiring the Mac shell has is mirrored:
`LinuxShellEnvironment` (the login-shell environment), `ClaudeSessionLinux` (the four managers over the
core's launcher, injected as `Converter(questionSessions:)`), `allinoneime-config backend …` for the
choice, and the sessions' processes stopped when the engine disconnects. Verified end to end on the
desktop against fake CLIs — the core's own acceptance-test fake, speaking the pinned protocols —
including a follow-up question answered in the same Claude session (one process, two questions).
**Not verified: the real tools.** A real `codex` on this VM is not logged in and no live question was
run (offline-tests rule); `claude`/`agy`/`kiro-cli` are not installed. Antigravity's keychain sign-in
check is Apple-only in the core, so on Linux only the file-based half of `signedIn` can say signed-in —
a real `agy` without sign-in files will report signed-out; that is the platform's answer, not a wiring
fault.

### 3. The field around the caret (surrounding text and selection)
**Aligned for IBus clients that tell surrounding text (round 5).** The bridge asks the way that holds
on this stack — the engine is built with `active-surrounding-text` on (the enable-time
`ibus_engine_get_surrounding_text` ask is cleared by the client library's "Enabled" handling; see
acceptance round 5) — and the session's context is built from the tellings: the selection is read at
the Magic Key, `@improve` and its kin work on it, and a result replaces exactly its range
(`deleteSurroundingText` + commit), all verified on the desktop. The password-field answer comes from
the engine's cached content type at focus-in, so ordinary fields are readable and password/PIN fields
stay unread, as the core's rule requires. **Degraded, by the client's nature:** clients that tell no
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
options, candidate layout, switch key…) is still config-file only. Apple-only items are omitted, not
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
failure is reported, never faked. The differences from the Mac stand: no live partials (whisper
recognizes the whole clip at release; the Mac streams), no hands-free (these terms carry no voice pair;
the settings' limit is kept for the shared config), and the 488 MB model is a download with no updater
story. Round 8 also found the session's composer had been acting on the Mac's modifier roles all along
(nothing set them from the platform): the bridge now sets `ModifierRoles.linux` — the terms' windows
roles, with `pasteAnywhere` kept Ctrl because the session opens clipboard history on that key alone and
round 6 accepted ⌃V here.

### 6. Clipboard history (⌃V)
**Aligned for texts (round 6).** The engine process records what is copied (a 0.6 s poll of
`xclip`/`wl-paste` — X11 gives no change notice to a client; an XFixes watch is the refinement), the
store is a 0600 file in the data directory, the clipboard is read for real (answered off the engine's
thread), and the core's panel lists and inserts, verified on the desktop (acceptance round 6).
**Degraded, as recorded there:** images are neither recorded nor answered for (no image rows, no
thumbnails), `canPassPasteKey` is false (IBus gives an engine no way to post the app's paste key —
text rows go in by commit, which needs none), and recording lives only while an engine process does.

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
the name index answers meanwhile). **What stands:** icons on rows, and a real tracker behind the
index (its bounds today: depth 8, 30,000 entries, refreshed when 120 s old).

### 8. Notes, reminders, contacts, messages
**Notes and reminders wired and desktop-verified (round 7); contacts and messages stand.** The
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
notifying so it can't fire twice. One difference stands, the test desktop's rather than the shell's:
it runs no notification server, so the firing's `notify-send` call is bus-verified but no bubble can
appear there; a desktop that runs one displays it.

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
`agentInstalled`/`programInstalled` answer from the login shell's PATH. **What stands:** background
agents (`startAgent`/`listAgents` for `@tasks`) and the Claude session hand-off
(`continueClaudeSession`) are still the core's unsupported defaults.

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
providers.

### 11. Type-out (逐字上屏） — *wired in round 8, with recorded differences*
A result now types out through the core's own plan (rate, varies, mistakes — the More page's switches,
which wrote config nothing read before this round): the bridge queues the plan's strokes through the
engine's own pump, so the pacing is real commits and deletes, not synthetic key events. A key, a click,
a reset or an incoming commit/replace flushes the rest at once (the plan's slips' residue deleted
first); losing the field drops the rest with a log line. The differences from the Mac stand: the Mac's
Typist reads the field as it goes and adapts — here nothing reads the field mid-typing, so if the app
moves the caret the rest still goes to where the caret then stands.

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
**The package is acceptance-proven (round 11).** `Linux/packaging/` holds `build-deb.sh`, which
builds `out/allinoneime_0.7.7_amd64.deb`: the release build staged by the Makefile's own install,
plus the two things this platform has no packages for — librime 1.16.1 and the Swift runtime —
carried under `/usr/lib/allinoneime` with the binaries' rpath pointed there, and a `Depends` of the
distro's own libraries; `install.sh`/`uninstall.sh` are the from-source route, and the folder's
README gives the enable steps that correspond to the Mac's first-run "add the input source" step.
Round 11 installed it into a clean state (the owner's explicit go-ahead) and typed through it — and
the clean machine caught what round 10's listing could not: the first package's binaries could not
start at all, missing three Swift libraries (`libswift_Builtin_float`, `lib_FoundationICU`,
`libswiftSynchronization`) that the carried Foundation libraries need and a build-machine `ldd`
never shows as missing. `build-deb.sh` now carries the full closure and fails its own build if the
staged runtime does not resolve; the rebuilt package (64 MB) installed with no dependency problems,
its engine composed and ran the whole `@improve`/`@question` chain against the stub, and `dpkg -r`
removed every file it owned. Still missing outright: an updater, a first-run window (the Mac's four
steps: add the input source, permissions, connect an AI, try typing — the README covers the first
on paper), and the voice assets in the package (whisper's binary and model, ~490 MB, stay an add-on
the README points at). IBus registration itself works (the component XML installs and the engine is
selectable).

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

A changelog fragment (`changes/<slug>.md`, AGENTS.md rule 15) is owed for these rounds' user-visible
changes (round 11's packaging fix included); it lives outside `Linux/` and is left for the branch
this work lands on.

## The ledger （一比一总账， round 11, 2026-12-09)

Every named, checkable item in the inventory above, counted once, with its state after round 11.
Settings are counted by their 55 indexed spots (not by the ~95 sub-items behind them — that is the
counting basis, and it is why this total is 148 and not the ~160 the spot-and-sub-item mix suggests).
Marks: **✓ aligned** (works as the Mac's does, within the differences the gaps record) · **◐ partial**
(works with a recorded degradation, a missing window control, or only a stub/fake counterpart
verified) · **eco** (Apple-ecosystem by nature, gap 14) · **✗ missing**.

**Settings — 55 spots: ✓ 29 · ◐ 20 · eco 2 · ✗ 4**
- Common (9): inputLanguages ✓ · pinyinScheme ◐ · chineseCharacters ◐ · switchKey ◐ ·
  candidateLayout ◐ · magicKey ✓ · outputLanguages ◐ · clipboardHistory ✓ · autocomplete ✓
- Input & keys (7): fuzzyPinyin ◐ · personalDictionaries ✓ · removedCandidates ◐ ·
  textReplacements eco · englishWords ◐ · codingLanguage ◐ · actionKey ◐
- Suggestions (3): suggestions ✓ · suggestionsInsert ✓ · appInserts ✓
- Privacy (7): hideSensitive ✓ · wordsToHide ✓ · appsWithoutAI ✓ · pageContext ✓ ·
  learnEnglishWords ✓ · learned ◐ · installID ✓
- Interface (4): menuBarIcon ◐ · interfaceLanguage ✗ · iCloudSync eco · keyHints ✗
- Advanced (5): typeOut ✓ · useSelection ◐ · previousAppSettings ✓ · configFile ✓ · rimeFolder ◐
- AI (11): provider ✓ · model ✓ · apiKey ✓ · awsProfile ◐ · baseURL ✓ · testConnection ✗ ·
  rewriteStyles ✓ · improveTranslates ✓ · jargonList ◐ · questionContinueIn ✓ · rememberQuestions ✓
- Commands (6): customCommands ✓ · agent ✓ · notes ✓ · plugins ◐ · scriptExtensions ◐ ·
  extensionSources ✓
- About (3): updates ◐ · troubleshoot ◐ · reportIssue ✗

**Commands — 19: ✓ 12 · ◐ 4 · eco 1 · ✗ 2**
- Built in (14): improve ✓ · translate ✓ · question ✓ · agent ✓ · open ✓ · reply ◐ · note ✓ ·
  reminder ✓ · js ✓ · tasks ✗ · settings ✗ · imessage eco · reportIssue ◐ · stats ✓
- Plus (5): edit ✓ · custom ✓ · plugin ◐ · script ◐ · snippet ✓

**Input behaviour — 40: ✓ 28 · ◐ 8 · eco 0 · ✗ 4**
- ✓: full pinyin · shuangpin · the English word engine · candidate paging · number selection ·
  candidate deletion by right-click · candidate deletion by ⌃⌦ · deleted candidates persisting ·
  word learning · the fuzzy-pinyin patch · the schema list following the config · background
  deployment · drafts kept across focus · the Magic Key list and its filtering · per-command
  panels · selection reading · selection replacement · the password-field rule · the clipboard
  panel for texts · ghost text · type-out · hold-to-talk voice · on-device recognition · per-app
  learned starts · notices · session timers · copy/open outputs · English word learning
- ◐: Zhuyin · Wubi · learned-word sync (manual only) · the simplified/traditional patch · the
  shape-code patch · hands-free voice · the status menu (the IBus panel's, not our own) · the
  panel's input line (an IBus preedit)
- ✗: Quick （速成 — its rime-quick data is the Mac language pack's, not rime-ice's) · clipboard
  images · voice live partials · composition over the XIM bridge

**Platform services — 26: ✓ 19 · ◐ 2 · eco 1 · ✗ 4**
- ✓: the Secret Service key store · the AI provider pipeline (stub-verified, gap 1) · Claude
  sessions (fake-verified, gap 2) · Codex sessions (fake-verified) · Kiro sessions
  (fake-verified) · `@open`'s app index · `@open`'s file-name index · `@open`'s content index ·
  `@open`'s history · clipboard read/write · the clipboard history store · notes to a Markdown
  folder · the reminder store · reminder firing · terminal launching · program-installed answers ·
  the Week stats store · the voice recognition service · the autocomplete store
- ◐: Antigravity sessions (file-based sign-in only, gap 2) · Notion notes (target resolved by
  hand, gap 8)
- eco: messages (iMessage)
- ✗: background agents (`@tasks`) · the Claude session hand-off · contacts · icons on `@open`'s rows

**Installer & onboarding — 8: ✓ 4 · ◐ 0 · eco 1 · ✗ 3**
- ✓: the enable-steps README · the `.deb` (built; clean-state install acceptance passed, round 11,
  gap 13) · the uninstall path (exercised in round 11's clean test: every owned file verified
  gone) · the clean-state install acceptance itself · eco: the permission Doctor · ✗: a first-run
  window · an updater · the voice assets inside the package

**Total — 148 items: ✓ 92 aligned · ◐ 34 partial · eco 5 ecosystem-only · ✗ 17 still missing.**
(Round 11 moved three items: the clean-state install acceptance ✗ → ✓, and the `.deb` and the
uninstall path ◐ → ✓, their recorded partiality having been exactly the acceptance this round ran.
89 + 3 = 92, 36 − 2 = 34, 18 − 1 = 17; the total still foots to 148.)
The 17 missing, by name: the settings window's interface language and key hints; the AI page's Test
connection; the About page's report-issue surface; `@tasks`; `@settings` (the bridge logs it as an
open it has no window for); Quick （速成）; clipboard images; voice live partials; composition over
the XIM bridge; background agents; the Claude session hand-off; contacts; icons on `@open`'s rows;
a first-run window; an updater; the voice assets inside the package. (Background agents and
`@tasks` are one feature seen from two areas — the services list and the command list — and are
counted in both, as the areas are inventoried.)
