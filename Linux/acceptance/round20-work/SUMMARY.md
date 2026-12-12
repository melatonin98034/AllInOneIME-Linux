# Round 20 retest summary (10 fixes: items 8-15c + packaged acceptance)

Build: allinoneime_0.7.7_amd64.deb 71,989,696 B sha256
e0c674ff08f2909b02bdc30fd4ac1b814d986da52a82a018ab716c913ddcb17d (00-prestate.log)
Stack: Xvfb :95 + Openbox + IBus + Mousepad, fresh users r20/r20q/r20f, C locale.
VM replayed mid-run (~17:21Z, system state wiped, workspace evidence kept);
harness+deb reinstalled (18/19 logs) and the run continued. /tmp was
drwx------ root after replay; chmod 1777.

- 8 scheme switch: PARTIAL FAIL. Full->Xiaohe nihc+Space during deployment
  landed 你好, vsgo->中国, no ibus restart (16-item9-clean.log). Quick switch
  FAIL: ab+Space during deployment landed 把; after deployment ab still gave
  pinyin candidates 岸邊/安保 (25/26/27/28 logs, shots r20-41..45) even after
  2 min + refocus - runtime Quick switch does not take effect. Quick->Full:
  Characters picker auto-returned to "Follow the system" before save
  (29 log), nihao->你好, jintian tianqi bucuo->今天天气不错 simplified.
- 9 deployment space: PASS. nihc+Space+vsgo+Space fast during deployment
  landed 你好中国 in order (16 log, shots r20-24/25). Note: ctrl+a/copy
  during deployment (my early harness clip) discards held input - seen
  repeatedly; clean runs pass.
- 10 English: PASS. Single Shift -> auxiliary "English · tap Shift for
  Chinese" (English UI; zh wording not seen), hello direct, Shift back ->
  "Chinese", nihao->你好 (30 log). Shift immediately after scheme save:
  English indicator persisted after deployment, hello direct (32 log).
  One anomaly: first nihao after switching back during redeploy typed
  literally (32 log tail); subsequent Shift cycle typed 你好 (34 log).
- 11 @agent/@edit: PASS. Default agent claude, claude NOT installed.
  @agent first row "agent"; @edit first row "edit" (summary "Rewrite the
  text you type" shows in @improve list / Commands page, not on the @edit
  row); @imessage absent (35 log). @edit selected, typed sentence, Return
  -> stub rewrite rows, stub log hit (40 log).
- 12 dictionary: PASS. 紫葡萄鲸 / zi pu tao jing, weight left empty ->
  listed 10000; after redeploy ziputaojing first candidate 紫葡萄鲸,
  Space committed; after ibus restart (+engine reselect) still first
  (42/44/45 logs).
- 13 reminder + custom name: reminder PASS - @reminder, in/1/minute/drink/
  water word by word with spaces kept, check row "drink water", stored
  hasTime:true due 17:49 (~1 min), title drink water (46 log).
  Custom name PARTIAL/UNVERIFIED by keyboard: Add Command dialog window is
  created IsUnMapped in this desktop (Mousepad's own Save Changes dialog
  also unmapped - environment), so real typing into Name could not be
  done. Via AT-SPI set-text: hello8 -> field cleared, 123 -> cleared,
  hello accepted (52/53 logs); Save sensitivity unchanged in AT-SPI.
  "hello with no Chinese candidates" not verified by keyboard.
- 14 keyring probe: PASS. Fresh user, no keyring: "Checking your
  keyring…" -> "hasn't answered yet… retrying…" -> locked text "Your
  keyring is there but not unlocked yet… press Check again" + Check again
  button (not "install gnome-keyring"); prompt did not repeat; after
  creating/unlocking keyring, Check again -> "Your keyring answered a
  test value just now — this step is done." (76/77 logs). Explicitly
  closing the unlock prompt was not done - it timed out on its own.
