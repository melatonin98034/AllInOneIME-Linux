# AllInOneIME Linux — first real-desktop typing acceptance

Date: 2026-12-08 21:02–21:13 PT. Machine: this VM (Ubuntu 24.04.5 LTS, 4 CPU,
7.8 GiB RAM, 7.0 GiB free disk). Repo: `~/workspace/allinoneime-linux-port/`
(public MicroZ-LLC/AllInOneIME, commit 77e7edb). Swift 6.4.1 at
`~/swift-toolchain-6.4/`. No commit, no push, no change to Core or librime.
Engine under test: the existing `StandInEngine` (3-word dictionary:
`nihao` -> 你好/拟好, `wo` -> 我/窝, `jintian` -> 今天/金天).

**Verdict: NOT PASSED.** The desktop environment works and the engine
registers, spawns and takes keys — but no preedit and no candidate window ever
appeared, no Chinese character was ever committed, and the engine process
segfaulted three times (see `CRASH-LOG.md`). Details below.

## 1. Desktop environment (works)

Minimal stack, deliberately no GNOME/KDE (a full desktop would cost hundreds of
MiB more RAM and disk on this 7.8 GiB VM; this stack runs in ~200 MiB):

| piece | package / command | notes |
| --- | --- | --- |
| X server | `Xvfb` (already installed) | `Xvfb :99 -screen 0 1280x800x24 -ac` |
| window manager | `openbox` 3.6.1 | `apt install --no-install-recommends openbox` |
| editor | `mousepad` 0.6.1 (GTK3) | light; GTK3 was already present |
| screenshots | `scrot` 1.10 | `DISPLAY=:99 scrot file.png` |
| synthetic keys | `xdotool` 1:3.20160805.1-5build1 | `xdotool type --delay 180 …`, `xdotool key …` |
| clipboard readback | `xclip` 0.13-3 | `xclip -o -selection clipboard` after Ctrl+A/Ctrl+C |
| misc | `x11-apps` (xclock, xev), `dbus-x11` (`dbus-launch`) | |
| IBus GTK3 IM module | **`ibus-gtk3` 1.5.29-2** | **missing at first — see §4.1** |

