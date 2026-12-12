# @settings root cause evidence (round 19 group A, item 4)

Reproduction on the old package: `06-repro-settings.log` +
`shots/repro4-settings-after.png` — typing `@settings` in Mousepad showed
"The settings window couldn't be opened" (filter on and off in round 18),
while starting the settings program by hand worked (`07-settings-manual.log`).
`@stats` failed the same way; both go through `LinuxSettingsWindow.open`.

Localization: a small Swift program run as the test user `r19a` calling
Foundation `Process.run` on `/bin/true`, on the settings program, on
`python3`, and on a copy of the settings script:

- with the process's working directory inside a directory `r19a` cannot
  enter (the workspace tree the IBus daemon had been started from in this
  harness), every `Process.run` threw
  `NSPOSIXErrorDomain Code=13 "Permission denied"`, although every target
  was executable;
- after changing the working directory to `/home/r19a`, the same calls
  succeeded and the settings window opened.

`LinuxSettingsWindow.spawn` set no working directory, so the child
inherited the IBus daemon's — on a real desktop that can be any directory
the session happened to start in, including one the user cannot enter
(another user's folder, a removed mount), and then `@settings`, `@stats`
and the first-run window all fail while manual starts work.

Fix: `LinuxSettingsWindow.spawn` sets `process.currentDirectoryURL` to
`spawnDirectory` — the user's home where it can be entered, else `/`.

After the fix, on the rebuilt package: `@settings` opened the Settings
window and the first-run window (`14-fixed-settings.log`,
`shots/fixed4-settings-opened.png`); `@stats` opened Settings on the
This Week page (`15-fixed-stats.log`, `shots/fixed4-stats-opened.png`).

Note: other `Process()` call sites in the Linux shell (voice, clipboard)
set no working directory either; they were outside this group's boundary
and were not changed or verified.
