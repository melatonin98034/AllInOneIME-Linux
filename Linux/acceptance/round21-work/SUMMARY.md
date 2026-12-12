# Round 21 retest summary (12 tails: 5 medium + 7 low, packaged build)

Build: allinoneime_0.7.7_amd64.deb 72,036,548 B sha256
7629a5013b7923a26573d67ac742b398489764d57ab3bc288da77a272998c370
(02-build-deb.log check-package ok, 03-deb-sha.txt, 04-deb-install.log ii).
Stack: Xvfb :95 + Openbox + IBus + Mousepad, fresh users r21/r21q, C locale.
VM had been replayed again (system deps gone, apt mirror update crawling);
build/desktop deps restored from downloaded .debs (dpkg) + a /tmp rime.pc
pointing at ~/workspace/rime-build. /tmp was drwx------ again; chmod 1777.

Tests: Swift 323/323 (01-swift-test.log; first run 4 env failures — missing
python3-gi and one load-flaky surrounding test, both green on rerun),
settings Python 58/58.

Live (packaged build):
- 1 `@open` symlink escape: Documents/evil-link -> ~/.config with a secret
  file inside .config: searching its name gives no result (24 log).
  Ancestor swap (Documents itself replaced by a link to ~/.config, new file
  created in .config): searching it gives no result (25 log). Normal needle
  in Documents found (23 log). PASS.
- 2 `@open` bulk: 3,000 files dropped into Documents at once; search for the
  needle still answers immediately (26 log). The 30,000 index cap itself is
  unit evidence (OpenSearchTests), not live. PASS (live part).
- 3/4 Shift settling: scheme switch to Xiaohe, Shift tapped during
  deployment, hello typed during deployment -> after deployment the field is
  English, indicator "English · tap Shift for Chinese", hello literal
  (20 log + waits); Shift back shows "Chinese", nihc -> 你好 (21 log).
  Switch back to full + Shift + Shift -> Chinese, nihao -> 你好 (22 log;
  full-pinyin deployment was cached/fast, so the owed-during-deployment
  double-tap ordering itself rests on Round21RetryShiftTests unit evidence).
  Scheme-data-missing retry scenario: unit evidence only (not constructed
  live). PASS with those caveats.
- 5 `@edit` not persisted: fresh HOME, first save (trigger) writes
  config.json with no "edit" and no command names (09 log); Settings
  Commands page says "No custom commands yet." (12 log); `@edit` is first
  row in the @ list (08 log) and runs end-to-end against the stub
  (17 log, stub.log hit); config.json still has no edit afterwards.
  Quick-preset fresh config also has no edit (28 log). PASS.
- C tails live: `@stats` with Settings already open raises the window
  (active window becomes Settings) and switches Commands -> This Week
  (13 log). Ctrl+Alt+W in the Model field deletes nothing, Ctrl+W then
  deletes the word (14 log). Other C lows (fr/ko hint naming, Ctrl+Alt+Q,
  keyring probe no-retry, café/well-known spacing, @edit summary wording,
  command-editor Ctrl+W, invalid-name-on-open, dictionary wording) are
  unit/Python evidence only, not live. PASS (live part).
- Standard suite: fresh nihao -> 你好 (06/07 logs), Zhuyin su3cl3 -> 你好
  (18 log), Wubi wq/vb -> 你好 (19c log; first attempt's clip disrupted the
  composition, redo clean), Xiaohe nihc -> 你好 (21 log), Quick cold start
  (fresh r21q preset quick5, ab during first deployment) -> 明 (29d log),
  `@improve` stub end-to-end (16 log), clipboard history open/pick/commit
  (27/27c logs), uninstall removes binaries/component/doc/lib and keeps
  user config, conffile remains, rc state (30 log). Package left removed.

Ledger: unchanged ✓79 · ◐63 (tails only; edit stays ◐).
Unverified: scheme-data-missing retry live, owed-Shift double-tap ordering
live (deployment too fast when cached), index cap at 30k live, C lows
listed above live, microphone, cloud/CLI sign-in, GNOME/Wayland, bubble.