- 15a Week: PASS. Baseline commands total 3 (usage.json). Settings binary
  renamed + engine restart: @settings -> "The settings window couldn't be
  opened", commands unchanged. Restored: @settings opens, settings runs
  0->1, total 3->4 (55/56/57 logs).
- 15b settings close: MOSTLY PASS. Titlebar close click and Ctrl+Q each
  closed it, no process residue (pgrep), reopened fine. API key field
  Ctrl+W did not close the window, but dots unchanged (11 dots before/
  after, identical screenshots r20-135/136/137) - word deletion not seen.
- 15c @open: PASS. New ~/Documents/round20-needle.txt found immediately,
  subfolder file found immediately, after deletion no result (54 log).

Packaged acceptance:
- Fresh user nihao->你好 PASS (06 log; again 64 log after replay).
- Zhuyin su3cl3->你好 PASS (69/72 logs). Wubi wq+vb->你好 PASS (70/71).
- Double nihc->你好 PASS (16/31 logs). Quick cold start (fresh user,
  scheme preset quick5) ab during first deployment -> 明 PASS (75 log).
- @improve stub full chain PASS (39 log, stub.log).
- Clipboard history Ctrl+V open/pick/commit PASS (67 log).
- Uninstall PASS: binaries/share/doc/component removed, user config and
  data preserved (78 log). Package left removed (rc state).

Unverified: zh-UI auxiliary wording; custom-command Name by real
keyboard; explicit prompt-close in item 14; microphone/cloud/CLI sign-in
(not in scope).

## Recheck (2 fixes, new package, 2026-12-12 ~18:44-18:54Z)

Build: allinoneime_0.7.7_amd64.deb 71,969,520 B sha256
7a271863aa406c47af64ee726a46e7e859f410af9ef3fab0d925b92021e5c353
(79/80 logs; package was rc, reinstalled ii; /tmp was drwx------ root
again, chmod 1777; harness tools all present, no apt needed beyond deb).
Fresh user r20b, Xvfb :95 + Openbox + IBus + Mousepad. IBus daemon pid
65185 / engine pid 65258 unchanged through the whole recheck (no restart).
Logs 79-97, shots r20-161..201. First Quick-switch attempt (87 log) was
invalid: a gnome-keyring "Choose password for new keyring" prompt stole
focus (shot r20-169); cancelled it, closed Welcome, redid cleanly (88/89).

- 1 Quick runtime switch: PASS. Full nihao->你好 (83/86 logs). General
  Full pinyin -> Quick (Sucheng), save 18:47:32Z, immediately ab+Space in
  Mousepad during deployment ("Loading the dictionaries" shot r20-176);
  hold replay landed 明 between wait7/wait8 (~60 s deployment), clipboard=明
  (89 log). After deployment ab candidates first 明 (shot r20-178),
  fd+Space->米, clipboard=明米 (90 log). Focus to Settings, wait 60 s,
  back: ab->明 again (91 log). Back to Full pinyin (Characters auto
  Follow the system), save, nihao+Space -> clipboard=你好 simplified
  (92 log). No ibus restart anywhere.
- 2 Settings Ctrl+W: PASS with granularity note. AI page API key field
  typed "hello world" = 11 dots (AT-SPI + shot r20-191); Ctrl+W -> dots
  11->0, window stayed open, settings pid 65650 alive (95 log). It clears
  the whole field, not just the last word: "aaa bbb ccc" 11->0 and
  "hello-world-again" 17->0 as well (96 log). Focus on General tab
  (non-text): Ctrl+W did not close. Ctrl+Q closed it, pgrep no residue
  (97 log).
- 3 Regression spot-checks: PASS. Double-pinyin runtime switch
  Full -> Shuangpin – Xiaohe, save, immediately nihc+Space -> clipboard=你好,
  no ibus restart (93 log). Fresh user r20b nihao candidates first 你好,
  Space -> clipboard=你好 (83 log, shot r20-163).