Install (one command, `apt-get update` first; the nodesource repo 403s behind
this VM's proxy and is ignored, the Ubuntu archive works):

```sh
sudo apt-get install -y --no-install-recommends openbox mousepad scrot xdotool \
  x11-apps dbus-x11 xclip ibus-gtk3
```

CJK fonts were already present (`fonts-noto-cjk`, Noto Serif CJK).

Startup order (scripted in `start-desktop.sh` in this directory; it writes
`session.env`, which every later shell must `source` — the file and the
`*.pid` files beside it are per-run state the script regenerates, not
artifacts kept in the tree, so their absence between runs is expected):

1. `Xvfb :99 -screen 0 1280x800x24 -ac`
2. `eval "$(dbus-launch --sh-syntax)"` (a session bus; `dbus-run-session`
   would also do, but a plain `dbus-launch` keeps the address in a file)
3. `export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus`
4. `openbox`
5. `ibus-daemon --daemonize --xim --panel=/usr/libexec/ibus-ui-gtk3`
   (see §4.2 — the non-daemonized form dies when its parent shell exits)
6. `ibus engine allinoneime`
7. `mousepad`

Build/install of the engine (unchanged sources, rebuilt to confirm fresh):

```sh
export PATH=$HOME/swift-toolchain-6.4/usr/bin:$PATH
make -C Linux/IBus            # swift build + C link, both clean
sudo make -C Linux/IBus install   # /usr/libexec/allinoneime-ibus,
                                  # /usr/share/ibus/component/allinoneime.xml,
                                  # resource bundle beside the binary
```

## 2. What was verified working

- `ibus list-engine` lists `allinoneime - AllInOneIME`; `ibus engine
  allinoneime` sets it; `ibus engine` reports it.
- On mousepad focus the daemon spawns `/usr/libexec/allinoneime-ibus --ibus`
  (seen in `ps`), and `ibus-ui-gtk3` (the panel) is running.
- Letter keys reach the engine: with a live engine, typing `n` / `ni` leaves
  the document buffer unmodified (title bar shows no `*`, clipboard empty) —
  the keys are consumed, not passed through as plain text.
- A bare focus change between two live windows (mousepad -> xclock, no
  composition) does NOT crash the engine.

## 3. Acceptance steps and results

| # | step | expected | observed | result |
| --- | --- | --- | --- | --- |
| 1 | type `nihao` in mousepad | preedit `nihao` (underlined) + candidate window with 你好 / 拟好 | no preedit, no candidate window; keys consumed (buffer unmodified) | **FAIL** |
| 2 | Space | commit 你好 | (never reached — no composition visible; in the run where the engine had died by then, Space produced plain `hiona `) | **FAIL** |
| 3 | type `wo` + `2` | commit 窝 (2nd candidate) | not reached | — |
| 4 | type `jintian`, Backspace ×2, Esc | input shortens, then Esc clears composition, nothing committed | not reached | — |
| 5 | switch to English (engine switch) | plain ASCII typing | not reached (no in-engine toggle exists — see §4.4) | — |
| 6 | focus change mid-composition | composition cancelled cleanly, engine stays up | **engine segfaults** (crash 2) | **FAIL** |
| 7 | close/kill the focused app | engine survives | **engine segfaults** (crash 1) | **FAIL** |

Screenshots (`shots/` in this directory): `01` desktop+mousepad;
`02`/`04`/`06`/`07` `nihao` typed with no preedit/candidates;
`08` the `hiona ` aftermath; `10` `nahio`; `12` `ni` composing (empty field);
`14` `n` with a fresh engine (empty field). Clipboard readbacks:
`hiona ` and `nahio` after the crashes.

## 4. Problems found

### 4.1 `ibus-gtk3` was not installed — keys bypassed IBus entirely (environment, fixed)

The base `ibus` package does not ship the GTK3 IM module: there was no
`im-ibus.so` in `/usr/lib/x86_64-linux-gnu/gtk-3.0/3.0.0/immodules/`.
With `GTK_IM_MODULE=ibus` set but the module absent, GTK silently fell back
to its simple IM module and every key went straight into the document as plain
text (`nihao` appeared literally, document marked modified). Installing
`ibus-gtk3` fixed the module lookup (`im-ibus.so` present, in the immodules
cache). **Lesson for the real install: the Linux package must depend on
`ibus-gtk3` (and `ibus-gtk` for GTK2 apps), not just `ibus`.**

### 4.2 Non-daemonized `ibus-daemon` exits when its parent shell exits (environment, worked around)

`ibus-daemon` without `--daemonize` watches its parent process and logs
`The parent process died.` ~3 s after the launching shell exits, then quits.
That killed the daemon twice during setup (each `exec` call's shell exiting).
Fix: run it daemonized — `ibus-daemon --daemonize …` — which survives, or keep
it under a long-lived parent. `start-desktop.sh` now uses `--daemonize`.
(Daemonized `--verbose` output goes nowhere, so crash evidence was captured
by running one foreground daemon under a persistent shell instead.)

### 4.3 Engine segfaults in `cb_candidates` on reset / focus-out (PRODUCT BUG — the blocker)

Three identical SIGSEGV dumps (full stacks in `CRASH-LOG.md`): fault in
`ibus_lookup_table_clear(engine->table)` inside `cb_candidates`
(`Linux/IBus/engine.c`), reached from `CBridgeClient.updateCandidates`
(`IBusBridgeC.swift:73`) <- `SessionBridge.showPanel` (`SessionBridge.swift:213`)
<- `SessionBridge.apply` <- `SessionBridge.reset()` (`:79`, crashes 2 and 3)
or `SessionBridge.focusOut()` (`:63`, crash 1). Trigger: the session answers a
blur/cancel with a panel update while a composition is active and the engine is
being reset or its client has died. Bare focus-out with no composition does not
crash. After the crash the daemon reports `No engine is set`, and later
keystrokes land in the document directly and out of order (`hiona `, `nahio`).

This is in the Linux shell's IBus glue (`IBus/engine.c`,
`Sources/AllInOneIMELinux/IBusBridgeC.swift`, `SessionBridge.swift`) — not in
Core and not in librime. The headless smoke tests never drive focus-out/reset
against a live IBus engine, which is why it was not caught. Per repo rule 20
this is a reproduced bug: it needs a fix in the shell (guard the candidate
update against a torn-down engine / a NULL lookup table) plus a regression
reproduction, verified by this same desktop run passing. No code was changed
here.

### 4.4 No preedit / candidate window ever appeared, even with a live engine (unresolved — possibly the same bug, possibly a second one)

With a fresh, live engine, typing `n` / `ni` consumed the keys but showed
nothing: no underlined preedit in the field, no lookup-table window from the
panel. The headless smoke tests assert the bridge emits preedit + candidates,
so the bridge side should produce them; whether the C callbacks' updates reach
the client was not established (a `dbus-monitor` capture of the IBus traffic
was cut short by a shell mix-up and not retried). This may be a consequence of
the same teardown bug (updates failing silently once the engine is half-dead)
or a separate delivery problem. It must be re-checked after the crash is
fixed: type `nihao` and expect the preedit and the 你好/拟好 window.

### 4.5 No in-engine Chinese/English toggle exists in the skeleton (known gap)

`StandInEngine.ascii` defaults to false and nothing in the bridge toggles it
from a key (Shift is only a modifier; no `setAsciiMode` call site). Switching
languages today means switching the IBus engine (e.g.
`ibus engine xkb:us::eng` and back). That path was not exercised because the
acceptance failed earlier. The macOS shell's toggle key needs a Linux
equivalent before this can be called done.

### 4.6 Minor environment notes

- `pkill -f 'ibus-daemon'` / `pkill -f 'dbus-monitor …'` matches the invoking
  shell's own command line and kills it — use `pkill -x` or kill by PID.
- `pkill -x mousepad` leaves a "previous session did not end normally"
  restore dialog on next launch; click No (button at ~415,455 on 1280×800).
- mousepad warns about running as root (red banner); harmless here.
- AT-SPI warnings (`org.a11y.Bus` not provided) in daemon/extension logs are
  noise; no accessibility bus on this minimal desktop.

## 5. What is still missing for "really usable"

1. **Fix the `cb_candidates` segfault (§4.3)** — the blocker. Without it the
   engine dies on the most ordinary actions (switching windows mid-composition,
   closing the app).
2. **Re-run this acceptance after the fix** and confirm: preedit shows,
   candidate window shows 你好/拟好, Space commits 你好, digit selection,
   Backspace, Esc, and the focus-change/close cases all pass.
3. **Real librime engine** (in progress with a colleague) — the stand-in knows
   three words; it cannot be the acceptance for real pinyin.
4. **IBus surrounding text** (not wired — `SessionBridge` notes it): ranged
   replacement falls back to plain insertion; selection-as-input and per-app
   drafts wait on it.
5. **Chinese/English toggle** (§4.5) and the rest of `SessionServices.linux`
   (search providers, terminal agents, notes/reminders/contacts/messages,
   clipboard history, voice, pointer/key watches are still no-ops).
6. **Settings UI, packaging/installer** (dependency on `ibus-gtk3`,
   component install, autostart) — none exists yet.
7. **Test app variety**: only mousepad (GTK3) was tried; Qt/GTK2/X11 apps
   (XIM path) still untested.

---

# Second acceptance — 2026-12-09: crash fixed, typing PASSED

Same stack as the first run (Xvfb + openbox + mousepad + ibus-gtk3, scripted
by `start-desktop.sh`), engine built from the current tree with the
`engine.c` fix described in `CRASH-LOG.md` ("Resolution — 2026-12-09").
One environment correction versus the first run: the config the engine
actually reads is `/root/.config/allinoneime/config.json` (CorePaths' home
is the passwd entry, not `$HOME` — see CRASH-LOG), and it now holds
`{"inputLanguages": ["zh", "en"], "defaultInput": "zh"}` — a user who added
Chinese. Without it the session starts in English and no composition is
possible at all, which accounts for the first run's §4.4 as observed here.

| # | step | result |
| --- | --- | --- |
| 1 | type `nihao` | preedit `nihao` underlined in the field, candidate window with 你好 (highlighted) / 拟好 — **PASS** (`shots/fix-01-nihao.png`, `shots/final-01-nihao.png`) |
| 2 | Space | 你好 committed — **PASS** (clipboard readback `你好窝`, then `你好我`) |
| 3 | type `wo`, press `2` | 窝 committed (2nd candidate) — **PASS** |
| 4 | type `jintian`, Backspace ×2, Esc | 今天/金天 composed (`shots/fix-03-jintian.png`); input shortened, Esc dropped the composition, nothing committed — **PASS** |
| 5 | switch to English | still no in-engine toggle (§4.5 stands; IBus engine switching is the way) — known gap, unchanged |
| 6 | focus change mid-composition (type `ni`, focus xclock, back) | **no crash**; the composition is *kept* across the switch (the product's draft retention: typing resumes into `ni…`), Esc drops it, typing continues normally — **PASS** |
| 7 | kill the focused app mid-composition | **no crash**; engine process alive, `ibus engine` still `allinoneime`; relaunched mousepad composes again (`jintian` + Space → 今天） — **PASS** |

The old crash triggers (reset/focus-out/app-death as a *second* candidate
update) were all re-run; the engine survived every one. The Swift package's
tests still pass 4/4 (`make -C Linux/IBus test`).

Still open (unchanged from §5): the in-engine Chinese/English toggle,
surrounding text, the rest of `SessionServices.linux`, settings UI and
packaging. The librime engine is task two of the same day; its state is in
the session report (build not started — see the note below).

> Note, 2026-12-09: librime 1.16.1 has **no official Linux prebuilt**
> (GitHub release `1.16.1` ships macOS/Windows assets only — verified
> against the release API), so it must be built from the source tarball
> with the release's three plugins (hchunhui/librime-lua,
> lotem/librime-octagram, rime/librime-predict). The tarball and the
> rime-ice `2026.06.30` full.zip are downloaded (the zip's SHA-256 matches
> the root Makefile's pinned `RIME_ICE_SHA256`); the plugin clones are in
> place (lua 40a9217, octagram 57d18b9, predict 920bd41). The build itself
> was stopped before it started by an execution-risk check on the cloned
> plugin content and is waiting on an explicit go-ahead; nothing of
> librime is built or installed yet, and the shell still runs on
> `StandInEngine`.

---

# Third acceptance — 2026-12-09: librime 1.16.1 wired, real pinyin PASSED

The note at the end of the second acceptance is superseded: the user gave the
explicit go-ahead ("构建 librime 1.16.1 + 三个官方插件", 2026-12-09 09:30 PT)
and the build went ahead. Level one is now the real engine.

## What was built and installed

- **librime 1.16.1 from the official source tarball** (no official Linux
  prebuilt exists — see the second acceptance's note). CMake release build,
  prefix `/usr/local`. The release's three plugins were already cloned under
  `plugins/` (librime-lua `40a9217`, librime-octagram `57d18b9`,
  librime-predict `920bd41`) and the configure found all three
  (`rime_plugins_modules: lua;octagram;predict`, merged into the one library).
  Evidence it is 1.16.1 and the plugins are in:
  - `/usr/local/lib/librime.so.1.16.1` (5,720,568 bytes); `rime.pc` says
    `Version: 1.16.1`; tools (`rime_deployer`, `rime_dict_manager`,
    `rime_patch`, `rime_table_decompiler`) in `/usr/local/bin`.
  - `strings librime.so.1.16.1` shows `rime_require_module_lua` /
    `LuaTranslator`, `rime_require_module_grammar` (octagram),
    `rime_require_module_predict`.
  - System deps as the previous round left them (boost 1.83, glog, leveldb,
    marisa, opencc, yaml-cpp, lua 5.4). Ubuntu's librime 1.10.0 was not used.
  - The first `cmake --build -j4` run died mid-build with no error in the
    log (interrupted); an incremental `-j3` rerun completed it, exit 0.
- **Data**: rime-ice `2026.06.30` full.zip (SHA-256
  `675d23b0…6c46ac`, the root Makefile's pinned `RIME_ICE_SHA256`) unpacked
  and installed to `/usr/share/allinoneime/rime` (49 MB) by
  `make -C Linux/IBus install` (new step; `RIME_ICE_DIR` names the unpacked
  folder). The user folder `/root/.config/allinoneime/rime` (CorePaths'
  passwd home, as with `config.json`) got the schema-list patch
  (`default.custom.yaml`: only `rime_ice`, the root package's
  `Resources/rime` words) and was **pre-deployed with
  `rime_deployer --build`** (26.6 s): `build/` holds `rime_ice.*.bin` plus
  its dependencies `melt_eng` and `radical_pinyin`, compiled by librime
  itself.

## The bridge (all changes inside `Linux/`; Core and the macOS shell untouched)

- `Sources/CRimeLinux/` — a system-library target in the core `CRime`'s
  shape: the same official 1.16.1 headers in `include/`, a `shim.h`, and a
  modulemap (`link "rime"`, `pkgConfig: "rime"` so SwiftPM's own links —
  the tests — find `/usr/local/lib`; without it `swift test` failed with
  `cannot find -lrime`).
- `Sources/AllInOneIMELinux/RimeEngine.swift` — `RimeServiceLinux`
  (process-wide setup/initialize/start_maintenance, once; the first engine
  waits out the deployment — with the pre-deployed dictionaries that is
  moments) and `RimeEngine`, one librime session per field implementing
  `PinyinEngine` directly against the C API (process key, commit, context →
  snapshot with labels/pages, select on page, schema select with the
  deployed check, commit composition, ascii mode). Deliberately not wired
  yet, as its header says: the Mac wrapper's personal dictionaries, English
  words among the candidates, the removed-candidates Lua filter (so
  `deleteCandidate`/`setRemovedCandidates` keep the protocol defaults) and
  redeploys.
- The injection point: `SessionServices.linux(engine:)` now takes
  `any PinyinEngine`; `SessionBridge`'s convenience init defaults to
  `RimeEngine()`. `StandInEngine` stays as the tests' engine and the
  fallback — hand one to `SessionBridge` and level one is the stand-in
  again. The four bridge tests still pass 4/4 (`swift test`), unchanged:
  they construct the stand-in explicitly.
- `LinuxPaths.rimeSharedDir` / `rimeUserDir` name the two folders
  (`ALLINONEIME_RIME_SHARED_DIR` / `ALLINONEIME_RIME_USER_DIR` override).
- `IBus/Makefile`: links `pkg-config --libs rime`; installs the rime-ice
  data; and the engine binary now depends on the `swift` target for real
  (a Swift-only change previously left a stale binary — it bit this round:
  the first `make` after the Swift changes silently kept the 17:13 binary).

## Typing results (same Xvfb + openbox + mousepad stack, `start-desktop.sh`)

Engine under test: `/usr/libexec/allinoneime-ibus` linked against
`/usr/local/lib/librime.so.1` (ldd-verified). Mousepad showed its
session-restore dialog first (the script's `pkill` had killed the previous
one); dismissed with "No" before typing.

| # | step | result |
| --- | --- | --- |
| 1 | type `jintian` | preedit `jin tian` (rime-ice's segmentation), candidates 今天 (highlighted) / 金田 / 浸提 / 近体 / 进 — **PASS** (`shots/rime-02-now.png`) |
| 2 | Space, type `tianqi`, Space, type `bucuo`, Space | continuous sentence, word by word; the `bucuo` page shows rime-ice's Lua emoji filter alive （不错 / 👍 / 不粗 / 不 / 🤷, `shots/rime-03-bucuo.png`); clipboard readback **今天天气不错** — **PASS** |
| 3 | type `shi` | page 1: 是 / 时 / 事 / 实 / 十 (`shots/rime-05-shi-page1.png`) — **PASS** |
| 4 | Page_Down | page 2, entirely different: 🔟 / 师 / 使 / 屎 / 💩 (`shots/rime-06-shi-page2.png`) — **PASS** |
| 5 | press `2` on page 2 | 师 committed; clipboard readback **师** — **PASS** |
| 6 | type `ni`, focus xclock, focus back | **no crash** (engine processes alive throughout, `ibus engine` still `allinoneime`); the composition is kept across the switch （你 / 尼 / 泥 / 逆 / 拟， `shots/rime-07-focus-switch.png`), as the product's draft retention has it — **PASS** |
| 7 | Esc, type `hao`, Space | 好 committed (clipboard readback) — typing normal after the switch — **PASS** |

Still open (unchanged in kind): the in-engine Chinese/English toggle is the
session's own (Shift-tap and the layout output work as the core drives
them; not separately exercised here), surrounding text, the rest of
`SessionServices.linux`, settings UI and packaging — plus the RimeEngine
follow-ups listed above (personal dictionaries, removed candidates,
redeploy on settings change, background deployment instead of the first
engine's wait).

---

# Fourth acceptance — 2026-12-09: the AI main line PASSED (against a local stub)

The owner's goal for this round: parity with macOS, phase one — the gap list
(`Linux/PARITY.md`, written this round from a full inventory: ~160 macOS
user-visible feature points; the typing core was already aligned) and then the
first main line: AI service configuration + the Magic Key / @ commands,
end to end in the Linux engine.

**Environment note.** This VM's root filesystem had been rebuilt since round
3: `/usr/local` (librime), `/usr/libexec` (the engine), the desktop stack and
even `ibus` were gone; only the workspace persisted. Everything was rebuilt
before the acceptance could start: the apt packages of rounds 1–3 plus
`libibus-1.0-dev`, `libsecret-1-dev`, `libsecret-tools`, `gnome-keyring`
(the trimmed apt index lives in `~/.apt-trim` — /tmp is a 512 MiB tmpfs and
the full index overflows it), and librime 1.16.1 from the official source
tarball with the release's three plugins (lua `40a9217`, octagram `57d18b9`,
predict `920bd41`; configure found all three, `rime.pc` says 1.16.1,
`/usr/local/lib/librime.so.1.16.1`). rime-ice 2026.06.30 re-downloaded, its
SHA-256 checked against the root Makefile's pin, plus the product's
`Resources/rime/default.custom.yaml`. The engine was reinstalled with
`make -C IBus install` and links both librime and libsecret (ldd-verified).

## What was built (all inside `Linux/`; Core and the macOS shell untouched)

- **The secret store** (`Sources/AllInOneIMELinux/SecretServiceStore.swift`,
  `Sources/CSecretService/`, `Sources/CLibSecret/`): the core's
  `SecretStore` closures over libsecret's synchronous API (its entry points
  are variadic, hence the thin C layer with fixed signatures). Items ride
  under the core's service name with the provider as account; the host
  binding, ending, save time and created/modified stamps ride as attributes.
  `Platform.linux` installs it. With no keyring answering, saves fail with
  the keyring's reason and nothing is kept — no plaintext fallback.
  Two real bugs were found and fixed on the way, both reproduced first:
  (1) libsecret's `secret_item_get_created/modified` handed back a garbage
  `GDateTime` that crashed `g_date_time_to_unix` in the test runner — the
  stamps now ride as attributes set at save time instead; (2) a service-wide
  search can fail wholesale when gnome-keyring's in-memory index holds a
  deleted item's path (seen after many rapid store/clear cycles; a daemon
  restart rebuilt the index) — the store now also provides the core's
  throwing `listing`, so a caller moving keys never mistakes an unlistable
  keyring for an empty one. `secret-tool` was tried first and dropped: its
  `search` prints no attributes on this build, so accounts/attributes can't
  be answered through it.
- **`allinoneime-config`** (new executable target): the settings entry point
  until there is a settings window — provider, model, base URL and Magic
  Key through the core's `Config.change`, the key through `APIKeys`, exactly
  as the Mac's Settings writes them.
- **The wake fix** (`SessionBridge.swift`): the session's `deliver` queued
  its answers but never called `onWake`, so an asynchronous result — a
  conversion's, above all — sat in the inbox until the next keypress and
  the panel never changed. First desktop run of this round showed it
  exactly (the request reached the stub, the panel kept the original
  sentence). `deliver` now wakes the engine's loop; a headless regression
  test (`SessionBridgeAITests`, stub on-device model) covers it.

## Configuration used (all through the new CLI, as a user would)

```
allinoneime-config provider openai
allinoneime-config base-url http://127.0.0.1:18099/v1
allinoneime-config model stub-1
allinoneime-config key set        # an obviously fake key, from stdin
allinoneime-config show           # → provider openai, model stub-1, base URL as above,
                                  #   API key: set (kept in the secret store), Magic Key: @
```
(`inputLanguages`/`defaultInput` were set to zh-first in the same
`config.json` directly, as in round 2 — the CLI's slice is the AI settings.)
gnome-keyring runs on the desktop's bus, unlocked with an empty password;
the provider is `acceptance/stub-openai.py`, a local OpenAI-compatible stub
streaming three fixed lines (the repo's rule: tests stub the provider). **A
real provider endpoint is not verified — that takes the owner's key, and
this round's pass must not be read as one.**

## Results (`acceptance/drive-ai.sh`, same Xvfb + openbox + mousepad stack)

| # | step | result |
| --- | --- | --- |
| 1 | type `@` | the command list opens in the IBus table: improve / translate / question / open / reply / note / reminder… — **PASS** (`shots/ai-01-magic-key-list_000.png`) |
| 2 | type `improve`, Return, compose `jintian tianqi bucuo women chuqu zouzou ba` word by word | the command's line holds 今天天气不错我们出去走走把 — **PASS** (`shots/ai-03-improve-input_000.png`) |
| 3 | Return | the request reaches the stub (its log: model `stub-1`, `stream: true`, `authorization_present: true` — the key came from the keyring — 14 messages, the sentence last); the panel shows the original plus the stub's three versions, the first highlighted — **PASS** (`shots/ai-04-improve-results_000.png`) |
| 4 | Return | the first version commits into mousepad; clipboard readback **今天天气晴朗，正是出门走走的好时候。** — **PASS** (`shots/ai-05-improve-committed_000.png`) |
| 5 | `@question`: `@` + `jintian tianqi zenmeyang` + Return | a clean second request (2 messages, the question last); the panel shows `Q: 今天天气怎么样` and the streamed `A:` with the stub's lines — **PASS** (`shots/ai-07-question-answer_000.png`) |
| 6 | regression: plain pinyin after everything | `nihao` + Space commits 你好 (clipboard readback) — **PASS** (`shots/ai-08-pinyin-sanity.png`) |

Tests: `swift test` 7/7, three runs in a row — the four bridge tests of
rounds 1–3, the wake regression test, and two Secret Service tests that
round-trip a fake key through the real keyring (write/read/attributes/host
binding/setComment/delete, and `APIKeys` save/load/source through the
store). The suite's tests stand down when no keyring answers; here they ran
for real. One flake was found and fixed on the way: the two secret tests
shared one throwaway account and, running in parallel, deleted each other's
item — each test now has its own account.

Still open (unchanged in kind, and now ordered in `PARITY.md`): the CLI
session backends for `@question` (Claude Code/Codex/Antigravity/Kiro —
core-complete, shell-unwired), surrounding text and selection, the settings
window, clipboard history, a real `@open` index, notes destinations, voice,
and packaging. The fake key this round used stays in this VM's keyring
under the `openai` account, pointing at the stub; it is not a real key.

---

# Fifth acceptance — 2026-12-09: CLI sessions wired, surrounding text read

The two items at the top of `PARITY.md`'s order after the AI main line:
(2) the CLI session backends for `@question`, and (3) surrounding text and
selection. Both are wired, and both were verified end to end on the desktop
stack. All changes are inside `Linux/`; Core and the macOS shell untouched;
nothing committed or pushed.

**Environment note.** The VM's root filesystem was rebuilt *again* in the
middle of this round (it died during the first final regression): `/usr/local`
(librime), `/usr/libexec` (the engine), the desktop stack and `ibus` were
gone; the workspace and the home directory persisted. Everything was rebuilt
by the recorded steps — the apt packages of rounds 1–4 via the trimmed index
in `~/.apt-trim`, librime 1.16.1 from the official source tarball with the
release's three plugins at the same pinned commits (lua `40a9217`, octagram
`57d18b9`, predict `920bd41`; `rime.pc` says 1.16.1, the library carries
`rime_require_module_lua/grammar/predict`), rime-ice 2026.06.30 re-downloaded
with its SHA-256 checked against the root Makefile's pin
(`675d23b0…6c46ac`, matches), the rime user folder pre-deployed, the engine
reinstalled with `make -C IBus install` (ldd-verified against librime,
libibus, libsecret). The source trees now live in `~/workspace/rime-build/`
so the next rebuild starts from the downloads, not from zero. **The final
regression below ran on that clean install.** One fixture note, recorded
because it cost a diagnosis cycle: the acceptance `config.json` must carry
`inputLanguages: ["zh", "en"]` and `defaultInput: "zh"` (as phase one left
it); a config written fresh by the CLI defaults to English only, under which
pinyin does not compose in a field at all and every drive that types a
question silently lands on `@improve` over Latin letters instead.

## Task 1 — CLI sessions for `@question`

What was built (all `Linux/`):

- `LinuxShellEnvironment.swift` — the login-shell environment, mirroring the
  Mac's `ShellEnvironment` (same variable list and marker technique, through
  the core's portable process gathering; the login PATH entries lead, the
  desktop session's follow). Warmed in the background at shell start; the
  main thread never waits.
- `ClaudeSessionLinux.swift` — the mirror of the Mac's `ClaudeSessionMac`:
  the four managers (`ClaudeCodeBackend`, `CodexBackend`,
  `AntigravityBackend`, `ACPBackend.kiro`) over the core's
  `ProcessClaudeSessionLauncher`, executables resolved on the merged login
  PATH with the `~/.local/bin` fallback, MCP servers by the core's own
  rules; `SessionServices.linux` now injects
  `Converter(questionSessions:)`; the engine's disconnect stops the
  sessions' processes with it.
- `allinoneime-config backend <provider|claude|codex|antigravity|kiro>` —
  the same choice as Settings → AI, through `Config.change`; `show` prints
  it as a `questions:` line.
- The fake CLIs are the core's own acceptance-test fake
  (`QuestionSessionAcceptanceTests`' `FakeCLI.script`), extracted verbatim
  into `acceptance/fake-cli.py` and copied onto PATH as `claude`, `codex`,
  `agy`, `kiro-cli`; each logs its argv and protocol lines to
  `acceptance/fake-log/<program>.jsonl`.

Results (`acceptance/drive-cli.sh`, clean install; question typed as pinyin
今天天气怎么样 in mousepad each time):

| # | backend | result |
| --- | --- | --- |
| 1 | claude (stream-json) | panel: `Q: 今天天气怎么样`, `A: Claude says: 今天天气怎么样` — **PASS** (`shots/cli-01-claude-answer.png`) |
| 2 | claude follow-up 今天冷不冷 | answered in the same conversation (`A: Claude says: 今天冷不冷`); the fake's log shows **one** process start (pid 11660) carrying **two** user lines — session continuity — **PASS** (`shots/cli-02-claude-followup.png`) |
| 3 | codex (app-server) | `A: Codex says: 今天天气怎么样`; log shows `app-server` argv with the core's feature-off `-c` flags, then initialize / initialized / config/read / thread/start / turn/start — **PASS** (`shots/cli-03-codex-answer.png`) |
| 4 | kiro (ACP) | `A: Kiro says: 今天天气怎么样`; log shows initialize / session/new / session/set_mode / session/prompt — **PASS** (`shots/cli-04-kiro-answer.png`) |
| 5 | antigravity (ACP, driven by hand) | `A: Antigravity says: 今天天气怎么样`; log shows `acp --agent allinoneime` with the agent found — **PASS** (no screenshot retained for this row; the fake's log is the evidence) |
| 6 | restore | `backend provider` at the end; `show` confirms the provider/stub config — **PASS** |

**Real tools: not verified.** A real `codex` is installed on this VM
(codex-cli 0.164.0-alpha.9) but `codex login status` says *Not logged in*,
and no live question was run through it — the repo's rule (tests are offline
and free) and the missing sign-in both say no. `claude`, `agy` and `kiro-cli`
are not installed. So this item is **fake-CLI verified end to end; real
tools await the owner's sign-in** — the fakes speak the protocols the core's
own acceptance tests pin, but they are not the tools. Antigravity's
signed-in check keeps the documented Linux shape: the core's keychain half
is Apple-only, so on Linux only the file-based half can say signed-in (the
fake's `auth status` answered `{"loggedIn": true}`, which is that half
answering); a real `agy` with no sign-in files will report signed-out, as
`PARITY.md` gap 2 records.

## Task 2 — Surrounding text and selection

What was built (all `Linux/`):

- `LinuxFieldReading.swift` — `SurroundingText` (text/cursor/anchor in
  Unicode scalars, as IBus counts, with the surrogate-safe conversions to
  the core's UTF-16 offsets kept in this one place) and `LinuxFieldReading`,
  the counterpart of the Mac's `FieldReading`: the wants-loop context for a
  key, the after-pause read, the selection (nil for none, blanks-only, or
  over the Mac's 50,000-unit cap).
- `SessionBridge` — the context for a key is now built through that loop
  instead of an empty `FieldContext()`; `.replace` replaces by range
  (`deleteSurroundingText` over the range the last telling named, then the
  commit; a plain commit at the caret when no telling covers the range);
  `.checkNextReplace` reads back for real; `.readField` / `.readSelection` /
  `.readPasswordField` answer from the last telling and the content type.
- The C side — a delete-surrounding callback in the bridge ABI, and the
  engine vfuncs `set_surrounding_text` / `set_content_type` forwarded to the
  bridge (the parent handlers keep the engine's own copies).

Two findings in the IBus stack decided whether any of it could work; both
were proven against the ibus 1.5.29 sources and by instrumented runs:

1. **The textbook opt-in does not survive.** Calling
   `ibus_engine_get_surrounding_text` in the enable handler (the documented
   way to ask) produced *zero* tellings in every instrumented run: the
   client library (libibus's `IBusInputContext`) sets
   `needs_surrounding_text` back to false when the "Enabled" signal
   arrives, and the daemon sends that signal after the enable — the request
   is cleared before any client acts on it. The mechanism that holds is
   IBusEngine's construct-only `active-surrounding-text` property ("the
   daemon will call RequireSurroundingText on every focus-in/out event").
   The factory already passes that property in the construction
   parameters — **as false**. `engine.c` therefore has a constructor
   override that turns the passed value on (and adds the parameter where a
   factory does not pass it). After the change, tellings arrive on focus
   and again immediately before the key that needs them.
2. **A normal field never "tells" its content type.** The daemon forwards
   a content type only when it changes, and a normal field's (purpose 0)
   is the value every context starts with — so `set_content_type` never
   fires for ordinary fields, and the core's rule (a field is read only
   once it is known not to be a password field) left every ordinary field
   unread. The engine now reads its own cached content type
   (`ibus_engine_get_content_type`) at focus-in and tells the bridge before
   the focus: the GTK client sets the type *before* it focuses the field
   (verified in the client source, in that order), a password/PIN purpose
   still tells as a password field, and a GTK password entry (visibility
   off) never gives the engine focus at all. A client that never speaks to
   IBus still leaves its fields untold, and untold still means unread.

Results (`acceptance/drive-surrounding.sh`, clean install; preset text
`world peace and quiet in the fields` in mousepad, `world` selected, the
round-4 stub provider answering):

| # | step | result |
| --- | --- | --- |
| 1 | select `world` | the engine is told the field with cursor 5, anchor 0 — the selection, before the `@` key is processed — **PASS** |
| 2 | `@`, `improve`, Return (choose), Return (run) | the engine's log: `conversion started (5 chars, @improve)` — the conversion ran on exactly the selected text — **PASS** (`shots/surround-04-improve-results.png`) |
| 3 | panel | row 1 the original `world`, rows 2–4 the stub's three versions, the first highlighted — **PASS** |
| 4 | Return (pick the first version) | the selection is replaced **in place**; clipboard readback: **今天天气晴朗，正是出门走走的好时候。 peace and quiet in the fields** — the stub's first line where `world` stood, the rest untouched — **PASS** (`shots/surround-05-replaced.png`) |
| 5 | regression | pinyin (`nihao` → 你好 candidates and commit), `@improve` over typed text, `@question` via the provider — all as in rounds 3–4 — **PASS** |

**Degradation, recorded as observed** (clients that tell no surrounding
text — mousepad itself with `GTK_IM_MODULE=xim`, reaching the engine
through the daemon's XIM server; the drive script's second half):

- No surrounding text is ever told over the XIM bridge (instrumented count
  for a full session — focus, typing, selecting, `@`: **0**), so no command
  can read a selection or replace by range there; the bridge's fallbacks
  (selection nil, replace = commit at the caret) are what such a client
  gets, and they are covered headlessly by the tests below.
- Pinyin composition over XIM works (candidates, commits), and the engine
  stays alive and selected throughout.
- The `@` flow over the bridge is **not** the IBus path's, and was seen
  two ways in two runs: once the `@` committed as a literal character (the
  selection lost to type-over, the following command keys swallowed, no
  document change after), and once it opened the three-command selection
  menu (Translate / Improve / Ask AI) with the selection intact. Neither
  run could read or range-replace the selection. The inconsistency itself
  is the record: the XIM bridge is a legacy path and behaves like one.
- xedit (Xaw) never opens an XIM connection in this VM at all — keys reach
  it literally with the engine never in the path — so it probes nothing;
  it is named here so nobody retries it as the no-surrounding probe.

Tests: `swift test` **12/12** on the clean install — the seven of rounds
1–4 plus five new surrounding-text tests (the selection read at the Magic
Key; `@improve` over a selection replacing exactly its range in the field
model; no telling → the list still opens with no selection taken; a
password field by content type reads nothing and keeps no draft;
surrogate-pair offsets across the scalar/UTF-16 conversions).

Housekeeping this round: the drive scripts delete their previous
screenshots before running (scrot appends `_000` instead of overwriting,
which had already made one stale shot readable as a fresh result);
`drive-cli.sh` waits out the old mousepad and opens a named empty file (a
lingering mousepad otherwise takes the launch over with a dirty document);
the temporary engine logging, the stderr-wrapper binary and the probe
component used during diagnosis are all removed, and the engine in
`/usr/libexec` is the plain `make install` build.

---

# Sixth acceptance — 2026-12-09: the settings window, clipboard history, `@open` search

The next three items of `PARITY.md`'s order: (4) the settings window, AI page first; (6) clipboard
history (⌃V); and (7) an `@open` search worthy of the name. All three are wired and verified on the
desktop stack. All changes are inside `Linux/`; Core and the macOS shell untouched; nothing committed
or pushed.

**Environment notes.** This time the VM kept everything (librime, the engine, the desktop stack), so
no rebuild stands in front of the results. Two things cost diagnosis and are recorded so the next
round doesn't pay again:

- **The keyring was not the one round 4 left.** The desktop restart for this round started a fresh
  session whose gnome-keyring had a `login` keyring with a password that was not the empty one round
  4 recorded (an unlock prompt answered "incorrect" to it). The only item that keyring ever held was
  round 4's fake stub key, so it was replaced, not cracked: the file stands aside as
  `~/.local/share/keyrings/login.keyring.bak-round6`, and a new blank-password **Default keyring**
  was created the desktop's own way — `gcr-prompter` running (this session had none, which is also
  why bare secret-service calls hung silently), then a store to trigger its "choose password" prompt,
  blank, confirmed through its "store unencrypted" warning. After that, saves and reads answer at
  once (`allinoneime-config key set/status` verified before the window was driven).
- **The engine composes inside the settings window too** (it is a GTK/IBus client like any other):
  the first attempt to type the model `stub-2` landed as the pinyin candidate 徒步. The window is
  driven with the plain xkb engine selected; the product behaviour is correct — a Latin model id is
  what the Mac's English input source is for.

## Task 1 — The settings window

What was built (all `Linux/`):

- `allinoneime-config` grew the commands a window needs, all through the same core calls:
  `dump` (the window's whole view as JSON, read through `Config.load`/`APIKeys`), `model-for`,
  `base-url-for` and `key-for` (any provider, not just the current one), `default-input`,
  `languages`, `clipboard-history on|off` and `clipboard-history-limit`.
- `Settings/allinoneime-settings`: a GTK 3 window (PyGObject — the runtime and its bindings are the
  desktop's own; no GTK development headers exist here for a compiled front end) that keeps nothing
  of its own: it reads through `dump` and writes through the CLI, so the file and the keyring hold
  exactly what either surface last wrote. Two pages: **AI** (the provider; per-provider model, base
  URL and API key with its keyring status; where `@question` goes) and **General** (the Magic Key,
  the start input, the input languages, the clipboard-history switch and its limit). Installed by
  the IBus Makefile with the CLI (both to `/usr/libexec`, plus a `.desktop` entry — which `@open`
  then finds, below). Hosted/Apple are not offered, as the Mac greys out what can't be used.

Results (the window driven by hand; `drive-settings.sh` then proves the engine side):

| # | step | result |
| --- | --- | --- |
| 1 | type a fake key, **Save key** | the window's status: "Set — kept in the keyring"; `allinoneime-config key status` agrees — **PASS** (`shots/settings-04-key-saved.png`) |
| 2 | set the model to `stub-2`, **Save AI settings** | `dump` shows `openai.model = stub-2`; the window re-reads and shows it — **PASS** (`shots/settings-06-recheck.png`) |
| 3 | General: Magic Key `@` → `~`, **Save general settings** | `dump` shows `trigger: ~`, the languages and the clipboard switch unchanged — **PASS** (`shots/settings-09-trigger-saved.png`) |
| 4 | restart the engine, type `~` in mousepad | the command list opens on `~` — **PASS** (`shots/settings2-01-tilde-list.png`) |
| 5 | `~improve` over 今天天气不错 | the stub's log: **model `stub-2`, `authorization_present: true`** (the key the window saved, from the keyring), and the first version commits — **PASS** |
| 6 | restore | trigger `@` and model `stub-1` again (through the CLI), as rounds 4–5 left them |

One behaviour worth its own line: while the keyring was still locked, the window's save did not hang
or lie — the CLI's 20-second timeout surfaced as a warning in its status line and nothing was
written. The gap to the Mac's six pages (~95 items) stands as `PARITY.md` gap 4 now records it: this
round covers the AI page and General's core items; Commands (the custom-command editor), Week,
More (voice, rewrite styles, plugins, privacy, per-app profiles…) and About have no Linux pages yet.

## Task 2 — Clipboard history (⌃V)

What was built (all `Linux/`):

- `LinuxClipboardHistory.swift`: the store (one JSON file in the data directory, written through the
  platform's private write — the file stands at 0600; newest first, a text copied again stands first
  again, trimmed to what the config keeps) and the recorder (the engine process polls the clipboard
  every 0.6 s on its own queue; what the clipboard held when the watch starts is not recorded; with
  the setting off the store is emptied, as the Mac's is). `SessionServices.linux` hands every session
  the core's `ClipboardHistoryServices` over them; the recorder starts as the first engine is made.
- The clipboard is read now (`LinuxClipboard.readText`, `xclip`/`wl-paste`): the bridge answers the
  session's `readClipboard` from a background queue through its inbox — never on the engine's thread —
  where before it answered `.none`. A command's ⌃V paste gains the real clipboard by the same path.

Results (`acceptance/drive-clipboard.sh`, clean engine; three copies made in mousepad by Ctrl+A/Ctrl+C):

| # | step | result |
| --- | --- | --- |
| 1 | copy 今天, then 天气, then 不错 | the store reads `['不错', '天气', '今天', '今天天气晴朗…']` (the last from the settings drive's readback) — recording, newest first — **PASS** |
| 2 | Ctrl+V in the cleared document | the panel lists the four texts, 不错 highlighted — **PASS** (`shots/clip-01-panel.png`) |
| 3 | ↓ ↓, Return | 今天 (the oldest of the three) is in the document; clipboard readback **今天** — **PASS** (`shots/clip-03-inserted.png`) |

**Degradations, recorded plainly.** Texts only: a copied image is neither recorded nor answered for,
so the panel's image rows don't happen here yet. `canPassPasteKey` is false — IBus gives an engine
no way to post the app's own paste key (a text row needs none: it goes in by commit). Recording is a
poll, not a change notice (XFixes would be a C watch of our own), and it runs only while an engine
process lives — which on a desktop session is from the first field focused, not from login.

## Task 3 — `@open` search

What was built (all `Linux/`): `LinuxOpenSearch.swift` — the app index (the XDG application folders'
`.desktop` entries: generic and localised names, a Chinese name as the row's `chineseName`, the
entry's own file name as a name too) and a bounded home index (the home folder plus the core's config
and data folders; depth 8, 30,000 entries, hidden and build folders skipped), kept in memory and
refreshed off the key's thread; the standard user folders stand as places. Matching and ranking are
the core's `FileSearchRanking`, over what `@open` opened before too — which is kept now
(`LinuxOpenHistory`, a file beside the clipboard history's; `loadOpenHistory`/`recordOpen` wired).
`instantResults` answers from memory only, as the seam requires. Opening learned the desktop's ways
(`LinuxOpen.open`): a `.desktop` entry is launched (`gio launch`), a program or script is shown in
its folder, everything else goes to `xdg-open`.

Results (`acceptance/drive-open.sh`):

| # | query | result |
| --- | --- | --- |
| 1 | `mousepad` | row 1 **Mousepad** (the app), then Text Editor Settings, then the drive logs by name — **PASS** (`shots/open-01-app.png`) |
| 2 | `acceptance` | the acceptance folder, **ACCEPTANCE.md**, the repo's acceptance tests — the home index by name — **PASS** (`shots/open-02-file.png`) |
| 3 | `settings` | row 1 **AllInOneIME Settings**; Return launches it (the window opens on the restored config) and the open is in `open-history.json` — **PASS** (`shots/open-03-settings-rows.png`, `open-04-settings-launched.png`) |

**What it is not yet.** There is no content search: `searchFiles` answers with the name search (the
Mac's full search reads what files contain, through Spotlight). App names aren't matched by their
pinyin spelling or initials (the Mac's index spells Chinese names out), rows carry no icons (IBus
rows here are text), and the index's bounds (depth, count, a 120-second refresh) are this shell's
choices, not a tracker's.

Tests: `swift test` **20/20** — the twelve of rounds 1–5, five clipboard tests (the store's order and
trim, its file round-trip, the recorder's seeding/off-clears, and ⌃V's panel over a seeded store:
rows in order, ↓ + Return putting the history's newest in), and three `@open` tests (a `.desktop`
entry's parsing, apps found by their English/Chinese/entry names and files by name with the history
standing first, the open history's round-trip). Regression: `drive-ai.sh` re-run whole on the final
build — both flows pass on the restored config (the stub's last line: model `stub-1`,
`authorization_present: true`); the settings, clipboard and `@open` drives above ran on the same
build. `drive-cli.sh` and `drive-surrounding.sh` were not re-run this round; the seams they cover
are untouched except the clipboard read, whose in-command path the AI drive exercises.


# Seventh acceptance — 2026-12-09: the settings window's remaining pages, `@note`/`@reminder` destinations, `@agent`'s terminal

The three items this round: (1) the settings window grows the Mac's remaining pages — Commands (with
the custom-command editor), This Week, More, About — over the same rule as round 6 (the window keeps
nothing; every read and write goes through `allinoneime-config`, i.e. the core's `Config.change` /
`APIKeys`); (2) `@note` and `@reminder` gain Linux destinations (a Markdown folder of our own in the
data directory, resp. a local store plus a desktop notification); (3) `@agent` learns to open a real
terminal. All changes are inside `Linux/`; Core and the macOS shell untouched; nothing committed or
pushed. The desktop stack survived from round 6 (no rebuild); `xfce4-terminal` and `libnotify-bin`
were installed for task 3 — this VM had no terminal emulator at all. The config the round started
from was backed up (`config-backup-round7.json`) and restored at the end, key included (a fake stub
key was set for the drives and cleared after).

## Task 1 — The settings window, six pages

What was built (all `Linux/`): `SettingsSupport.swift` (the testable library logic: command
validation/saving through the core's `CustomCommand` rules, style-name parsing, the `WeekView` over
`WeekStats.restore` + `snapshot`, the version from the core's `AppVersion`), CLI growth in
`AllInOneIMEConfig` (`pages.swift`, `dumpPages.swift`, ~30 new commands: `command-set`/`-delete`,
`agent-*`, `notes-*`, `voice-*`, `rewrite-styles`, `improve-translates`, `redaction-*`, `app-profile`,
`extension-*`, `type-out`, `updates`, `week`, the dump's new sections), and the GTK window grown from
two pages to six.

Results (the window driven on the desktop with the plain xkb engine selected, as round 6 learned;
`drive-round7.sh` then proves the engine side):

| # | step | result |
| --- | --- | --- |
| 1 | Commands page → **Add Command…** → editor: name `sig`, kind *Insert text*, body `Best regards, Wei`, **Save** | the page lists `@sig — snippet` with Edit…/Delete, status "Saved. The engine picks the change up when it restarts."; `dump` shows the command exactly — **PASS** (`shots/settings7-03…06`) |
| 2 | More page: check the 口语 rewrite style, switch **@improve also translates** on, **Save More settings** | `dump`: `rewriteStyles.enabled = [润色, 简洁, 正式, 口语]`, `improveTranslates = true` — **PASS** (`shots/settings7-07…12`) |
| 3 | This Week page | renders from the same `usage.json` source the CLI reads: the this/last-week switch, all counts 0, the by-day list with today marked, and the honest line that nothing has been counted on this device yet because the Linux engine keeps the week's counts in memory — **PASS as a page; the data stands empty (below)** (`shots/settings7-13-week-page.png`) |
| 4 | About page | name, **Version 0.7.7** (the core's `AppVersion.string`, not typed in), © 2026 MicroZ LLC · FSL-1.1-ALv2, the Mac's four links, the config/data/plugins paths — **PASS** (`shots/settings7-14-about-page.png`) |
| 5 | engine restarted; mousepad: `@sig` | the panel offers the snippet; Return puts **Best regards, Wei** in the document (clipboard readback agrees) — the window's save is the engine's behaviour — **PASS** (`shots/round7-01…02`) |
| 6 | `@improve` over 今天天气不错 under the More page's new config | answered by the stub (model `stub-1`, the keyring's key, `authorization_present: true`); the versions panel lists the original + the stub's three lines and the first version commits — **PASS as a flow**. What it does not prove: which styles the prompt carried. An A/B control (styles back to three, translate off, same flow) produced a stub log line identical in shape (`messages: 14`, same excerpt) — the stub logs only an excerpt of the last user message, so the style list inside the prompt is not observable from its side. The More change itself is verified at the config level (step 2's dump, the file the engine reads — the same file step 5 proves it reads). Recorded as such, not dressed up. |

**What stands, plainly.** The Week page has no data to show until the engine side keeps the week's
counts: `SessionServices.linux` still hands the session the core's in-memory `WeekStats`, nothing is
written to `usage.json`, and the per-app counts additionally need the stats' salt kept somewhere —
the Secret Service store is the place, not yet wired. Plugins and script extensions are listed and
their switches written from the same scans and config the Mac uses, but the Linux services still
answer the core's defaults (empty), so the engine does not load or run them. Notion's link Test /
target resolution is not in the window (it is an async network call; the CLI is synchronous and the
repo's rules bar blocking it) — the token and an already-resolved target are shown and kept. The
editor has no Test-run button and no graphical icon/color pickers (both are text fields over the
same config). Type-out, updates and voice remain config-face on Linux (gaps 11, 13, 5) and the
window says so next to each. Apple-only items are omitted, not faked: the Notes app destination,
Raycast script discovery, iCloud sync, the input-source enablement steps, the Mac's permission
Doctor.

## Task 2 — `@note` and `@reminder` destinations

What was built (all `Linux/`): `LinuxNotes.swift` (the core's `NoteDestinations.make` with our own
system destination: `notes/` in the data directory, created 0700 — it is ours; a folder the user
chose is still never created, by the core's rule — both saved through the core's
`MarkdownFolderDestination`; a shell-side search over the folder, there being no note-search seam in
the session), `LinuxReminders.swift` (the store: `reminders.json` in the data directory, written
0600, sorted as the Mac's list is; a `notify-send` notification when one is added, silently skipped
when the tool is absent), wired in `LinuxSessionServices.swift`.

Results (`drive-round7.sh` flow C, `drive-round7b.sh` flow D2):

| # | step | result |
| --- | --- | --- |
| 1 | mousepad: `@note` + 今天天气不错 + Return | the notice "Saved to "notes"" shows, and `notes/今天天气不错.md` exists in the data directory (0700 folder) with the core's front matter (`created: 2026-12-09T21:13:32Z`) and the sentence as its body — **PASS** (`shots/round7-05…06`) |
| 2 | `@reminder` + 明天下午三点开会 + Return | the panel shows the parsed reminder as a confirmation row （明天开会） — a reminder is confirmed, not fired by the first Return; a first drive that missed this recorded the miss, not a pass — **PASS, as the core's flow** (`shots/round7-12-reminder-preview.png`) |
| 3 | Return again (confirm) | `reminders.json` (0600) holds it: title 明天开会， due **2026-12-10 15:00** (`hasTime: true`) — 明天下午三点 read by the core's own parser — **PASS** |
| 4 | the creation notification | a `dbus-monitor` on the session bus caught the notification client's `GetServerInformation` call to `org.freedesktop.Notifications` 11 ms after the store's `created` timestamp: the notification is genuinely issued. Nothing displayed and no `Notify` followed — **no notification daemon runs in this desktop** (nothing owns the name), so delivery ends there. On a desktop with a daemon (any normal GNOME/Xfce session) the same call displays. Recorded as issued-not-displayed, not as shown. |

**Degraded, as `PARITY.md` gap 8 now records it:** a reminder's due time is stored, never fired —
the shell has no scheduler (a systemd user timer or a daemon is new machinery, not a port). Notion
saves through the core unchanged with its token read from the Secret Service store, but a target
still has to be resolved into the config by hand; a config naming Notion without one answers
`notionNotSetUp` at save time rather than saving anywhere else (unit-tested, no network).

## Task 3 — `@agent` in a terminal

What was built (all `Linux/`): `LinuxTerminal.swift` — `LinuxTerminalLauncher` behind the session's
`runInTerminal` / `launchInTerminal` / `continueInAgent`: `$TERMINAL` first (a stale value is
skipped, not fatal), then xdg-terminal, gnome-terminal, kgx, konsole, xfce4-terminal, tilix,
alacritty, kitty, foot, xterm; each is handed a login shell running the command with every argument
quoted as one shell word (the prompt last, inert data — where the Mac writes a prompt file, the
comment in the code says why quoting serves here), the line ending in `exec bash`, plus the
terminal's own hold flag where it has one. `agentInstalled` / `programInstalled` answer from the
login shell's PATH. For the acceptance the agent is a stand-in script
(`acceptance/fake-bin/aioime-fake-agent`, set as the custom agent command by absolute path): it logs
its argv and stays alive — a real agent CLI is the owner's to sign in.

Results (`drive-round7b.sh` flow E2):

| # | step | result |
| --- | --- | --- |
| 1 | mousepad: `@agent` + 帮我看这个文件 + Return | an xfce4-terminal window opens and stays open: its banner reads "aioime-fake-agent running", the process list shows `/usr/bin/xfce4-terminal --hold -x bash -lc '<agent path>' '<prompt>'; exec bash` — **PASS** (`shots/round7-15-agent-terminal.png`) |
| 2 | the hand-off itself | the stand-in's log (`fake-log/agent-terminal.log`) records `argv: <帮我看这个文件>` — the typed text reached the agent as its first message, whole — **PASS**. (In the terminal's own font the Chinese renders as boxes — a font in this VM, not the text; the log is the evidence.) |

**What stands:** background agents (`@tasks`: `startAgent` / `listAgents`) and the Claude session
hand-off (`continueClaudeSession`) remain the core's unsupported defaults — `PARITY.md` gap 9.

Tests: `swift test` **43/43** — the twenty of rounds 1–6, fourteen for the destinations and the
terminal (note save / same-name-kept / search-back / chosen folder / Notion-refused-unset; reminder
round-trip, order, 0600, the notification captured; terminal `$TERMINAL` first, stale skipped,
candidate order, each terminal's argv and quoting, no-terminal error), and nine for the settings
support (command save/refusal rules, style parsing, the Week view — including the salt rule below,
the version). One test was corrected during the round, on the record: the Week view read back from
its file cannot show a distinct-app count — `WeekStats` counts apps by salted hash and deliberately
drops the hashes when the reading side's salt differs from the file's (the Mac keeps the salt in its
keychain); the test now asserts exactly that on the file path and `== 1` from the live snapshot, and
the settings section above records the wiring the page still waits for. Regression: the settings,
`@sig`/`@improve`, note, reminder and agent drives above all ran on the final installed build; the
config was then restored from the round's backup (custom command removed, styles and agent back as
found, the fake key cleared) and the engine restarted on it.


# Eighth acceptance — 2026-12-09: voice input, autocomplete's grey suggestion, type-out

The three items this round: (1) voice input behind the core's seam, recognized on this machine;
(2) autocomplete's ghost text at the caret, with its settings face; (3) type-out, the More page's
switches made real. All changes are inside `Linux/`; Core and the macOS shell untouched; nothing
committed or pushed. The desktop stack, librime and the keyring survived from round 7 (no rebuild);
`alsa-utils` was installed for the microphone path. whisper.cpp was built from source in
`~/workspace/whisper-build` (persistent; its binary and models live outside the repo) and
`make install` now copies the binary and the `small` model to `/usr/local/share/allinoneime/voice`,
where the shell looks for them. The config the round started from was backed up
(`config-backup-round8-pre.json`) and restored at the end; a fake stub key was set for the drives
against the session's keyring and cleared after, as round 7's was.

**A bug found before the features, on the record.** The session's composer had been acting on the
Mac's modifier roles since round 1 — nothing in the shell set them from the platform, so the voice
key was fn, which no Linux keyboard event can be. The bridge now hands the session a composer with
`ModifierRoles.linux`: the terms' windows roles, with one restoration — `pasteAnywhere` stays Ctrl,
because the session opens clipboard history's panel on that key alone (`isPasteAnywhere` answers
false without one) and ⌃V is the key round 6 accepted here. The same wiring pass made the bridge
apply `.modifiers` outputs instead of discarding them (voice arm/stop ride on them).

## Task 1 — Voice input

What was built (all `Linux/`): `LinuxVoice.swift` — `LinuxSpeechRecognizer` (whisper.cpp's CLI,
found via `AIOIME_WHISPER_BIN`/`AIOIME_WHISPER_MODEL`, then `/usr/local/share/allinoneime/voice`,
then the data directory's `voice/`; the language follows the config's Chinese script, through the
core's own `--prompt`), `LinuxDictationSession` (records with `arecord`, 16 kHz mono, the file
deleted after; or reads the file named by `AIOIME_VOICE_FILE` — the self-test seam, mirroring the
Mac `DictationSession`'s file source), and the right-Ctrl hold tracked from the bridge's modifier
events into the session's `isVoiceKeyHeld`. `SessionBridge` dispatches `.startVoice` / `.stopVoice`
/ `.cancelVoice` to it and cancels dictation on focus-out and close; a `dictationFactory` hook lets
tests stand in. The More page's voice note, which said no recognizer was wired, now says what is.

**Model choice, on evidence:** `base` and `small` were both run over the sample below before any
wiring. `base` returned garbled text; `small`, given the core's 简体中文 prompt, returned the
sentence whole. `small` it is (488 MB).

**The sample:** `voice-zh.wav` in this folder, synthesized with espeak-ng (its Mandarin pinyin
voice, fed space-separated toned pinyin — the direct-hanzi and unspaced-pinyin readings were both
garbage) because edge-tts and gTTS are unreachable through this VM's egress proxy. Source text:
今天天气不错，我们下午去公园散步吧。

| # | Step | Result |
| --- | --- | --- |
| 1 | `allinoneime-config voice on`; desktop restarted with `AIOIME_VOICE_FILE` exported (the daemon passes it to the engine) | the engine's services report voice available — **PASS** |
| 2 | mousepad: `xdotool keydown Control_R`, hold ~2 s, `keyup`; wait out whisper (~12 s for this 7 s clip on this VM) | the recognized text lands in the document — **PASS** (`shots/round8-02-voice-text-in.png`) |
| 3 | clipboard readback against the source | document: 今天天气不错我们下午去公园散步吧 · source: 今天天气不错，我们下午去公园散步吧。 — the same words; whisper dropped the punctuation, which the task allows (meaning, not characters) — **PASS** |

**Differences and degraded items, plainly.** The trigger is hold **right Ctrl**, not fn — IBus/X11
has no fn key event; the core's terms for this platform name the right Ctrl. There are **no live
partials**: whisper.cpp recognizes the whole clip when the key is released, where the Mac streams
from its on-device recognizer. There is **no hands-free**: these terms carry no voice pair (the
Mac's fn+⌃); the settings' hands-free limit stays for the shared config. The **microphone path is
not verified**: this VM has no sound device (`/dev/snd` absent), so the file source is what ran;
`arecord`'s failure on a mic-less machine is reported ("The microphone could not be opened"), never
faked. The mid-hold screenshot (`round8-01`) shows the field during the hold with no panel furniture
captured — the landed text is the evidence. The `small` model is a 488 MB download with no updater
story.

## Task 2 — Autocomplete's grey suggestion

What was built (all `Linux/`): the C bridge's preedit gained a ghost flag (foreground grey
`0x8a8a8a`, no underline; a composition keeps its underline), `IBusClient.updateGhost`, and the
bridge's ghost state machine — the ghost is its own grey preedit; while the panel's input line owns
the preedit it falls back to the panel's auxiliary line and returns when the panel input goes; it is
cleared on focus-out and reset. `services.autocomplete` is now one shared file-backed store, as the
Mac's wiring has it. Settings face: a new `allinoneime-config autocomplete on|off` command, the
value in `dump`, and a switch on the settings window's AI page (verified on screen,
`shots/round8-10-settings-ai_000.png`). The drive's provider is `stub-openai-round8.py`: the round-4
stub plus an autocomplete answer — a request whose user message carries `<before>…</before>` gets
the continuation ，我们下午去公园散步吧 as one chunk.

**First pass failed, on the record:** the panel answered "Autocomplete got no answer … No API key
for the OpenAI-compatible API" — the fresh desktop session's keyring held no key (round 5's key
lived in that session's keyring). Environment, not code: the fake key was put back against this
session's bus (`key-for openai set`, keyState then `keychain`) and the drive re-ran as
`drive-round8b.sh`.

| # | Step | Result |
| --- | --- | --- |
| 1 | type 今天天气不错 by pinyin, pause ~5 s | the grey suggestion ，我们下午去公园散步吧 appears inline after the caret; the stub's log shows the autocomplete request with `authorization_present: true` — **PASS** (`shots/round8-03-ghost-shown_000.png`) |
| 2 | Tab | the document reads 今天天气不错，我们下午去公园散步吧 (clipboard readback) — **PASS** (`shots/round8-04-ghost-accepted_000.png`) |
| 3 | retype the sentence, pause, type `w` | the suggestion is gone; a pinyin composition for `w` is up in its place — **PASS** (`shots/round8-06-ghost-dismissed_000.png`) |

**Differences, plainly.** The Mac draws its own grey text inside the field and can be told there is
no room for it (`ghostNotShown`); an IBus preedit needs the app to accept a preedit at all, and the
shell can never learn there is no room, so `ghostNotShown` is never answered. While the panel's own
input line owns the preedit, the ghost waits on the panel's auxiliary line — IBus shows one preedit
per engine. A Tab within the core's 0.12 s grace after the suggestion appears is the app's, as on
the Mac; the drive pauses, as a reader would.

## Task 3 — Type-out (逐字上屏）

What was built (all `Linux/`): `SessionBridge` runs `.typeOut(text)` through the core's
`TypeOut.plan` (the config's rate, varies and mistakes) as timed steps queued through an actions box
the engine thread's `pump()` drains — real commits and surrounding-text deletes, not synthetic key
events. Before this round the output was logged as undoable: the More page's switches wrote config
nothing read. A user key, a candidate click, a reset or an incoming commit/replace flushes the rest
at once (the common prefix computed against what has landed, a slip's residue deleted first);
focus-out and close drop the rest with a log line.

| # | Step | Result |
| --- | --- | --- |
| 1 | `type-out on`, rate 3/s, varies off, mistakes off; `@improve` 今天天气不错 → pick the first version | a shot ~2.5 s into the pick shows 今天天气晴朗，— 7 of the line's 17 characters — in the document; after ~6 s the clipboard reads the whole 今天天气晴朗，正是出门走走的好时候。 — **PASS** (`shots/round8-08-typeout-mid_000.png`) |
| 2 | `type-out off`; the same flow | the whole line is in the document 1 s after the pick (clipboard readback) — **PASS** (`shots/round8-09-no-typeout_000.png`) |
| 3 | unit level, mistakes on | the landed text is exactly the reply — slips are typed and corrected away (bridge test) — **PASS** |

**Differences, plainly.** The Mac's Typist reads the field as it goes and adapts; here nothing reads
the field mid-typing — if the app moves the caret, the rest still goes to where the caret then
stands. Losing the field drops the rest rather than chasing it to another field.

Tests: `swift test` **50/50** — the 43 of rounds 1–7 plus 7 for this round (hold right Ctrl →
dictation → the transcript in; voice off in settings → nothing starts; the ghost as the preedit and
Tab putting it in; Esc dismissing the ghost; type-out's pacing with a partial prefix observed,
mistakes landing exactly, a key mid-type-out flushing the rest). One baseline test broke and was
fixed on the record during the round: clipboard history's ⌃V test, against the roles fix above —
the windows roles' missing `pasteAnywhere` is exactly why `ModifierRoles.linux` keeps it Ctrl.
Regression: the voice, ghost and type-out drives above all ran on the final installed build; the
config was then restored from `config-backup-round8-pre.json` and the fake key cleared.

# Ninth acceptance — 2026-12-09: the Rime wrapper's depth, the week's counts on disk, the reminder alarm

Three blocks, as set: (1) the Rime wrapper brought to the Mac wrapper's depth — a candidate deleted
for good (the removed-candidates Lua filter, the config's list, both gestures), what is learned
kept and synced, a settings change deployed again, and deployment in the background instead of
blocking the first engine; (2) the week's counts kept on disk by the engine, their per-app salt in
the Secret Service store under the Mac's own names, so the settings' Week page reads real numbers;
(3) a due-time alarm for the local reminders — a systemd user timer where a user manager runs, the
shell's own watcher where none does. Two real bugs were found by reproduction before they were
fixed (the repo's rule 20): a deleted candidate never reached the config file, and ⌃⌦ never
reached the composer at all. Tests first: `swift test` was 50/50 at the round's start.

The desktop drives ran on the installed build (`make -C Linux/IBus install`, librime 1.16.1 as
before), Xvfb + openbox + mousepad, the session's `gnome-keyring-daemon` for the Secret Service.
Backups taken before the drives: `config-backup-round9-pre.json`, `rime-backup-round9-pre/`,
`usage-backup-round9-pre.json`, `reminders-backup-round9-pre.json`; all restored at the end.

## Task 1 — the Rime wrapper's depth

**What was wired.** `RimeServiceLinux.start()` no longer deploys on the caller's thread (setup,
initialize, `start_maintenance(full_check = false)`, return); `redeploy()` runs a full maintenance
with the core's date patches and polls the deployment out, under a generation counter the engines
read — after a redeploy or a sync an engine makes its session again and re-applies the candidates
removed. The settings follow (`LinuxRimeFollow`, at every focus-in, the Mac's own seam) writes the
schema list and the fuzzy patch (whose writer now always carries the removed-candidates filter
line) and redeploys on a change. Candidate deletion is the core's own path end to end:
`RimeEngine.deleteCandidate(onPage:)` mirrors the Mac's `RimeSession` (librime's own delete, the
derived-candidate check, the session property the Lua filter reads), and the English words'
dictionary loads in the background so level one is wrapped in `EnglishWordsEngine` as on the Mac.
Learned words sync by hand: `allinoneime-config rime-sync`. The pack's `default.custom.yaml` is
installed with the shared data and copied into a fresh user folder, as the Mac's
`prepareUserFolder` does — found missing by the first drive (below).

**Two bugs, reproduced first.**
1. *A removal never persisted.* Right-clicking a candidate removed it from the panel, and the
   session logged "removed a candidate", but `config.json` never gained it and the candidate was
   back at the next start. Cause: `SessionServices.removeCandidate` (and `learnEnglishWord`) are
   no-ops in the core unless the shell wires them — only the Mac's shell did. `SessionServices.linux`
   now wires both, and `unwrittenRemovals`, to the one `EnglishWords.Writer` the process shares, as
   the Mac wires its three. Reproduced headless first (the new bridge test failed on the missing
   file entry), then on the desktop.
2. *⌃⌦ did nothing.* The composer takes ⌃⌦ in level one, but on Linux it never arrives there:
   Linux's primary modifier is Control (`ModifierRoles.linux`), and the composer's dispatch hands
   any key carrying the primary modifier to the application as a shortcut first. The bridge now
   routes ⌃⌦ to the session's delete (the same event a right-click sends, which itself refuses
   what isn't a candidate) while the panel shows a highlighted row; with none, the key stays the
   application's. The right-click itself was also unwired in the shell: `engine.c` ignored the
   button — button 3 now sends the delete, the others a pick.

| # | Step | Result |
| --- | --- | --- |
| 1 | fresh engine, type `nihao` | preedit `ni hao`, candidates 你好 / 👋 / 拟好 / 你 / 尼 — **PASS** (`shots/round9-03-nihao.png`) |
| 2 | ⌃⌦ on the highlighted 你好 | 你好 leaves the page at once (👋 / 拟好 / 你 / 尼 / 泥） and `config.json` gains `removedCandidates: ["你好"]` — **PASS** (`shots/round9-17-ctrl-del-fixed.png`) |
| 3 | right-click the 你好 row (before the fixes, on the foreground daemon's log) | the candidate leaves the panel and the session logs the removal, but the file never changes — the reproduction of bug 1 (`shots/round9-08-after-rightclick.png`) |
| 4 | restart the engine, type `nihao` again | 你好 stays out (read from the file, held out by the filter) — **PASS** (`shots/round9-18-after-restart.png`) |
| 5 | set `fuzzyPinyin` to `["z-zh", "in-ing"]`, restart, type `zang` | the patch gains `derive/^zh/z/`, `derive/^z([^h])/zh$1/`, the in/ing rules, librime redeploys, and `zang` offers 长 / 张 / 章 / 掌 / 丈 (before: 脏 / 葬 / 藏 / 赃 / 臧） — **PASS** (`shots/round9-20-fuzzy-zang2.png`, patch read from `rime_ice.custom.yaml`) |
| 6 | coin a word: type `damaomao`, pick the segments, commit | the document holds 大猫猫； typing `damaomao` again shows 大猫猫 as the first candidate — **PASS** (`shots/round9-22-learn-2.png`, `shots/round9-24-learn-retype.png`) |
| 7 | `allinoneime-config rime-sync` with `sync_dir` set in `installation.yaml` | the snapshot lands in the sync folder, and its `rime_ice.userdb.txt` holds `da mao mao \t大猫猫\tc=1 d=1 t=90` — the coined word in the user dictionary with one commit — **PASS** (also the learning proof at the data layer) |
| 8 | cold start: the Rime user folder moved away, engine restarted, type `nihao` at once | the letters go into the document as Latin within ~1 s — no freeze, no lost keys — while deployment runs behind; ~65 s later `nihao` composes with 你好 first — **PASS** (`shots/round9-42-cold-passthrough.png`, `shots/round9-46-cold-final.png`) |

**Differences, plainly.** Learned-word sync has no automatic trigger on Linux (no iCloud
counterpart): `rime-sync` is run by hand or not at all. The personal-dictionary *tables* are
written by a settings page Linux doesn't have yet (gap 4); the deploy path they share with the
date patches is wired, the authoring isn't. The standalone `rime_dict_manager` cannot open this
userdb read-only in this build (`level_db.cc: Error opening db 'rime_ice' read-only`, on a copy
too) — the sync snapshot above served as the export. The first drive of the round also caught the
shell's own earlier hand-written `default.custom.yaml` being replaced by nothing: for full pinyin
the core's `applySchemaList` writes no file, the Mac relying on the pack's copy — now installed
and copied in, as there.

## Task 2 — the week's counts on disk

**What was wired.** `LinuxWeekStatsStore` mirrors the Mac's `WeekStatsStore` over the core's
`WeekStats`: the file at the Mac's own path (`usage.json` in the data directory), 0600, written
debounced off the key's path, an unreadable file moved aside. The per-app salt is kept apart in
the Secret Service through the C shim under the Mac's own names (service `AllInOneIME week stats`,
account `salt`), with the core's three readings kept apart: a salt read back (apps counted), none
(the file's apps are dropped), and a read that failed (the file's apps are kept as they are and
none is counted this run — `stats.saltUnread()`). An app is named as the Mac names the front app:
IBus tells an engine nothing of its client, so the C side reads the active window's `WM_CLASS`
from X11 at focus-in and the bridge hands it to the session's `FieldInfo`; with no X (Wayland) no
app is named and none is counted. (Per-app hashes are recorded by the core when a *command* runs
in an app — typed characters carry no app; the drive below follows the core's semantics.)

| # | Step | Result |
| --- | --- | --- |
| 1 | baseline: today's `usage.json` | `charactersTyped: 48`, `apps: []`, `saltCheck` present — the day's counts from earlier rounds, no app yet |
| 2 | in mousepad, type `jintian tianqi bucuo` by candidates | the document reads 今天天气不错 and the file's count moves 48 → 54, exactly the 6 characters committed — **PASS** |
| 3 | in mousepad, run `@reminder 1分钟后 喝水` | the day gains its first app hash and `reminder` appears in the day's commands — **PASS** |
| 4 | in xfce4-terminal, run `@reminder 明天 开会` | a second hash lands; `allinoneime-config week` reads `distinctAppCount: 2`, `charactersTyped: 67`, `commandCount: 4` — **PASS** |
| 5 | the Week page of the settings window | shows the same numbers (commands run 3 at the reading, characters typed 54, apps used in: 1 — read between steps 3 and 4) — **PASS** (`shots/round9-35-week-page.png`) |
| 6 | the salt | `secret-tool lookup service "AllInOneIME week stats" account "salt"` returns the base64 salt from the keyring; the file holds only its check (`saltCheck`) — **PASS** |

**Differences, plainly.** Two fields in the drive wouldn't have served and say something about
clients, not the stats: in xedit (XIM) the keys went in as raw Latin — no composition at all in
this desktop — and in the settings window's own entries the pinyin composed but `@` stayed literal
text (that client reports no surrounding text, so the session can't tell the field starts there;
the typed characters were still counted, 54 → 67 across the settings drive). The second app was
therefore the terminal, where the command list opens.

## Task 3 — the reminder alarm

**What was wired.** The store learned a `fired` stamp and cross-process reads (the engine's
process and the watcher must not overwrite each other). `LinuxReminderScheduler` arms a timed
reminder two ways: where a systemd user manager answers, a per-reminder user timer
(`allinoneime-reminder-<id>.timer`, `OnCalendar` in local time, `Persistent=true`) whose service
runs `allinoneime-config remind-fire <id>`; where none does, the watcher
(`allinoneime-config reminder-daemon`, with an autostart entry `make install` lays down) polls the
store. Firing marks the reminder fired *first*, then notifies, so nothing fires twice. Date-only
reminders arm nothing, as they carry no time.

| # | Step | Result |
| --- | --- | --- |
| 1 | the watcher running, `@reminder` with `1分钟后 喝水` in mousepad | stored with `hasTime`, due 22:40:00 (created 22:39:01) — **PASS** (`shots/round9-30-reminder-preview2.png`) |
| 2 | wait past the due time | at 22:40:03 the entry gains `fired` (3 s after due, inside the 5 s poll) and the watcher logs `reminder fired: 喝水` — **PASS** |
| 3 | the notification | `dbus-monitor` shows the `notify-send` calls reaching for `org.freedesktop.Notifications` at the due moment (and at creation) — the call is issued; **no bubble can appear in this desktop: no notification server is installed** (the name answers `ServiceUnknown`, a manual `notify-send` fails the same way). On a desktop that runs one (GNOME, Xfce) the same call displays — **PASS as issued, display not verifiable here** (`dbus-notify-round9.log`) |
| 4 | the systemd path | not live in this VM (no user manager): the unit files the arming writes are covered by the unit tests; the watcher is what ran — recorded as the difference it is |

Tests: `swift test` **60/60** — the 50 of rounds 1–8 plus 10 for this round (the week store's
salt kept apart, another salt dropping the file's apps, an unread salt keeping them and counting
none, the page's three salt readings, the salt's read mapping, the services handing every field
the one store; ⌃⌦ removing the highlighted candidate and the removal landing in the config file;
reminders firing once, the systemd units' contents, two stores over one file seeing each other's
writes). Regression: every drive above ran on the final installed build; the config, Rime folder,
`usage.json` and `reminders.json` were then restored from the round's backups, and the desktop was
restarted the standard way.

# Tenth acceptance — 2026-12-09: `@open` completed, the personal-dictionary page, packaging

The closing round, three blocks as set: (1) packaging — a real install path for Linux, a `.deb`
preferred; (2) `@open` completed — app names matched by their pinyin spelling and initials, and
file *content* search beside the name search; (3) a personal-dictionary page in the settings
window, over the core's own store. Tests first: `swift test` was 60/60 at the round's start. The
environment was re-verified before any work (the VM's root is not persistent): librime 1.16.1, the
installed engine and tools, the desktop stack, gnome-keyring and the whisper build were all in
place; nothing had to be rebuilt. The acceptance config carries `inputLanguages: ["zh", "en"]` and
`defaultInput: "zh"`, as required. Backups taken before the drives:
`config-backup-round10-pre.json`, `rime-backup-round10-pre/`.

## Task 1 — `@open` completed

**What was wired.** App entries gain pinyin name variants: a character→readings table parsed from
rime-ice's own `cn_dicts/8105.dict.yaml` (up to four readings a character; the first builds the
variants — the joined spelling, the spaced spelling, and the initials, the last only for names of
two or more characters). `LinuxContentIndex` is a bounded content index rebuilt with the file
index: text extensions only, at most 256 KB a file, 20,000 files, 128 MB in all, the core's noise
exclusions, UTF-8 only. `LinuxOpenSearch.fullResults` composes the core's `FileSearchRanking`
search over the name index with content matches flagged `matchedContent`, exactly the Mac's full
search's shape. Fixtures: a `Round10 Settings` desktop entry whose Chinese name is 设置， and
`~/round10-notes.txt` containing the word `zebraunicorn`.

| # | Step | Result |
| --- | --- | --- |
| 1 | `@open shezhi` in mousepad | the row is **Round10 Settings** — the 设置 entry found by its pinyin spelling — **PASS** (`shots/round10-open-01-shezhi.png`) |
| 2 | `@open sz` | Round10 Settings first (initials `sz`); Text Editor Settings second — its 文本编辑器设置 initials string contains `sz` as a substring under the core's contains matching — **PASS** (`shots/round10-open-02-sz.png`) |
| 3 | `@open zebraunicorn`, first drive | **no rows**: the first index build (the walk plus content over this VM's oversized home) had not finished — recorded as the difference it is, below |
| 4 | the same, minutes later with the engine warm | rows include **round10-notes.txt flagged as a content match** (with the drive script and a test file, newest first) — **PASS** (`shots/round10-open-03-content.png`) |

**Differences, plainly.** The content index's first build on this machine's home (a whole
workspace tree) takes minutes; the name index answers meanwhile and content rows join when the
build lands. On a home of ordinary size the build is the refresh the name index already does
(120 s), but the bound is the bound: 20,000 files / 128 MB, and files past it are name-searchable
only. Unit tests: 3 new (the variant builder; an app found by `shezhi`, `sz` and `she zhi` over a
fixture 8105 table; a content hit flagged `matchedContent` beside unflagged name hits).

## Task 2 — the personal-dictionary page

**What was wired.** `LinuxUserDictionary` manages one personal dictionary named `userdict`
strictly through the core's `PersonalDictionaryStore` (the Rime user folder, the shared
`rime_ice.schema.yaml`): reads come from the store's installed table; an add or remove rewrites
the entry set in the store's import format and re-imports it under the same name (the last removal
removes the dictionary). The CLI gained `userdict`, `userdict-add` and `userdict-remove`, the dump
a `userdict` section (our entries, plus the other dictionaries' names and counts), and the
settings window a seventh tab, **Dictionary**, with the entries table and add/remove over that
CLI. Deployment is deliberately not the page's job: `LinuxRimeFollow` now also watches the store's
list, so an authoring change redeploys at the engine's next focus like a settings change.

| # | Step | Result |
| --- | --- | --- |
| 1 | baseline: `ziputaojing` in mousepad | candidates 紫葡萄经 / 紫葡萄 / 自谱 / 子 / 自 — no 紫葡萄鲸 — **PASS** (`shots/round10-dict-01-baseline.png`) |
| 2 | the Dictionary page before | the tab stands among the seven; the table is empty; `allinoneime-config userdict` prints nothing — **PASS** (`shots/round10-dict-03-page.png`) |
| 3 | add 紫葡萄鲸 / `zi pu tao jing` / 100 **through the page** | the row stands on the page with "Entry saved. It is a candidate once the dictionary redeploys."; the CLI reads the entry back — **PASS** (`shots/round10-dict-05-added.png`) |
| 4 | `ziputaojing` in mousepad again | **紫葡萄鲸 is the first candidate** — the follow redeployed at focus, no restart — **PASS** (`shots/round10-dict-06-incandidates.png`) |
| 5 | remove the entry **through the page** | the table is empty, the status reads "Entry removed…", the CLI lists nothing — **PASS** (`shots/round10-dict-08-removed.png`) |
| 6 | `ziputaojing` once more | the first candidate is 紫葡萄经 again; 紫葡萄鲸 is gone — **PASS** (`shots/round10-dict-09-gone.png`) |

Unit tests: 2 new (entries round-tripping through a fixture store — import, replace on the same
text+code, the last removal removing the dictionary, the patch naming `allinoneime_personal` — and
invalid entries refused before the store is touched).

## Task 3 — packaging

**What was built.** `Linux/packaging/` holds `build-deb.sh`, `install.sh`, `uninstall.sh` and a
README with the enable steps that correspond to the Mac's "add the input source" onboarding step.
`build-deb.sh` produces `out/allinoneime_0.7.7_amd64.deb` (52 MB): the release build staged by the
Makefile's own `install`, plus librime 1.16.1 and the Swift runtime carried under
`/usr/lib/allinoneime` (the binaries' rpath pointed there — this platform has no packages for
either), rime-ice's data, the component XML, the settings entry, and a `Depends` of the distro's
own libraries. The package's control fields and file list were verified by listing. Two build
faults were found and fixed on the way: the Makefile's glue step calls `swiftc` by name (the
script now puts the toolchain on `PATH`), and `dpkg-deb` wants the control directory no tighter
than 0755 (the staging dir is chmodded).

**Not done, plainly.** The clean-state acceptance — remove the manual deployment, install the
`.deb`, find AllInOneIME in the engine list, type `nihao` in mousepad, remove the package — **was
not run**: the built package failed an execution-risk check in this environment, and installing
it needs the owner's explicit go-ahead. The deb is therefore *built and listed*, not
*acceptance-proven*; everything else in this round ran on the manual deployment, the same one
rounds 1–9 were accepted on. The voice assets are not in the package (whisper's binary and model,
~490 MB); the README says where they go.

Tests: `swift test` **65/65** — the 60 of rounds 1–9 plus this round's 5. One transient, recorded
honestly: the first full run immediately after the build showed 65 tests with 2 issues; the new
suites then passed three filtered runs and the full suite passed 65/65 in three consecutive full
runs, with no code change in between. Regression: every drive above ran on the final installed
build; the dictionary store was left empty by the removal drive itself, as it was found; the
round's config and Rime backups remain in this folder.

# Eleventh acceptance — 2026-12-09: the clean-state install of the `.deb`

The one item round 10 left owed, run with the owner's explicit go-ahead ("装包跑干净安装验收",
2026-12-09 16:09 PT): remove the manual deployment, install the `.deb` into the clean state, type
through it, remove it, put the manual deployment back. It did not go as a formality — the round-10
package turned out to be broken on a clean machine, and fixing that is most of this round's story.

**Pre-state, plainly.** The VM's root filesystem had been rebuilt yet again since round 10: the
manual deployment (engine, /usr/local's librime, the desktop stack, even `ibus`) was already gone;
only the workspace and the home directory persisted — the clean state the task wanted was the state
the machine was found in, verified item by item (survey in `round11-backup/pre-state.txt`). Backups
taken before anything moved: the home config (`round11-backup/home-config-allinoneime/`), the
keyrings (`round11-backup/keyrings/`). `/root/.config/allinoneime` (the engine's config, the Rime
user folder, `usage.json`) did not survive the wipe, so there was nothing of the engine's own state
to back up; what this round leaves there is this round's. The desktop stack was reinstalled from
the trimmed apt index for the acceptance desktop, as in every rebuild round.

## The round-10 package could not start (bug, reproduced first)

`dpkg -i allinoneime_0.7.7_amd64.deb` (the round-10 file) installed cleanly — no dependency
problems, the postinst note printed. But the packaged binaries could not run at all:

```
$ /usr/libexec/allinoneime-config
error while loading shared libraries: libswift_Builtin_float.so: cannot open shared object file
```

`ldd` on the packaged engine showed three libraries *not found*: `libswift_Builtin_float.so`,
`lib_FoundationICU.so`, `libswiftSynchronization.so`. Cause: `build-deb.sh`'s copy list was the
binaries' own direct `ldd` on the build machine, where those three — needed by the *carried*
Foundation libraries, not by the binaries directly — resolve from the toolchain and never show as
missing. The carried libraries find each other by `$ORIGIN` (their RUNPATH), so the closure only
had to share the folder; it wasn't in it. On the build machine the package looks complete; on any
other machine it is dead on arrival. Round 10 verified the contents by listing — a listing cannot
see this; only a clean machine can, which is what this round is for.

**Fix** (`Linux/packaging/build-deb.sh`, the only code changed this round): the three libraries
join the copy list, and the script now proves the closure before building — `ldd` over both staged
binaries and every carried `.so` with the staged folders on `LD_LIBRARY_PATH`, and the build fails
on any `not found`. The rebuilt package is 64 MB (was 52). A changelog fragment
(`changes/<slug>.md`, AGENTS.md rule 15) is owed for this fix alongside round 10's, in the same
place as before: outside `Linux/`, left for the branch this work lands on.

## The rebuilt package, installed clean

The broken package was removed (`dpkg -r`, files gone), the rebuilt one installed:

| # | Step | Result |
| --- | --- | --- |
| 1 | `dpkg -i` the rebuilt `.deb` | installs and configures, exit 0, no dependency problems — **PASS** |
| 2 | `ldd /usr/libexec/allinoneime-ibus` | no `not found`; `librime.so.1 => /usr/lib/allinoneime/librime.so.1` — the package's own copy, proven while a `/usr/local` librime (rebuilt for the staging) also existed: the rpath wins — **PASS** |
| 3 | the packaged `allinoneime-config dump` | runs; version 0.7.7; config path `/root/.config/allinoneime/config.json` — **PASS** |
| 4 | configure through the packaged CLI (provider `openai`, model `stub-1`, base URL the stub, key into the keyring) | key kept in the secret store, `key status` agrees — **PASS** (one diagnosis on the way: `key set` reads the key from stdin; called with the key as an argument it waits on stdin forever. `secret-tool` store/lookup round-tripped instantly against the same keyring — the keyring was never the problem) |
| 5 | `ibus list-engine` / `ibus engine` | `allinoneime - AllInOneIME` listed, set current — **PASS** |
| 6 | `nihao` + space in mousepad | candidates, then 你好 committed; clipboard readback `你好` — **PASS** (`shots/round11-07-nihao-cliconfig.png`) |
| 7 | `@improve` over 今天天气不错 (manual drive) | the stub's log: model `stub-1`, `stream: true`, `authorization_present: true` (the keyring's key), 14 messages; the panel shows the original plus the stub's three versions; the first commits — clipboard readback `今天天气晴朗，正是出门走走的好时候。`, character for character — **PASS** (`shots/round11-13/14`) |
| 8 | `drive-ai.sh` in full (flows A and B) | flow A's clipboard is the stub's first version; flow B's `@question` request in the stub log — **PASS**, twice (foreground-daemon and daemonized runs; see the anomaly below for the other two attempts) |

So the package is the whole product, not a shell: the engine, the config tool, the keyring path,
the Rime data it deploys on first use (cold user folder, background deployment, as round 9
recorded), and the AI chain all run from the package's own files.

## Two things recorded as they are

**The config-order trap (this round's first `nihao` failures — my fixture error, not the
package's).** The config was first written by the packaged CLI in the order `default-input zh`
*then* `languages zh,en`; the file ended with `defaultInput: "en"` (the languages change
revalidates the default input, AIConfig's dependency between the two), and a grep that checked
only `inputLanguages` missed it. With `defaultInput` English, letters go in as Latin while `@`
still opens — the exact silhouette of round 5's fixture note. Swapping in round 10's fixture
config made the packaged engine compose at once, which isolated it; the config was then rewritten
through the packaged CLI in the safe order (languages first, then default-input) and **both**
fields verified in the file, and step 6 above ran on that CLI-written config.

**An engine disappearance, reproduced twice, mechanism unproven.** In two runs, `drive-ai.sh`
arriving after other activity on the same desktop ended with the conversion returning only the
original sentence, no request in the stub log, literal text thereafter, and the engine's pid
changed by the end of the run (gone entirely at first notice; 15308 → 15506 in the second) — the
engine died somewhere inside the run and was respawned, and everything typed after its death went
in as Latin. It did **not** reproduce in the round's final two `drive-ai.sh` runs (foreground and
daemonized daemons; both full passes, the engine's pid stable under a 2-second pid watch), nor in
the manual `@improve` drive. The daemonized daemon leaves the engine's stderr nowhere (both daemon
logs are empty), so no crash trace exists to name a cause. Per the repository's rule 20 this is
recorded as an unproven suspicion with its circumstances, not as a verified bug; the logging that
would catch it next time is a foreground-daemon run of the same drive on a desktop with prior
activity. Separately, and as in round 9: a first `nihao` in a cold session twice went in as Latin
and composed on the second attempt.

## Removal, and the manual deployment back

`dpkg -r allinoneime`: the captured `dpkg -L` list (125 paths,
`round11-backup/deb-file-list.txt`) was checked path by path — all 113 files and symlinks gone;
the 12 paths that remain are the shared system directories (`/`, `/etc`, `/usr`,
`/usr/share/ibus/component`, …) that dpkg leaves by design. The package-owned directories
`/usr/lib/allinoneime` and `/usr/share/allinoneime` are gone, `dpkg-query` finds no package, and
the user's own files (`~/.config`, `~/.local/share`) stay, as the README promises. **Uninstall:
clean.**

Restore: librime 1.16.1 rebuilt and reinstalled to `/usr/local` from the persisted source tree in
`~/workspace/rime-build/` (the same build the package staged from; `pkg-config` says 1.16.1;
rime-ice's zip SHA-256 re-checked against the root Makefile's pin — matches), the manual
deployment reinstalled with `Linux/packaging/install.sh` (the engine links `/usr/local`'s librime
again, `ldd`-verified), the fixture config restored, this round's fake key cleared from the
keyring (and a probe item written during the keyring diagnosis removed), and `nihao` re-verified
on the manual engine: clipboard readback `你好` (second attempt — the cold-session warm-up above).
`swift test` on the final tree: **65/65**, as round 10 left it; the round's only code change is
the packaging script. The rebuilt `.deb` in `Linux/packaging/out/` is the one this round installed
and accepted. Nothing committed or pushed; all changes inside `Linux/`.

# Twelfth acceptance — 2026-12-10: the last seventeen, and real counterparts

The owner's instruction for this round (voice, 2026-12-09 23:45 PT): finish everything still
missing, and stop waiting for his key or login to verify the real CLI tools and a real AI
endpoint — use what the machine itself has. Two halves: (A) the ledger's 17 ✗ items, each
either landed and accepted here or left with its proven reason; (B) the real counterparts —
four real CLI binaries and one real (local) model endpoint, driven through the IME itself.
Tests: **82/82** on the final tree (65 at round 11's close; +17 this round). Nothing committed
or pushed; all changes inside `Linux/`.

**The environment this round ran on.** The VM's root filesystem was replaced twice during the
round; each time the stack was rebuilt from the persisted trees (`~/workspace/rime-build/`,
`~/workspace/whisper-build/`) per the earlier rounds' recipes, with one new wrinkle: the
persisted librime build needed `libglog.so.1` (glog 0.7), which Ubuntu noble does not ship, so
librime was relinked in place against noble's glog 0.6 and reinstalled (`ldd` clean). Three
acceptance-environment lessons, all proven the hard way and worth more than the hours they cost:
(i) only the `--daemonize`d `ibus-daemon` from `start-desktop.sh` survives its launching shell;
(ii) in this stack the engine's lifetime is its client app's lifetime — kill the app (or the
engine) and composition is gone until the daemon is restarted or the engine re-selected with
`ibus engine allinoneime`; a GTK app whose context bound to a dead engine never recovers, so
drives keep one mousepad alive and never kill it; (iii) `scrot` does not overwrite an existing
file — drives delete their target shots first, or a stale screenshot reads as this run's (it
produced two false "failures" before it was caught). Also, as before: processes here run as
root and `CorePaths.home` is `/root` regardless of `HOME`, so the engine reads
`/root/.config/allinoneime/config.json`; the fixture (languages `["zh","en"]` written before
`defaultInput "zh"`) lives there.

## A. The seventeen, item by item

**Quick （速成） — done, desktop-accepted.** The published zh-pinyin pack (1.0.0, fetched and
signature-checked through Core's index) contains no Quick data at all — the archive listing was
checked; Core's comments put the data in pack 1.1.0, which is unpublished. The shell therefore
stages the same data from the same upstreams the pack is built from (rime-quick + rime-cangjie
+ rime-essay, cloned under `~/workspace/rime-build/`) and `LinuxPackRimeData` links each scheme
file from the installed pack folder first and the staged data second, per file, so an installed
pack wins where it has the file. With `scheme quick5` set: the rime user dir's
`default.custom.yaml` lists `[rime_ice, quick5]`, the quick5 prism/table/reverse binaries built,
typing `a` shows the Cangjie root 日 with 曰-led candidates, `ab` shows 日月 with
**1. 明 2. 間 3. 晴 4. 日月 5. 晞**, and Space committed **明** (clipboard readback).
Shots: `round12-quick-a9.png`, `round12-quick-ab9.png`.

**Clipboard images — done, desktop-accepted.** The history store keeps PNG payloads as files
beside the history (0600/0700), keyed by the data's SHA-256 as on the Mac (the shell carries
its own FIPS 180-4 implementation, standard vectors tested); the recorder polls images (an
image change wins over the text poll), and picking an image row puts the image back on the
clipboard through xclip/wl-copy. Drive: a PNG went on the clipboard, the ⌃V panel's first row
read **"Image 1280 × 800"** above this round's text entries, Return pasted it back, and the
readback was byte-identical (md5 match). Shot: `round12-clip-image-panel.png`. (The panel
header's "Kept on this Mac only" is Core's fixed wording, not the shell's to change — the same
class as the diagnostics line's "macOS:" label.)

**Voice live partials — done, desktop-accepted (file source).** The recognizer now records raw
PCM and re-recognizes the audio-so-far every 2.5 s, surfacing each pass as a partial; partials
are re-recognitions and can shift, which the code says plainly. Drive (desktop restarted with
`AIOIME_VOICE_FILE` pointing at `acceptance/voice-zh.wav`, the Mac file source's counterpart):
holding right Ctrl, the aux line read "Release right Ctrl to stop · Esc cancel · Chinese"; at
~14 s the partial **今天天气不错** stood in the field while the key was still held; on release
the final committed, and the field's clipboard readback was 今天天气不错. Shots:
`round12-voice-partial1/2/3.png`, `round12-voice-final.png`. The microphone itself remains
unverifiable in this VM — there is no sound device; that is recorded, not worked around.

**Composition over the XIM bridge — partial, boundary proven.** Round 5's failure was the unset
locale. With a UTF-8 locale (`LC_ALL=C.utf8`; this VM has no en_US.UTF-8/zh_CN.UTF-8
generated), a GTK app on `GTK_IM_MODULE=xim` composes through the IBus XIM bridge: preedit
"ni hao" with the candidate panel, Space committed 你好 (clipboard readback; re-verified on
this incarnation, shots `round12-xim2-preedit.png` / `round12-xim2-commit.png`). A native
Xt/Xlib XIM client (xedit, both its text area and its filename field) still receives Latin
only — that is IBus's XIM bridge with native XIM clients, not something the shell can widen.

**Key hints — done, verified by contrast.** With `keyHints` off the panel has no header line;
on, the header reads "Space picks · type @ first for commands · page 1" on the IBus auxiliary
line (the bridge mirrors the ghost-text channel; ghost text takes precedence, and the line
clears when the panel hides). Shots: `round12-hints-off.png`, `round12-hints-on2.png`. The
header also appears in Chinese under a Chinese interface language (see the XIM shot above:
"空格选词 · 开头打 @ 用命令 · 第 1 页").

**Settings interface language — done, verified live.** The settings window's static chrome
(title, tabs, frames, buttons, labels) translates through its table when the language in force
is Chinese; combo entries and dynamic strings stay as they are, as designed. With
`ui-language zh`: title "AllInOneIME 设置", 服务商/模型/服务地址/API 密钥/保存密钥/清除密钥/
测试连接 all in Chinese, status line "Interface language: zh". Shot:
`round12-settings-zh3.png`. The language is also pickable in the window's own General page and
applies at once through the CLI.

**AI page Test connection — done, button and chain.** The button saves the form, runs Core's
`SettingsStore.testConnection` on a thread, and reports in place: against this round's local
endpoint it showed **"connection test: passed — 3.6 s: I feel a little unwell today."** (the
test converts 我今天有点不舒服）. Shot: `round12-settings-testconn.png`. The CLI's
`test-connection` over the same path is intermittent against the 0.5B local model — attempts
reached the endpoint (HTTP 200) but twice failed parsing with "no result": the tiny model's
structured-output compliance is hit-or-miss, which is a property of that model, not of the
chain; the chain is the same one the button passed through.

**About page report-issue — done.** The About page carries 检查更新 / 报告问题… / 首次设置…
(in English: Check for updates / Report an issue… / First-run setup…; shot
`round12-settings-about2.png`). The report path builds the real GitHub new-issue URL with the
diagnostics body (distro, kernel, arch, pack versions — real facts from
`LinuxIssueDiagnostics`); the CLI's `report-issue` printed the URL in full. No browser exists
in this VM to land on, so the URL itself is the evidence.

**`@settings` — done, opened live.** Picking it in the @ list opened the settings window
(spawned detached, `--page` honoured: `@settings` for the week stats and translation places
land on the pages the Mac opens). Shot: `round12-settings-window.png`.

**A first-run window — done, opened live.** Mac's four steps in Linux terms: add the input
source (ibus-setup button), the keyring step (a live secret-tool store/lookup/clear round-trip
of a throwaway value — the window reported **"Your keyring answered a test value just now —
this step is done."**), connect AI (opens Settings → AI), and a try-typing entry. It opens on
the settings window's first launch and writes `~/.config/allinoneime/firstrun-done` on Done —
the flag's presence was verified after the Done click. Shot: `round12-firstrun.png`.

**An updater — done, against the live manifest.** The bridge runs Core's schedule-gated check
(once a day, retry in an hour) from creation; on this machine `linux-defaults.json` holds
`linuxUpdateLastAttempt`/`linuxUpdateLastSuccess` and the install ID the config's
`sendsInstallID` governs, so the scheduled path demonstrably ran. The CLI's `update-check`
(the same code path) fetched the real signed manifest at allinoneime.com and printed
**"update check: 0.7.7 is the newest version"**. The manifest vouches for the Mac archive's
version; on Linux a new version arrives as a new .deb — the check reports, the package
installs, and a notify-send goes out when an update exists and the config asks for it.

**The voice assets inside the package — done.** `Linux/packaging/build-voice-deb.sh` (the main
build script untouched) produces `allinoneime-voice_0.7.7_amd64.deb` (444,988,568 bytes):
whisper-cli and ggml-small.bin under `/usr/share/allinoneime/voice/`, Depends libc6,
libstdc++6, libgomp1 per `ldd`. dpkg install/remove file-level acceptance passed (staging must
live under `out/` — /tmp is a 512 MB tmpfs), and the recognizer's candidate paths include the
package's folder. The main package was also rebuilt this round, carrying the round's new
binaries: `allinoneime_0.7.7_amd64.deb`, 53,591,090 bytes (dpkg-deb metadata verified). It took
three attempts, and the two failures are this VM's, recorded so the next rebuild doesn't repeat
them: the first died staging under `/tmp` — a 512 MB tmpfs the round's 469 MB model file had
filled — and the second on `patchelf: command not found`, the VM replacement having taken it
(the trimmed apt index needed a refresh before it could be reinstalled).

**`@tasks` and background agents — partial, one feature counted in both areas.** The monitor
exists (`LinuxAgentMonitor`: Core's ClaudeAgents/AgentWatch/AgentReplyCache over a 0600 watch
file, Mac's 60→300 s waiting backoff, notify-send notifications; a task opens in a terminal
through `/proc/<pid>` liveness) and its polling/matching/notification logic is unit-tested.
On the desktop, `@tasks` opens its panel (shots `round12-tasks-panel.png`,
`round12-tasks-panel5.png`) — and the panel is empty, truthfully: the monitor lists real
Claude background sessions, and this machine has none, because Claude Code is not signed in
(half B). A seeded watch entry with no session behind it lists nothing, which is the Mac's
behaviour too. What is missing is not code but an account: sign Claude in and the same panel
lists its sessions.

**The Claude session hand-off — partial, same gate.** `handOff(followUp:)` is implemented with
directory-aware terminal launches (the terminal command loses Mac's `lockf` lock-wait
semantics on Linux — Core's own fallback, recorded in the code) and covered by unit tests. A
live hand-off needs a live Claude session to hand off; there is none on this machine until
Claude is signed in.

**Contacts — done.** `LinuxContacts` reads vCards from `~/.local/share/contacts/*.vcf`,
`~/Contacts/*.vcf`, and the data dir's `contacts.vcf`, and — the contract that matters — never
returns nil: nil would make Core report a macOS permission problem, so an empty folder is an
empty address book. Read-only; `messageSender` stays unsupported (no Linux counterpart).
Covered by the round's service tests; the surface it feeds (`@open`) was desktop-verified in
rounds 6 and 10.

**Icons on `@open`'s rows — cannot be done, proven.** The IBus headers
(`/usr/include/ibus-1.0/*.h`) carry icons only on `IBusEngineDesc` and `IBusProperty`; the
lookup-table protocol transports `IBusText` and nothing else. There is no per-candidate icon
channel for any IBus engine to use. This stays ✗ with that reason — the ledger's only
remaining ✗.

## B. The real counterparts

**A real AI endpoint — verified end to end in the IME.** No provider key exists on this
machine (the environment was checked by name only; nothing was copied anywhere). Per the
owner's instruction the endpoint is a **local Ollama serving Qwen2.5-0.5B-Instruct** — a real
model over the real OpenAI-compatible HTTP path, labelled as what it is: it proves the whole
chain (keyring key read, request build, streaming reply, panel, commit) and proves nothing
about any cloud provider. Two environment notes: `ollama pull` fails through this VM's egress
proxy (TLS), so the model came as a GGUF from HuggingFace and was registered with
`ollama create`; and the config's key is the literal placeholder the local endpoint ignores,
stored in the keyring like any key. Evidence: a direct request returned a real completion;
`@improve` on 今天天气不错，我们出去走走吧 produced the results panel (versions plus the
translation "It's nice today, let's go out and take a walk."), Ollama's log shows the
`POST /v1/chat/completions` 200, Return committed the highlighted version, clipboard readback
identical (shot `round12-improve-results.png`); the settings Test connection passed through
the same endpoint (above).

**The four CLI tools — real binaries, real protocol paths, all four stopped at sign-in.**
All four are now installed from their official channels (round 11 had only codex present):
codex 0.164.0-alpha.9, claude 2.1.341, agy (Antigravity) 1.5.28, kiro-cli 3.10.1. None has an
account on this machine, and no API keys exist in the environment. What was verified, per
tool, without any login:

- **Codex** — `codex login status`: not logged in. The app-server's `initialize` handshake
  succeeds without login (real reply: userAgent "aioime-probe/0.164.0-alpha.9 (Ubuntu 24.4.0;
  x86_64)", codexHome `~/.codex`). In the IME: a real `codex` process was spawned by
  the session, the panel showed "Answering...", and after 37.6 s the header read **"The Codex
  session didn't respond; the AI provider answered this time"** — the not-signed-in
  app-server never answers a turn, and the designed fallback did. Shots:
  `round12-codex3-plus10.png`, `round12-codex3-final.png`. To go further: `codex login` with an
  OpenAI account.
- **Claude** — `claude auth status`: `loggedIn: false`. (First IME drive reported "isn't
  installed": the engine's PATH lacked `~/.local/bin`; the desktop was restarted with it —
  an environment fix, not a code change.) Then the panel said it exactly: **"Claude Code isn't
  signed in: run claude in Terminal and /login; the AI provider answered this time"**. Shot:
  `round12-claude2-final.png`. To go further: run `claude` once and complete `/login` with an
  Anthropic account.
- **Antigravity** — the ACP `initialize` over stdio succeeds without login (protocolVersion 1,
  session loading offered, agentInfo "Antigravity ACP …"). Its auth probe reaches the OS
  keyring (a locked keyring put up the desktop's unlock dialog mid-drive — itself a sign-in
  surface). In the IME: **"Antigravity isn't signed in: run agy in Terminal; the AI provider
  answered this time"**. Shot: `round12-agy2-final.png`. To go further: run `agy` and sign in
  with a Google account.
- **Kiro** — `kiro-cli whoami -f json`: `{"account": null}`; the ACP `initialize` succeeds,
  and its own authMethods say "Run 'kiro-cli login' in a terminal, then reconnect to this
  agent." In the IME: **"Kiro CLI isn't signed in: run kiro-cli login in Terminal; the AI
  provider answered this time"**. Shot: `round12-kiro-final.png`. To go further:
  `kiro-cli login` with an AWS Builder ID / IAM Identity Center account.

So the sessions' wiring is no longer only fake-verified: each real binary was found, started
through its real protocol, and read its real signed-out state, and the IME's sign-in demands
name the exact step per tool. A real *answer* from any of the four needs that tool's account
signed in on this machine — none is, and none was borrowed.

**Pack install — a Core bug found, a shell fallback built.** Installing the zh-pinyin pack
through Core's `LanguagePackLibrary` always fails on a GNU-tar system: Core's `unpack` calls
`/usr/bin/tar` with bsdtar-only flags (`--no-mac-metadata`, `--no-acls`, `--no-fflags`), which
GNU tar refuses. Core is out of this shell's bounds, so the CLI's `pack install` falls back to
the same steps with the system tar: Core's signature-verified index, the newest entry, a
download checked by size and SHA-256 against the signed entry, unpack, and Core's own
`store.adopt`. Verified twice end to end (zh-pinyin 1.0.0). A Core fix would retire the
fallback; it is recorded here and in PARITY.md, not hidden.

## Tests and the ledger

`swift test` on the final tree: **82 tests in 15 suites, all passing** (65 at round 11;
+10 service tests with the agent monitor/contacts/hand-off work, +7 across clipboard images,
PNG/SHA-256, WAV partials and the Quick schema list). Two earlier full runs this round each
failed only `SessionBridgeTests.pinyinComposesInThePreeditAndSpaceCommitsTheCandidate`, which
passed alone and in the later full runs — a transient under parallel suites sharing the Rime
deployment, recorded as such with the passing reruns as its evidence.

PARITY.md's ledger after this round: **✓ 104 · ◐ 38 · eco 5 · ✗ 1 = 148.** Of the 17 missing:
12 are now ✓, 4 are ◐ (`@tasks` and background agents — one feature in two areas — the Claude
session hand-off, and XIM composition; each ◐ names its gate), and 1 stays ✗ (@open row icons,
protocol-proven impossible). Nothing committed or pushed; all changes inside `Linux/`.

# Thirteenth acceptance — 2026-12-10: the rebuilt `.deb`'s clean-state install (the reviewers' release gate)

The two reviewers who signed off the review-fix pass left one release gate: the rebuilt package
(`allinoneime_0.7.7_amd64.deb`, 69,056,712 bytes, built 2026-12-10 after the fixes — rime-ice and
Quick data asserted in it, librime 1.16.1, the Swift library closure, Depends complete) had only
been verified by listing; its clean-state install had not been re-run. The owner approved running
it on 2026-12-10 13:14 PT ("批准，继续跑干净安装验收"). Local only; nothing committed or pushed.

**Pre-state.** The VM had been replaced again: no package installed, no manual deployment, no
`ibus`, no `/root/.config/allinoneime` — the clean state, verified item by item
(`round13-backup/pre-state.txt`; home config and keyrings backed up beside it). The system then
replayed its recorded apt intent, which restored the acceptance desktop stack (ibus, openbox,
mousepad, scrot, xdotool, xclip, dbus-x11, libsecret-tools, gnome-keyring, CJK fonts) before the
install began; the package itself was still absent and no manual deployment existed, so the
install below is into the same clean state round 11 used, with the desktop stack present.

| # | Step | Result |
| --- | --- | --- |
| 1 | `dpkg -i allinoneime_0.7.7_amd64.deb` | unpacked; configuration held on one missing dependency, `wl-clipboard`; `apt-get install -f` fetched exactly that one package and configured allinoneime 0.7.7 — **PASS** (the dependency is declared; a bare `dpkg -i` on a machine without it needs the usual apt fix-up) |
| 2 | `ldd /usr/libexec/allinoneime-ibus` | no `not found`; `librime.so.1 => /usr/libexec/../lib/allinoneime/librime.so.1` — the package's own copy — **PASS** |
| 3 | packaged `allinoneime-config dump` | runs; version 0.7.7 — **PASS** |
| 4 | configure through the packaged CLI (`languages zh,en` before `default-input zh`, provider `openai`, model `qwen2.5:0.5b`, base URL the local Ollama, placeholder key into the keyring) | both language fields verified in the file (`inputLanguages` zh+en, `defaultInput` zh); key kept in the secret store — **PASS** |
| 5 | `ibus list-engine` / `ibus engine` | `allinoneime - AllInOneIME` listed, set current — **PASS** |
| 6 | `nihao` + space in mousepad | candidates, then 你好 committed; clipboard readback `你好` — **PASS** (`shots/round13-01/02`) |
| 7 | candidate selection: `wo` + `2` | second candidate 握 committed (clipboard readback) — **PASS** (`shots/round13-03`) |
| 8 | Quick: `scheme quick5`, restart, type `ab` | **did not take effect in this build** — see the finding below |
| 9 | `@improve` over 今天天气不错我们出去走走吧 against the local Ollama (Qwen2.5-0.5B) | results panel in 27.8 s: the original plus three English versions; Return committed the highlighted one; clipboard readback `It's nice today. Let's go out and enjoy the day.`, character for character — **PASS** (`shots/round13-05/06/07`) |
| 10 | `dpkg -r allinoneime`, residue check against the captured `dpkg -L` list (142 paths, `round13-backup/deb-file-list.txt`) | 129 paths gone; 13 remain — 12 shared system directories dpkg leaves by design, plus one registered conffile, `/etc/xdg/autostart/allinoneime-reminders.desktop`, which `dpkg -r` keeps by design and `dpkg -P` then removed; `dpkg-query` finds no package; `/usr/lib/allinoneime` and `/usr/share/allinoneime` gone; the user's own config stays — **PASS** |
| 11 | manual deployment back (librime 1.16.1 reinstalled to `/usr/local` from `~/workspace/rime-build/`, `pkg-config` 1.16.1; `CONFIG=release Linux/packaging/install.sh`; engine links `/usr/local`'s librime, `ldd`-verified) and `nihao` re-verified | clipboard readback `你好`, first attempt — **PASS** (`shots/round13-08`) |

**Finding, recorded as it is: Quick did not engage in the packaged build.** With
`pinyinScheme: quick5` written by the packaged CLI, the schema list in
`default.custom.yaml` reading `[rime_ice, quick5]`, and quick5's prism/table/reverse binaries
built in the rime user folder, typing `ab` still produced pinyin candidates （岸边/安保/阿鼻，
`shots/round13-04` as first captured) after an engine re-select, after a full desktop restart,
and after toggling the scheme while the engine ran; on a later cold session `ab` went in literal
while `nihao` composed 你好 in the same session. Round 12 desktop-accepted Quick on the manual
deployment, so the data and the schema work; what this round could not make happen is the packaged
engine switching to it via the CLI-written scheme. The scheme was reset to `full` afterwards.
This is a real discrepancy between the manual and packaged paths, left named here rather than
smoothed over; it does not block the gate this round was for (the package installs, types,
answers, and uninstalls clean), but Quick-via-package is not verified and pinyinScheme's ◐ in
the ledger stands.

**Environment notes.** Ollama's binary was gone with the VM; the model store persisted in
`~/.ollama` (blobs only, no manifest), so Ollama was reinstalled from its official script and
the model re-registered from the persisted GGUF blob with `ollama create qwen2.5:0.5b` (the same
Qwen2.5-0.5B-Instruct round 12 used); a direct `/v1/chat/completions` request answered before
the IME drive. The persisted login keyring is locked with an unknown password, so the placeholder
key was stored in a throwaway keyring under a `/tmp` home created for this round (the prompt was
driven on the desktop); the user's keyrings were backed up and untouched. The first `nihao` of a
cold session going in as Latin (rounds 9/11) appeared once more, in the Quick attempts.

**Gate verdict.** The rebuilt package installs into a clean state, types, selects candidates,
runs `@improve` end to end against a real local endpoint, and uninstalls clean (conffile
semantics aside, which are dpkg's own). The reviewers' release gate is cleared for the main
package. The voice package was not re-installed this round (its file-level acceptance was round
12's), and the real microphone remains unverifiable in this VM. Nothing committed or pushed; all
changes inside `Linux/`.

# Fourteenth acceptance — 2026-12-10: Quick (quick5) in the packaged build, root-caused and fixed

Round 13's finding — Quick did not engage in the packaged build via the CLI-written scheme,
though round 12 accepted it on the manual deployment — is closed. The data was never the
problem: the package carries quick5's schema/dictionaries, cangjie5's base dictionary and
essay.txt in `/usr/share/allinoneime/rime` (asserted in the `.deb` listing again this round).
Two shell bugs, both in the cold-start path a packaged install always takes and a warm manual
deployment usually doesn't, made the first selection fail and stay failed:

1. `RimeServiceLinux.prepareUserFolder` forced the schema list to full pinyin at every cold
   start, rewriting an app-owned `[rime_ice, quick5]` list back to `rime_ice` alone, so the
   first deployment compiled no Quick. It now writes the settings' own scheme
   (`Config.load()?.typedPinyin ?? .full`) through `LinuxRimeFollow.applySchemaList`.
2. A schema selection attempted while librime was still deploying failed once and the core
   never asked again: level one never reported `.starting` and the engine was never
   invalidated. `RimeEngine.isValid`/`isReadyForSession` now follow deployment and session
   generation (the Mac's contract), so the core drops the engine, clears the failed
   selection, and selects afresh on the session made after deployment.

Regression tests: `QuickSchemaLatchTests` (3 tests — validity across deployment/generation,
the start's schema list listing quick5 beside rime_ice and not rewriting on repeat, the
stand-in engine staying level-one/valid).

**Desktop evidence (shots, this round):** cold start typing `ab` shows "Loading the
dictionaries, one moment" (`round14-01-quick-cold.png`); after deployment the same `ab`
gives Quick candidates 明 / 閒 / 晴 / 日月 (`round14-02-quick-after-deploy.png`) — 日月 is
the Quick reading of `ab`, not a pinyin candidate; `round14-03-quick-committed.png` and
`round14-04-full-nihao.png` cover commit and the full-pinyin path. Note honestly:
`round14-05`/`06` (runtime switch) are byte-identical to `round14-02`, so they are not
independent evidence for the runtime-switch case.

**Package:** rebuilt `allinoneime_0.7.7_amd64.deb`, 69,147,108 bytes, SHA-256
`bb8c659da0551ccadf49eb414fb63bfc292aa46d70e8c54822571afe8cf6a19c`, built after the fix
(binaries 00:49–00:50 UTC); `dpkg-deb -c` shows quick5.schema.yaml, quick5.dict.yaml,
quick5.supplement.dict.yaml, cangjie5.base.dict.yaml, essay.txt, librime.so.1.16.1 and both
binaries in place. The package is not currently installed on this VM (`dpkg-query` finds
none; no manual deployment in `/usr/libexec` either) — the desktop shots above are the
round's on-desktop evidence, and no fresh `dpkg -i` was run for this write-up. Edits made to the
tree after the package was built are not in it; rebuild before any release use.

**Tests:** `swift test` 227 tests in 27 suites passed (exit 0). One earlier full run the
same hour reported 1 issue in 227; the two reruns passed whole — recorded as a flake not
yet identified, not hidden. Nothing committed or pushed; all changes inside `Linux/`.

---

# Fourteenth acceptance — 2026-12-10/11: Quick fixed in the packaged build, settings controls, D-Bus notifications

Round 13's open finding — Quick （速成） not engaging in the packaged build — is closed, with the
root cause named: it was never the package's data. The core records a schema selection before
trying it and never asks again for that engine, on the stated assumption that the engine made
after deployment takes it; the Linux shell never reported level one as `.starting` while librime
deployed and never invalidated the engine after a redeploy, so a selection attempted
mid-deployment latched off for the field's whole life, its session typing full pinyin. The start
also forced the schema list back to full pinyin at every cold start, guaranteeing the first
deployment compiled no Quick. The fix is Linux-only and is the Mac's contract: `levelOne` reports
`.starting` while deploying, `engineIsValid` is the generation check (`RimeEngine.isValid`), and
`prepareUserFolder` writes the settings' own scheme list (pack data linked first). Three unit
tests pin it (`QuickSchemaLatchTests`).

The same round cleared a batch of the ledger's partials and the reviewers' residual should-fixes:
the settings window's missing controls (scheme, characters, candidate layout, output languages,
fuzzy pinyin, removed candidates, English words, AWS profile, Rime folder, use-selection,
action-key presets, Notion resolve/Test) over new CLI/dump fields; candidate layout wired to the
IBus lookup table's orientation; desktop notifications over D-Bus with the reminder's/agent's own
text (generic words only in the notify-send fallback); jargon, learned, command-usage and
question-history stores wired to files; contacts charset-only decoding and Evolution/GNOME
folder walking; and should-fix residuals (folderDigest budget charging, WakeGate two-wake close,
clipboard unknown-targets refusal, private-file FIFO/inode/fd edges, `@open` own-store path
exclusion, open-history write order, config-cache stamp/generation, settings lock/XDG edges).
Not done, plainly: plugins/script extensions and suggestions sources are still unwired in the
engine (the settings list them; the session does not run them), Zhuyin/Wubi/shape-code data is
still not in the package, and the secret store's rollback still has no fault-injection test.
Rule 1 (unknown content type not read) and rule 14 (interface-language scope) remain the owner's
decisions, untouched.

**Tests.** `swift test` 227/227 (188 at the review-fix pass; one parallel-run flake in the AI
wake tests was seen once and passed in isolation and on the full re-run).

**Package.** Rebuilt `allinoneime_0.7.7_amd64.deb`, 69,323,160 bytes, `check-package` ok.
Installed clean (the VM had been replaced again; dependencies already present this time),
`ldd` clean with the package's own librime and the system's libgio.

| # | Step | Result |
| --- | --- | --- |
| 1 | Cold packaged Quick: CLI `scheme quick5` before first engine start, fresh Rime folder, type `ab` immediately | "Loading the dictionaries" notice during deployment (`shots/round14-01`), then in the same field `ab` → 明/間/晴/日月， Space commits 明， clipboard readback 明 — **PASS** (`round14-02/03`). Repeated on the final rebuilt package with horizontal candidates (`round14-07/08`) |
| 2 | Runtime switch full → quick5, type at once, wait, type again | `ab` → 明 after deployment, clipboard 明； back to full, `nihao` → 你好 — **PASS** (`round14-04/05/06`) |
| 3 | Candidate layout horizontal | Quick candidates in one row (`round14-08`); vertical restored for `nihao` (`round14-10`) — **PASS** |
| 4 | Characters: `chinese-characters taiwan`, type `guojia` | 國家 committed (clipboard readback); simplified restored — **PASS** (`round14-09`) |
| 5 | Settings window | AI page shows the AWS profile combo; General shows Typing/Characters/Fuzzy/Rime folder controls (`round14-11/12`); Dictionary page opens (`round14-13`) — **PASS** |
| 6 | Reminder notification over D-Bus | Fake `org.freedesktop.Notifications` server captured `Notify("AllInOneIME", …, "买牛奶和鸡蛋", "Reminder due", …)` from `remind-fire` — the reminder's own title, no argv — **PASS** |
| 7 | Notification fallback | With no session bus, an argv-recording `notify-send` shim saw only `-- AllInOneIME Reminder due` — generic words, title absent — **PASS** |
| 8 | `@improve` end to end | Key stored in a throwaway keyring (the create-keyring prompt driven on the desktop, `round14-14/17/18`); stub log: model `stub-1`, `stream: true`, `authorization_present: true`; panel shows original + three versions (`round14-21`); Return commits, clipboard readback character-for-character — **PASS** (stub, as round 4; a cloud endpoint remains unverified) |
| 9 | Uninstall residue | `dpkg -r`: 129/142 paths gone, 13 remain (12 shared directories + the conffile); `dpkg -P` removes the conffile; package dirs gone; user config stays — **PASS** |

The ledger moves 13 items ◐ → ✓ (80 ✓ · 62 ◐ · eco 5 · ✗ 1); each move's evidence is above or in
the new unit tests. Nothing in Core or the macOS shell was touched.

## Round 15 — PR #1 review fixes (46 problems + 3 smaller items)

All three batches the owner approved (2026-12-11): first the ones that break things, then
license/docs, then the rest. The High fixes from PR #2 (Claude Code, unbuilt) were reviewed,
absorbed and then verified here; the rest were fixed per the `[muse-agent]` partial-agree
positions already on PR #1, not by the comments' original suggestions where those were wrong.

- **Tests**: `swift test` **256/256** (227 baseline, only added); settings Python suite 16/16;
  `check-package.sh` source checks ok. One regression the desktop caught and the unit suite
  could not: the candidate-cursor reset called `ibus_lookup_table_set_cursor_pos` on an empty
  table, libibus asserted and the engine died on first focus — guarded (`count > 0`), rebuilt,
  re-verified below.
- **Voice binary**: whisper-cli rebuilt portable (`GGML_NATIVE=OFF`, AVX-512/AMX off,
  `build-portable/`): disassembly has **zero** `%zmm` instructions (the old binary had 12,422),
  no build-machine RUNPATH, DT_NEEDED within the package Depends; it transcribes
  `voice-zh.wav` correctly. `build-voice-deb.sh` now refuses a non-portable binary on all
  three checks and defaults to the portable build. Voice .deb rebuilt: 444,941,208 bytes,
  portability check printed ok during the build.
- **Main .deb rebuilt** (69,367,642 bytes; check-package ok incl. notices) and installed:
  `nihao` → 你好 committed, clipboard readback 你好 (`shots/round15-01/02`; the first keys
  during cold deployment pass through as Latin, composition engages once deployment lands);
  Quick cold start after `scheme quick5` + wiped Rime dir: `ab` → 明 committed
  (`round15-03/04`); `@improve` end to end against the stub (key in the keyring, stub log
  model `stub-1`, `stream: true`, `authorization_present: true`), clipboard readback
  今天天气晴朗，正是出门走走的好时候。 character-for-character (`round15-05/06/07`, the
  `drive-ai.sh` flow); uninstall `dpkg -r`: 133/146 paths gone, 13 remain (12 shared
  directories + the reminders conffile, which now carries `TryExec`), `dpkg -P` removes the
  conffile; the package was then reinstalled.
- **Not verified here**: ghost-text commit behaviour in Firefox/Chromium (PREEDIT_CLEAR
  ordering is in; no browser session on this VM), Wayland/GNOME focus behaviour on a real
  compositor, a locked keyring's unlock prompt on a real desktop, the microphone path, and
  any cloud AI endpoint — the same external gates as before, stated on the PR replies.
- Ledger unchanged at **82 ✓ · 60 ◐ · eco 5 · ✗ 1**: these were bug fixes inside items whose
  ◐ reasons (cloud endpoint, microphone, Wayland, XIM) still stand; no item was promoted
  without evidence. Nothing in Core or the macOS shell was touched.

## Round 16 — install-test fixes (10 problems from the packaged install test)

The owner had the packaged build (round 15's .deb) installed and hunted for problems; ten were
found and all ten fixed here, each re-verified on the rebuilt package by its original
reproduction. Nothing in Core or the macOS shell was touched; the fixes are the Linux shell
(`LinuxInstallFixes.swift`, bridge hooks, no-prompt secret access) and the settings window.

- **Tests**: `swift test` **271/271** (256 baseline + 15 new in
  `InstallTestFixesEngineTests`); settings Python suite **34/34** (16 + 18 new).
- **Main .deb rebuilt** (69,451,836 bytes; check-package ok) and clean-installed on a fresh VM
  (no package, no config, no voice package, Xvfb + openbox + IBus 1.5.29 + mousepad):
  1. Fresh `@improve` (hosted default, no key): panel shows "⚠︎ No API key for the Claude API:
     add one in the settings · Space / Enter retry · 0 original · Esc back" — the reason, not
     silence. Settings AI page marks hosted unavailable and says what to pick.
  2. `config.json` corrupted: the field shows "The config file couldn't be read
     (/root/.config/allinoneime/config.json); default settings are in use until it's fixed or
     removed"; Settings opens with the error banner (path, CLI error, remedy, Try again) over
     greyed fields. Restoring the file recovers typing (`nihao` → 你好).
  3. Voice on, no voice package, hold right Ctrl: "Dictation unavailable: the voice package
     (allinoneime-voice) isn't installed".
  4. Clean HOME, secret service up, no default keyring, first typing: no keyring-creation
     dialog, no keystrokes stolen. (Opening Settings/first-run still asks to create the
     keyring — that is the user-initiated key-storage path, unchanged.)
  5. Characters switched taiwan/simplified while the field keeps focus: the change reaches
     the same field — first keys during the redeploy show the loading notice, then `guojia`
     gives 國家 (taiwan) and 国家 (simplified) in that same field, no new tab/refocus.
  6. `scheme wubi86`: fresh focus shows "Wubi 86 data isn't installed, so full pinyin is used
     for now (pick another typing method in Settings)"; Settings annotates wubi86/bopomofo
     unavailable and refuses a new pick.
  7. Cold deployment, first typing `shi`: "Loading the dictionaries, one moment", letters held
     (field empty), never committed as English.
  8. `@note hello16`: "Saved to "notes"", file in `~/.local/share/allinoneime/notes/`;
     Settings shows the default as "Notes folder (local Markdown)".
  9. Settings switches at natural width (50 px in the Gtk smoke test), no blue bars.
  10. Clipboard history first showing: "Kept on this device only; turn it off in Settings →
      General → Clipboard history".
- **Not verified here**: a real microphone, a real cloud provider/CLI sign-in (no key; the
  no-key failure path is what was verified), Wayland/GNOME on a real compositor — the same
  external gates as before.
- Ledger unchanged at **82 ✓ · 60 ◐ · eco 5 · ✗ 1**: bug fixes inside items whose ◐ reasons
  still stand; no item promoted without evidence.

## Round 17 — install-test regression tails (6 problems from the round-16 review)

The owner approved fixing all six tails the read-only regression review of
round 16 found. Nothing in Core or the macOS shell was touched; PR #1 stays
draft and unmerged.

- **Tests**: `swift test` **278/278** in 32 suites (271 baseline + 7 net new:
  locked-keyring panel wording, right-Ctrl tap/shortcut silence, and five
  deployment-hold cases — English app, field switched to English, timeout
  escape on the next key, timeout escape on the timer, held letters composing
  when deployment lands). Settings Python suite **38/38** (34 baseline + 4:
  engine-available Wubi/Zhuyin can be picked and saved, and the Notes folder
  edit survives saving under the default, Notion, and an unavailable
  destination). One full Swift run first reported the pre-existing recorder
  signal-mask test failing under parallel load; it passed in isolation and
  the full suite then passed whole twice — recorded, not hidden.
- **Package**: rebuilt `allinoneime_0.7.7_amd64.deb`, **69,462,416 bytes**,
  SHA-256 `e9f0af8a333a600ac208808746cc844e4cbfd1248d63efa8dfbb0c78e0e20ed6`,
  `check-package` ok on the staged tree and the built package. Clean-installed
  on this VM (no package present at the start), then reinstalled after the
  timeout change below, and finally purge/reinstall-verified. The desktop
  evidence below is Xvfb + openbox + IBus + mousepad with an isolated HOME/XDG
  tree and a throwaway keyring; the user's keyrings were not touched.

1. **Locked keyring no longer misreported as no key.** The C secret layer now
   returns a distinct locked status (2) for a saved item in a locked
   collection, on both the read path and the no-prompt write path; the Swift
   store remembers which providers are locked, and the panel line rewrites
   only that provider's missing-key wording. Desktop: fake OpenAI key saved,
   login collection locked over D-Bus (`locked=True`, `key status` still
   truthfully "set"), engine restarted, `@improve` panel shows "⚠︎ The keyring
   is locked, so the OpenAI-compatible API API key can't be read: unlock the
   keyring in Settings or your keyring app, then retry" (`round17-14`), and no
   request reached the stub. Unit test covers English, Chinese, and another
   provider's genuinely missing key staying unrewritten.
2. **Deployment hold follows the field's actual language and always
   escapes.** Held letters are kept per field, replayed into the composition
   when deployment lands, editable with Backspace/Escape meanwhile, and
   escape as typed at a 60-second timeout (timer or next key), after which
   letters pass through until deployment lands. Whether to hold at all is
   decided by the field's recorded input on a redeploy, or Core's
   `startingInput` (learned/profile/default) on a cold field — not merely a
   Chinese default. The timeout started at 20 s; the first packaged Quick
   cold start on this VM took ~32 s to deploy and the held `ab` escaped as
   English mid-deployment, so it was raised to 60 s and the package rebuilt.
   Final package: Quick cold start (`scheme quick5`, fresh Rime folder, `ab`
   typed at once) shows "Loading the dictionaries, one moment" with the field
   empty (`round17-15`), deployment lands ~31 s later, and Space replays the
   held letters and commits 明 — clipboard readback 明 (`round17-18`).
   Full-pinyin cold `nihao` likewise held, then 你好 committed after
   deployment (clipboard readback 你好）. English-app, switched-to-English,
   stall-escape, and compose-on-landing cases are unit-tested above.
3. **Voice-unavailable notice behaves.** It now appears only after right
   Ctrl is held alone for the dictation arm delay (0.45 s), is cancelled by a
   tap, another modifier, or any joining key, and dismisses itself after
   4 s, restoring whatever the auxiliary line held. Desktop with voice on and
   no voice package: tap shows nothing (`round17-05`), hold shows "Dictation
   unavailable: the voice package (allinoneime-voice) isn't installed"
   (`round17-06`), and five seconds later the line is gone (`round17-07`).
4. **Wubi/Zhuyin availability follows the engine.** The settings dump now
   carries each scheme's `available` from `LinuxSchemeData.missingFiles`
   (the engine's own shared/user-folder answer); Settings blocks only what
   the dump says is unavailable, keeping the old hard-coded pair solely as a
   fallback for dumps that don't say. Desktop: dump first reports
   `bopomofo=False, wubi86=False`; with the schemes' data files present in
   the user Rime folder the same dump reports both `True`; removing them
   restores `False`. (Placeholder files prove the availability wiring, not
   Wubi/Zhuyin typing — real data still isn't in the package.) The Python
   suite proves an engine-available scheme can be picked and saved.
5. **`@note` folder edits survive saving.** Saving the Notes page with an
   edited folder now stores it: under Notion it saves `notes-folder` then
   re-asserts `notes-destination notion` (the folder command alone would
   switch the destination), and under the default/unavailable destination
   the edit is taken as choosing the folder, as the Mac does. Verified by
   the Python suite and by running the exact CLI sequence the window sends:
   dump goes from `{destination: notion, folder: ""}` to
   `{destination: notion, folder: /tmp/aioime-round17/notes-edited}`.
6. **libsecret leak fixed.** `secret_service_get_collections` is
   transfer-full; `default_collection_ready` now frees the list with
   `g_list_free_full(collections, g_object_unref)` instead of leaking every
   collection object. This is verified by the API's ownership contract and
   code inspection; no valgrind/ASan run was available on this VM, so no
   runtime leak measurement is claimed.

- **`@improve` end to end** (stub, as before — a real cloud provider remains
  unverified without the owner's key): stub log `model: stub-1`,
  `stream: true`, `authorization_present: true`, 14 messages; first version
  commits, clipboard readback 今天天气晴朗，正是出门走走的好时候。
  character-for-character (`round17-11/12`).
- **Uninstall residue**: `dpkg -r` removes 133/146 listed paths; the 13
  remaining are 12 shared directories plus the reminders conffile;
  `dpkg -P` removes the conffile; the final package was then reinstalled
  clean and reports `install ok installed`.
- **Not verified here**: a real microphone, a real cloud provider/CLI
  sign-in, real Wubi/Zhuyin data typing, Wayland/GNOME on a real compositor,
  and a runtime leak measurement — the same external gates as before, plus
  the placeholder-data limit stated in item 4.
- Ledger unchanged at **82 ✓ · 60 ◐ · eco 5 · ✗ 1**: bug fixes inside items
  whose ◐ reasons still stand; no item promoted without evidence.

## Round 18 — real-user usability test (no code changes)

Owner's ask: prove an ordinary user can install it and use everything, not
just pass the test suite. Method: fresh ordinary user `tester` (and `tester2`
for Quick cold start), Xvfb + Openbox + IBus + Mousepad, main + voice `.deb`
installed, every input method and `@` command walked live, all seven settings
pages opened, uninstall/reinstall. Evidence: `round18-work/` (139 numbered
logs) and `round18-work/shots/` (238 screenshots). No product code was
changed, nothing committed or pushed, PR #1 stays draft.

Environment limits, stated plainly: the VM container sets `NoNewPrivs=1`, so
the documented `sudo` route could not run here (sudo refuses); packages were
installed root-equivalent with `dpkg -i`. A system replay had restored apt
dependencies, so this is not a bare-OS dependency-resolution proof. Only
C/POSIX locales exist, there is no PAM desktop login, no systemd user
manager, and no notification server or real microphone. Screenshots
`round18-50`–`63` and some around `106`/`108` are stale X-root harness
artifacts and were not used as product evidence.

### What passed live

- Install: both packages `install ok installed`; post-install message and
  binaries present. Uninstall removed binaries/share/doc, kept user
  config/notes; reinstall clean (`139-uninstall-reinstall.log`).
- Full pinyin: 你好 / 我们去学校 / 今天天气不错.
- Xiaohe double pinyin, real typing after IBus restart: `nihc`→你好,
  `womf`→我们, `vsgo`→中国, `ulpb`→双拼, `xtxn`→学校.
- Quick runtime: `ab`→明, `fd`→米, `yf`→談. Quick cold start (fresh
  `tester2`, scheme preset to `quick5`): held `ab` during deployment,
  committed 明, then 米/谈 (clipboard 明米谈）.
- `@improve`/`@question`/`@translate`/`@reply` through the local stub;
  `@improve`/`@question` through real Ollama Qwen2.5-0.5B (25.4s / 3.8s,
  pipeline proved, small-model output quality not judged).
- `@note` created a real Markdown file. `@open` found Mousepad and, after
  indexing caught up, `round18-needle.txt`. Custom snippet command
  `@hello` created in Settings and inserted its text. Magic Key `@`→`#`
  worked (`#improve` offered, `@` hinted “type # first”), then restored.
  Interface language English↔简体中文 relabelled the whole window.
- Ghost text: grey continuation shown, Tab committed it. Type-out: result
  committed in full. Voice file feed: packaged whisper-cli transcribed the
  Chinese sample. Week page showed real counts. About → Check for updates:
  “0.7.7 is the newest version”. `@agent` with a custom `echo` command
  reported “Opened echo in a terminal”. Codex backend: session did not
  respond signed-out, panel fell back to the AI provider after 30.6s and
  said so. `@tasks` reached the clear “claude command isn't installed” gate.

### Failures, by severity

**装上不能用 (blocks full use)**
1. Fresh English/C-locale user: `nihao` typed literally, no candidates, even
   after waiting; first-run/README never say to enable Chinese in
   Settings → General. Only after checking Chinese + Start input = Chinese
   did pinyin work.
2. Zhuyin and Wubi 86 cannot type: data is absent from the package
   (`available:false`, no wubi/bopomofo/zhuyin files under
   `/usr/share/allinoneime`). Settings refusal wiring works; README wording
   implying they type is wrong. Missing data, not missing wiring.
3. `@js` does not evaluate (`6*7+1`, `Math.max(6,7)` stayed literal); no JS
   runtime in package Depends, no useful panel error.
4. `@settings` fails: “The settings window couldn't be opened”, whether
   Settings was already open or closed; manual launch works. Stats open
   hits the same failure; stats Ctrl+C produced no image.
5. Timed Chinese reminder （明天三点提醒我喝水） parsed to 明天提醒我喝水 but
   was never stored: `reminders.json` kept only the earlier no-time entry,
   no timer artifact found. Notification firing therefore unproved.
6. Clipboard history: Ctrl+V said “No text on the clipboard to use” with
   text and with PNG on the clipboard; history panel never opened, copies
   not recorded/pasteable in this desktop test.
7. Selection `@improve`: selecting 今天天气不错 and invoking `@improve`
   prefilled the input, but Return did not send (no stub request); second
   Return only hinted “Type something after the command”.

**难用但能用**
8. Runtime scheme switching lies: Full→Xiaohe and Quick→Full saved with
   “takes effect without restarting” but typed literally until
   `ibus restart`. Quick→Full also left Hong Kong traditional characters
   until Characters was explicitly reset to Simplified.
9. Letters held during dictionary deployment are lost if Space is pressed
   (seen on Xiaohe and Quick switches).
10. Per-field language can strand the user in English with no visible
    indicator or discoverable toggle; Shift/Caps/Ctrl+Space/Super+Space/
    Alt+Space did not restore Chinese, IBus restart did.
11. `@agent`/`@edit` are not in the Magic Key list; typing them filters to
    Translate/Improve/Ask AI (agent) or Open Mousepad/… (edit). `@agent`
    only runs by picking its filtered row.
12. Personal dictionary entry 紫葡萄鲸 saved and listed, but after redeploy
    + restart + wait, `ziputaojing` still offered 葡萄井 first; the entry
    never became the candidate.
13. English reminder text in a Chinese field lost spaces
    (`in1 minutedrinkwater`, stored with no due time). Custom-command name
    typed in a Chinese field garbled; digit names rejected only at save.
14. First-run keyring probe failed after creating a keyring in this
    no-PAM harness (partly environmental; manual unlock then worked).

**小毛病**
15. Failed `@settings` attempts still count in Week stats. Settings window
    close was not verified in the harness (had to kill it). `@open` missed
    a fresh Documents file until indexing caught up.

### PARITY corrections

12 items moved ✓→◐, ledger now **✓70 · ◐72 · eco 5 · ✗1**:
pinyinScheme; reminder, js, settings, stats, edit; schema list following
config, background deployment, clipboard panel for texts; clipboard history
store, reminder store, reminder firing.

### Conclusion

An ordinary user cannot yet install this and use it fully: core pinyin,
double pinyin, Quick, and the main AI commands work, but first-run Chinese
enablement, Zhuyin/Wubi data, `@js`, `@settings`, timed reminders,
clipboard history, and selection-`@improve` are broken or missing in the
packaged build.

## Round 19 — the 7 round-18 blockers fixed and retested

Owner approved fixing all 7 items. Evidence: `round19-work-a/` (items 1, 2, 4)
and `round19-work-b/` (items 3, 5, 6, 7).

1. Fresh user Chinese: Linux fresh config defaults zh+en, start zh (saved
   configs respected). Fresh HOME, C locale, packaged: `nihao` → 你好.
2. Zhuyin/Wubi data ships in the .deb (pinned, SHA-256 checked,
   check-package asserts); cold-start scheme patch before first deployment.
   Live: bopomofo `su3cl3` → 你好； wubi86 `wq`+`vb` → 你好 incl. cold restart.
3. `@js`: `--run-js` dispatched before IBus starts. `6*7+1` → 43 live.
4. `@settings`/`@stats`: spawn cwd fixed. Both open live.
5. Timed reminder: LinuxDateDetector parses 明天三点； stored due next day
   15:00; watcher fired/stamped. Bubble + systemd path unproved in VM.
6. Clipboard history: spawn cwd + fd leak fixed; record/open/pick/commit
   live; PNG records. GNOME Wayland trade-off unmeasured.
7. Selection `@improve`: untyped field volunteering surrounding text may
   have selection read (password/PIN/private still unread) — rule 1 widening,
   pending owner confirmation. Live via stub, selection replaced.

Tests Swift 286/286, Python 38/38. Ledger 70/72 → 76/66.
Unverified: microphone, cloud/CLI sign-in, GNOME/Wayland, bubble.

## Round 20 — the 7 "hard to use" items + 3 small defects fixed and retested

Owner confirmed the rule-1 widening (2026-12-12) and approved fixing the
remaining round-18 items. Evidence: `round20-work/` (97 logs, 201+
screenshots, SUMMARY.md). Packaged build retested live; final .deb
71,985,564 bytes, sha256 6c951ee5…, check-package ok.

8. Runtime scheme switching: Full→Xiaohe and Quick→Full live without IBus
   restart; Quick runtime switch initially failed (selection latch on a
   ready-state failure), fixed with bounded selection retry, retested:
   ab+Space during deployment replays to 明， fd→米， characters reset to
   follow-system. PASS.
9. Space during deployment: nihc+Space+vsgo+Space held and replayed in
   order to 你好中国. PASS.
10. English stranding: Shift tap shows "English · tap Shift for Chinese"
    auxiliary hint, Shift returns to Chinese; tap during deployment is
    owed and applied. PASS (Chinese-UI hint wording unverified).
11. `@agent`/`@edit` in the list: agent row first even with claude
    uninstalled; edit row first, rewrites typed text via stub;
    `@imessage` still hidden. PASS (edit selection semantics still ◐).
12. Personal dictionary: 紫葡萄鲸 weight 10000, ziputaojing first
    candidate after redeploy and after IBus restart. PASS.
13. English reminder in a Chinese field keeps spaces; stored hasTime
    with due ~1 minute out, title "drink water". Command-name field
    rejects digits/Chinese at typing (AT-SPI verified; real-keyboard
    name entry unverified — dialog unmapped in this desktop). PASS with
    that caveat.
14. First-run keyring probe: retrying → locked wording with Check again,
    unlock + Check again completes; no repeated prompts. PASS (manual
    prompt dismissal unverified; it timed out on its own).
15a. Failed `@settings` no longer counts in Week; success counts +1. PASS.
15b. Settings closes via title-bar button and Ctrl+Q, no residual
    process; Ctrl+W deletes the previous word only (password field
    included; module-level real-GTK verified after an initial
    clear-whole-field defect). PASS.
15c. `@open` finds a just-created Documents file immediately, nested
    too; deleted file disappears. PASS.

Package acceptance on the packaged build: fresh-user nihao→你好， Zhuyin
su3cl3→你好， Wubi wq+vb→你好， Xiaohe nihc→你好， Quick cold start
ab→明， `@improve` stub end-to-end, clipboard history open/pick/commit,
uninstall removes binaries/share/doc and keeps user config.

Tests Swift 311/311, settings Python 54/54. Ledger 76/66 → 79/63
(pinyinScheme, schema-list following config, background deployment back
to ✓; edit stays ◐). Rule-1 widening confirmed by owner 2026-12-12.
Unverified: microphone, cloud/CLI sign-in, GNOME/Wayland, notification
bubble, Chinese-UI auxiliary wording, command-name real-keyboard entry,
keyring prompt manual dismissal, PNG paste commit.

## Round 21 — the 12 round-20-review tails (5 medium + 7 low) fixed and retested

Evidence: `round21-work/` (logs, screenshots, SUMMARY.md). Packaged build
retested live; final .deb 72,036,548 bytes, sha256 7629a501…,
check-package ok. Tests Swift 323/323, settings Python 58/58.
Ledger unchanged **✓79 · ◐63** (tails only; edit stays ◐).

1. `@open` symlink escape: a `Documents/evil-link -> ~/.config` link and an
   ancestor swap (`Documents` itself replaced by a link to `~/.config`,
   new file created inside) both leak nothing — searching the target file
   names gives no result; a normal Documents needle is found. PASS live.
2. `@open` rescan cap: 3,000 files dropped into Documents at once, search
   still answers immediately. The 30,000 index cap is unit evidence
   (OpenSearchTests). PASS (live part).
3/4. Scheme-retry / owed-Shift settling: switch to Xiaohe, Shift tapped and
   `hello` typed during deployment — after deployment the field is English
   with a truthful indicator and `hello` literal; Shift back to Chinese,
   nihc→你好； switch back to full with two Shift taps ends Chinese,
   nihao→你好. The scheme-data-missing retry and the owed double-tap
   ordering (deployment too fast when cached) rest on
   Round21RetryShiftTests unit evidence. PASS with that caveat.
5. `@edit` not persisted: fresh HOME first save writes `config.json` with
   no `edit`; Settings Commands says "No custom commands yet."; `@edit`
   is first in the @ list and runs against the stub; config still clean
   afterwards. PASS live.
C tails: `@stats` with Settings already open raises the window and
switches to This Week; Ctrl+Alt+W deletes nothing in a settings field,
Ctrl+W deletes the word. The other C lows are unit/Python evidence only.

Package acceptance on the packaged build: fresh-user nihao→你好， Zhuyin
su3cl3→你好， Wubi wq/vb→你好， Xiaohe nihc→你好， Quick cold start
ab→明， `@improve` stub end-to-end, clipboard history open/pick/commit,
uninstall removes binaries/share/doc and keeps user config.

Unverified: scheme-data-missing retry live, owed-Shift double-tap ordering
live, 30k index cap live, remaining C lows live, microphone, cloud/CLI
sign-in, GNOME/Wayland, notification bubble.
