# Round 19 work B — items 3, 5, 6, 7 retest

Stack: Xvfb :98 + Openbox + IBus + Mousepad, user `tester`, engine built from
this tree and run manually (`/tmp/r19bin/allinoneime-ibus --ibus`, cwd
`/home/hatch`, which `tester` cannot enter — the clipboard spawn condition),
local stub `acceptance/stub-openai.py` on 127.0.0.1:18099 for `@improve`.
No systemd user manager and no notification server in this VM.

## 3. `@js` evaluates

- Host: `04-js-host.log` — `6*7+1` → `43`, `Math.max(6,7)` → `7`,
  `throw new Error("boom")` → `Error: boom`, exit 1.
- Live: `11-js-live.log`, shots `r19-40`–`r19-45` — field ends `43`, then `7`.

## 5. Timed Chinese reminder stores, due correct, fires

- Live: shots `r19-20`–`r19-24` — draft 「明天三点提醒我喝水」, check row,
  notice "Added to Reminders: tomorrow 15:00" (panel wording in shot).
- Stored: `06-reminder-stored.json` — title 喝水, 2026-12-13 15:00 UTC,
  `hasTime: true`.
- Firing: due moved into the past in the store copy, watcher daemon run:
  `07-reminder-fire.log` ("reminder fired"), `08-reminder-fired.json` carries
  the `fired` timestamp. The notification bubble itself is unproved here
  (no notification server); the claim/mark-fired path is proved.

## 6. Clipboard history records, opens, selects, inserts

- Live: `09-clipboard.log`, shots `r19-33`–`r19-35` — copies of 你好 then
  你好世界 recorded newest-first, Ctrl+V panel opens, Down picks the older
  你好, Return inserts it (field 你好世界你好).
- PNG: `10-clipboard-png.log`, shot `r19-36` — a 2×2 PNG copy is recorded
  as an image entry and the panel opens over it.
- Engine descriptors stayed ~54 after the retest (was 1023, at the limit).

## 7. Selection `@improve` sends

- Live: shots `r19-10`–`r19-15` — 今天天气不错 selected, `@improve`, Return
  chooses, Return sends; result rows stream in; Return replaces the
  selection with 今天天气晴朗，正是出门走走的好时候。
- Stub: `05-selection-stub.log` — one POST, last user excerpt 今天天气不错.

## Tests

`swift test` in `Linux/`: 286 tests in 34 suites passed (includes the 4 new
`Round19BTests`). One earlier full run in the same session reported 5 issues
in 3 suites asserting the old untold-field behaviour; those assertions were
updated to the new behaviour and the rerun is clean.
